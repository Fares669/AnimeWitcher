"""Isolate source-vs-presentation restoration without pretending to run live Metal."""
from study import *
from fixtures import framefile
def main():
    p=argparse.ArgumentParser();p.add_argument('data',type=Path);p.add_argument('out',type=Path);p.add_argument('--probe',required=True,type=Path);p.add_argument('--shaders',required=True,type=Path);p.add_argument('cases',nargs='+')
    a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
    for case in a.cases:
        s,r,w,h=json.loads((a.data/'cases.json').read_text())[case]
        tmp=a.out/f'{case}-scaled.png';render(a,a.data/s,w,h,'off','lanczos',tmp)
        x=np.array(Image.open(tmp))
        # Store output in RGB losslessly to avoid an extra YUV conversion.
        mid=a.out/f'{case}-scaled.mkv';framefile(x,mid)
        ff=a.out/f'{case}-held.mkv'
        desc=mid.with_suffix('.ffconcat');desc.write_text('ffconcat version 1.0\n'+('file '+mid.name+'\nduration 0.041667\n')*8)
        subprocess.run(['ffmpeg','-nostdin','-v','error','-y','-f','concat','-safe','1','-i',str(desc),'-c','copy',str(ff)],check=True)
        ident=a.out/f'{case}-identity.png';render(a,ff,w,h,'off','lanczos',ident)
        d=np.abs(np.array(Image.open(ident)).astype('int16')-x.astype('int16'))
        if d.max()>1:raise RuntimeError(('invalid roundtrip',case,d.max(),d.mean()))
        ref=a.out/f'{case}-reference.png';render(a,a.data/r,w,h,'off','reference',ref)
        gt=np.array(Image.open(ref))
        scores={}
        for name,f in [('source-first',a.data/s),('display-first',ff)]:
            z=a.out/f'{case}-{name}.png';render(a,f,w,h,'V-M','lanczos',z)
            scores[name]=metrics(np.array(Image.open(z)),gt)
        (a.out/f'{case}-comparison.json').write_text(json.dumps({'case':case,'identity_max_code':int(d.max()),'scores':scores},indent=2))
        print(case,scores['source-first']['edge_mae'],scores['display-first']['edge_mae'],flush=True)
if __name__=='__main__':main()
