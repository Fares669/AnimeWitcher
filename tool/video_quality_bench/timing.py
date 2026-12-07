"""Unique-present render/glFinish timing with spatial validity checks outside timing."""
from study import *
import random, statistics, tempfile
def main():
    p=argparse.ArgumentParser()
    p.add_argument('--probe',required=True,type=Path);p.add_argument('--shaders',required=True,type=Path);p.add_argument('--auto',required=True,type=Path);p.add_argument('--dark2',required=True,type=Path);p.add_argument('--runs',type=int,default=2);p.add_argument('--target',type=int,nargs=2,default=(1920,1080));p.add_argument('out',type=Path);p.add_argument('clips',type=Path,nargs='+')
    a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
    for rep in range(a.runs):
        order=[(f,arm) for f in a.clips for arm in ['Off-stock','Off-L3','Vyse-M','A-S-stock','A-S-L3','A-S-final','A-S-final-dark2']];random.Random(1971+rep).shuffle(order)
        for src,arm in order:
            save=a.out/f'{src.stem}-{arm}-{rep}.json'
            if save.exists():continue
            base=arm in ('Off-stock','Vyse-M','A-S-stock')
            mode='off' if arm.startswith('Off-') else 'V-M' if arm=='Vyse-M' else 'A-S'
            env={**os.environ,**options('bilinear' if base else 'lanczos')}
            # Decode nearby reference frames independently for a spatial check.
            b=subprocess.check_output(['ffmpeg','-nostdin','-v','error','-i',str(src),'-vf','select=between(n\\,12\\,20),scale=64:36:flags=area','-fps_mode','passthrough','-frames:v','9','-pix_fmt','rgb24','-f','rawvideo','-threads','1','-'])
            r=np.frombuffer(b,dtype=np.uint8).reshape((-1,36,64,3)).mean(axis=-1)
            assert len(r)==9
            with tempfile.TemporaryDirectory(dir=a.out) as temp:
                witness=Path(temp)/'last.ppm';env['AW_PROBE_TIME_WITNESS']=str(witness)
                failures=[]
                for attempt in range(6):
                    sh=chain(mode,a.shaders, a.auto if 'final' in arm else None,a.dark2 if arm.endswith('dark2') else None)
                    z=subprocess.run([a.probe,src,sh,*map(str,a.target),'timing','-'],env=env,capture_output=True,text=True,timeout=140)
                    if z.returncode:failures.append('renderer-error');continue
                    with Image.open(witness) as im: thumb=np.array(im.transpose(Image.Transpose.FLIP_TOP_BOTTOM).resize((64,36),Image.Resampling.BOX)).mean(axis=-1)
                    err=float(np.abs(thumb-r).mean(axis=(1,2)).min());cor=max(np.corrcoef(thumb.flat,s.flat)[0,1] for s in r) if thumb.std()>2 else 0
                    if err<20 and cor>.8:break
                    failures.append(f'content mismatch corr={cor:.3f}, MAE={err:.2f}')
                else:
                    save.write_text(json.dumps({'invalid':True,'failures':failures,'arm':arm,'clip':src.name,'run':rep}));continue
            rows=[l.split(',') for l in z.stdout.splitlines()]
            frames=[float(t[2]) for t in rows if t[0]=='frame'];gap=[float(t[3]) for t in rows if t[0]=='frame']
            s=next(t for t in rows if t[0]=='summary'); assert len(frames)==12
            out=dict(clip=src.name,arm=arm,run=rep,frame_ms=frames,gap_ms=gap,cpu_ms=float(s[2])/12,rss_mib=int(s[3])/1024,drops_forced_no=[int(s[4]),int(s[5])],content_corr=cor,spatial_rejections=failures)
            save.write_text(json.dumps(out));print(src.name,arm,rep,'mean %.1f'%statistics.mean(frames),flush=True)
if __name__=='__main__':main()
