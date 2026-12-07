"""Frame-aligned SDR temporal residual; stateless spatial chains, NOT motion interpolation."""
from study import *
from fixtures import run
from provenance import ffmpeg_key, file_key

def freeze(src,frame,out):
    ff=['ffmpeg','-nostdin','-v','error','-y','-threads','2','-i',str(src),'-vf',f'select=eq(n\\,{frame}),loop=loop=7:size=1:start=0,setpts=N/(24*TB)','-frames:v','8','-c:v','ffv1','-pix_fmt','yuv420p','-threads','2','-color_range','tv','-colorspace','bt709','-color_trc','bt709','-color_primaries','bt709',str(out)]
    run(ff)
def main():
    p=argparse.ArgumentParser()
    p.add_argument('--probe',required=True,type=Path);p.add_argument('--shaders',required=True,type=Path);p.add_argument('--auto',required=True,type=Path);p.add_argument('--dark2',required=True,type=Path);p.add_argument('source',type=Path);p.add_argument('out',type=Path)
    a=p.parse_args();d=a.out;d.mkdir(parents=True,exist_ok=True)
    # Keep decoded intermediates outside the filename cache of any other source
    # or extraction recipe, even if a caller reuses the same output directory.
    preparation=key_id({'source':file_key(a.source),'ffmpeg':ffmpeg_key(),
                        'recipe':digest(Path(__file__))})
    prepared=d/preparation;prepared.mkdir(exist_ok=True)
    master=prepared/'master.mkv'; degraded=prepared/'coded.mkv'
    if not master.exists():run(['ffmpeg','-nostdin','-v','error','-y','-threads','2','-ss','55','-i',str(a.source),'-frames:v','40','-an','-c:v','ffv1','-pix_fmt','yuv420p','-threads','2','-colorspace','bt709','-color_range','tv','-color_trc','bt709','-color_primaries','bt709',str(master)])
    if not degraded.exists():run(['ffmpeg','-nostdin','-v','error','-y','-threads','2','-i',str(master),'-vf','scale=1280:720:flags=area','-c:v','libx264','-crf','34','-preset','medium','-threads','2','-colorspace','bt709','-color_range','tv','-color_trc','bt709','-color_primaries','bt709',str(degraded)])
    scores=[]
    for group,indices in [('near-static',[15,16,17]),('fast',[34,35,36])]:
        last={};moving=[];rows=[]
        for i in indices:
            ref,src=prepared/f'ref-{i}.mkv',prepared/f'src-{i}.mkv'
            if not ref.is_file() or not src.is_file():
                freeze(master,i,ref);freeze(degraded,i,src)
            for tag,mode,kind,auto,dark in [('ref','off','reference',None,None),('Off','off','bilinear',None,None),('stock','A-S','bilinear',None,None),('Vyse-M','V-M','bilinear',None,None),('final','A-S','lanczos',a.auto,None),('dark2','A-S','lanczos',a.auto,a.dark2)]:
                dest=d/f'{group}-{i}-{tag}.png';render(a,ref if tag=='ref' else src,1920,1080,mode,kind,dest,auto,dark)
                with Image.open(dest) as im:now=y(im)[4:-4,4:-4]
                if tag in last:
                    delta=now-last[tag]
                    if tag=='ref':gt=delta;moving.append(float(np.abs(gt).mean()*255))
                    else:rows.append({'interval':[i-1,i],'mode':tag,'temporal_error_8bit':float(np.abs(delta-gt).mean()*255)})
                last[tag]=now
            print(group,i,flush=True)
        scores.append(dict(group=group,gt_movement_8bit=moving,intervals=rows))
        (d/'temporal.json').write_text(json.dumps(scores,indent=2))
if __name__=='__main__':main()
