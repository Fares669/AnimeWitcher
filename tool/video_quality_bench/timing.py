"""Unique-present render/glFinish timing with spatial validity checks outside timing."""
from study import *
import random, statistics, tempfile

ARMS=('Off-stock','Off-L3','Vyse-M','A-S-stock','A-S-L3','A-S-final','A-S-final-dark2')


def timing_match(actual, thumbnails):
    # Correlation and error must both pass against one result, not be cherry-picked
    # separately from two candidate frames.
    candidates=[thumbnail_witness(actual, expected) for expected in thumbnails]
    return min((x for x in candidates if valid_thumbnail(x,corr=.8,mae=20)),
               key=lambda x:x['thumbnail_mae_8bit'],default=None)


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--probe',required=True,type=Path);p.add_argument('--shaders',required=True,type=Path);p.add_argument('--auto',required=True,type=Path);p.add_argument('--dark2',required=True,type=Path);p.add_argument('--runs',type=int,default=2);p.add_argument('--target',type=int,nargs=2,default=(1920,1080));p.add_argument('--arm-regex',default='.*');p.add_argument('out',type=Path);p.add_argument('clips',type=Path,nargs='+')
    a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
    if len(set(f.stem for f in a.clips))!=len(a.clips):
        p.error('clip stems must be distinct to avoid output filename collisions')
    for rep in range(a.runs):
        order=[(f,arm) for f in a.clips for arm in ARMS if re.fullmatch(a.arm_regex,arm)]
        random.Random(1971+rep).shuffle(order)
        for src,arm in order:
            save=a.out/f'{src.stem}-{arm}-{rep}.json'
            base=arm in ('Off-stock','Vyse-M','A-S-stock')
            mode='off' if arm.startswith('Off-') else 'V-M' if arm=='Vyse-M' else 'A-S'
            kind='bilinear' if base else 'lanczos'
            env={**os.environ,**options(kind)}
            sh=chain(mode,a.shaders, a.auto if 'final' in arm else None,a.dark2 if arm.endswith('dark2') else None)
            key=capture_key(src,a.probe,*a.target,sh.split(':') if sh else [],mode,kind,env,
                            arm={'entry':'timing','label':arm,'repeat':rep,'witness_range':[12,20]})
            if cached(save,key):continue
            save.unlink(missing_ok=True)
            base_record={'arm':arm,'clip':src.name,'run':rep,'provenance':key,'capture_id':key_id(key)}
            # Decode nearby reference frames independently for a spatial check.
            b=subprocess.check_output(['ffmpeg','-nostdin','-v','error','-i',str(src),'-vf','select=between(n\\,12\\,20),scale=64:36:flags=area','-fps_mode','passthrough','-frames:v','9','-pix_fmt','rgb24','-f','rawvideo','-threads','1','-'])
            refs=np.frombuffer(b,dtype=np.uint8).reshape((-1,36,64,3))
            if len(refs)!=9:raise ValueError(f'{src}: need nine independent witness thumbnails')
            with tempfile.TemporaryDirectory(dir=a.out) as temp:
                witness=Path(temp)/'last.ppm';env['AW_PROBE_TIME_WITNESS']=str(witness)
                failures=[]
                for attempt in range(6):
                    witness.unlink(missing_ok=True)
                    z=subprocess.run([a.probe,src,sh,*map(str,a.target),'timing','-'],env=env,capture_output=True,text=True,timeout=140)
                    if z.returncode or not witness.is_file():failures.append('renderer-error');continue
                    try:
                        with Image.open(witness) as im: candidate=im.transpose(Image.Transpose.FLIP_TOP_BOTTOM)
                    except OSError:
                        failures.append('unreadable witness');continue
                    if candidate.size!=tuple(a.target) or candidate.mode!='RGB':
                        failures.append('wrong witness shape or format');continue
                    match=timing_match(rgb_thumb(candidate),refs)
                    if match is None:failures.append('content mismatch');continue
                    full,reject=fixture_witness(np.asarray(candidate),fixture_kind(src))
                    if reject:failures.extend(reject);continue
                    opts=readback_options(z.stdout.splitlines(),env)
                    break
                else:
                    write_json(save,{**base_record,'invalid':True,'failures':failures});continue
            rows=[l.split(',') for l in z.stdout.splitlines()]
            frames=[float(t[2]) for t in rows if t[0]=='frame'];gap=[float(t[3]) for t in rows if t[0]=='frame']
            s=next(t for t in rows if t[0]=='summary'); assert len(frames)==12
            out=dict(**base_record,frame_ms=frames,gap_ms=gap,cpu_ms=float(s[2])/12,
                     rss_mib=int(s[3])/1024,drops_forced_no=[int(s[4]),int(s[5])],
                     content_corr=match['correlation'],spatial_witness={**match,**full},
                     spatial_rejections=failures,renderer=renderer_line(z.stderr),options=opts)
            write_json(save,out);print(src.name,arm,rep,'mean %.1f'%statistics.mean(frames),flush=True)
if __name__=='__main__':main()
