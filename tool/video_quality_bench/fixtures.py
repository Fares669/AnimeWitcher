"""Generate controlled full-resolution clips. No network; input sources are local files."""
from pathlib import Path
import argparse, json, subprocess, hashlib
import numpy as np
from PIL import Image, ImageDraw
from witness import CHART_SWATCH_RGB8, CHROMA_CB_CR, CHROMA_Y


def run(cmd, b=None):
    subprocess.run(cmd, input=b, check=True)


def framefile(frame, out):
    # Lossless packed RGB (BGR0); no chroma resampling at ingest.
    ff = ['ffmpeg','-nostdin','-v','error','-y','-f','rawvideo','-pix_fmt','rgb24',
          '-s',f'{frame.shape[1]}x{frame.shape[0]}','-r','24','-i','pipe:0','-frames:v','1',
          '-c:v','ffv1','-level','3','-threads','2','-pix_fmt','bgr0','-colorspace','rgb',
          '-color_trc','bt709','-color_primaries','bt709','-color_range','pc',str(out)]
    run(ff, frame.tobytes())


def chart(w,h):
    # Vector-like stress features rendered at 4x4 coverage per destination texel:
    # dark curves, closely spaced hairs, flat shadows/highlights, diagonal neutrals,
    # slim chromatic lines and crossing strokes. Coordinates in nominal 1080 units.
    # Work in strips: avoids allocating >1GB for the 4K chart.
    out = Image.new('RGB',(w,h))
    for j in range(0,h,64):
        n = min(64,h-j)
        canvas=Image.new('RGB',(w*4,n*4))
        d=ImageDraw.Draw(canvas); sy=4*h/1080; sx=4*w/1920
        def xy(p): return (round(p[0]*sx),round(p[1]*sy)-j*4)
        def poly(points,fill): d.polygon(list(map(xy,points)),fill=fill)
        for k,c in enumerate(CHART_SWATCH_RGB8):
            poly([(k*480,-1),((k+1)*480,-1),((k+1)*480,1081),(k*480,1081)],c)
        for k in range(22):
            points=[(x,140+5*k+.00009*(x-830)**2+15*np.sin(x/90+k/16)) for x in range(-2,1924,4)]
            d.line(list(map(xy,points)),fill=(10+4*k,12+4*k,20+4*k),width=max(1,round((.85+k%3*.55)*sy)))
        for k in range(20):
            points=[(x,430+5*k+.11*x+18*np.sin(x/75)) for x in range(-2,1924,4)]
            d.line(list(map(xy,points)),fill=(120,69,32) if k%4==0 else (41,34,32),width=max(1,round(sy*(.7+k%3*.4))))
        for k in range(35):
            x=35+k*53
            poly([(x,780),(x+18,782),(x+75,1013),(x+60,1013)],(143,161,185) if k%2==0 else (51,63,75))
        out.paste(canvas.resize((w,n),Image.Resampling.BOX),(0,j))
    return np.asarray(out)


def chroma_planes(w,h):
    if w % 2 or h % 2:
        raise ValueError('4:2:0 fixture dimensions must be even')
    luma=np.full((h,w),CHROMA_Y,dtype=np.uint8)
    cb=np.zeros((h//2,w//2),dtype=np.uint8);cr=np.zeros_like(cb)
    for k,(u,v) in enumerate(CHROMA_CB_CR):
        x,y=k%3,k//3
        tile=np.s_[y*cb.shape[0]//2:(y+1)*cb.shape[0]//2,
                   x*cb.shape[1]//3:(x+1)*cb.shape[1]//3]
        cb[tile]=u;cr[tile]=v
    return luma,cb,cr


def chroma_framefile(w,h,out):
    # Preserve the exact Y/Cb/Cr codes rather than re-encoding a raster to 4:2:0.
    ff=['ffmpeg','-nostdin','-v','error','-y','-f','rawvideo','-pix_fmt','yuv420p',
        '-s',f'{w}x{h}','-r','24','-i','pipe:0','-frames:v','1',
        '-vf','setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709',
        '-c:v','ffv1',
        '-threads','2','-pix_fmt','yuv420p','-colorspace','bt709','-color_trc','bt709',
        '-color_primaries','bt709','-color_range','tv',str(out)]
    run(ff,b''.join(p.tobytes() for p in chroma_planes(w,h)))


def extract(src,dst,vf, codec='ffv1'):
    # Separate clean references and first decoded H264 frame; no timestamp offsets.
    # Sources contain one study frame (except still-frozen input and motion tests).
    args=['ffmpeg','-nostdin','-v','error','-y','-i',str(src),'-frames:v','1']
    if vf: args+=['-vf',vf]
    args+=['-threads','2','-filter_threads','1','-c:v',codec,'-pix_fmt','yuv420p',
           '-colorspace','bt709','-color_range','tv','-color_primaries','bt709','-color_trc','bt709']
    if codec=='libx264': args+=['-crf','38','-preset','medium']
    run(args+[str(dst)])


def main():
    p=argparse.ArgumentParser()
    p.add_argument('out',type=Path);p.add_argument('--samples',type=Path,help='historical direct frame extracts more-{55,145,236,520}-ref.mkv; nama-{67,219}-ref.mkv')
    args=p.parse_args();d=args.out;d.mkdir(parents=True,exist_ok=True)
    cases={}
    if args.samples:
        for i in [55,145,236,520]:
            tag=f'more-{i}'; ref=d/f'{tag}-ref.mkv';extract(args.samples/f'{tag}-ref.mkv',ref,'')
            for label,w,h,cond in [('480-clean',854,480,'clean'),('720-compressed',1280,720,'crf38'),('1080-blur',1920,1080,'blur')]:
                inp=d/f'{tag}-{label}.mkv'
                vf=f'scale={w}:{h}:flags=area,setsar=1'+(',gblur=sigma=.85:planes=1' if cond=='blur' else '')
                extract(ref,inp,vf, 'libx264' if cond=='crf38' else 'ffv1')
                cases[f'{tag}-{label}']=(inp.name,ref.name,1920,1080)
        for i in [67,219]:
            tag=f'nama-{i}';ref=d/f'{tag}-ref.mkv'; extract(args.samples/f'{tag}-ref.mkv',ref,'')
            inp=d/f'{tag}-blur.mkv';extract(ref,inp,'gblur=sigma=.85:planes=1')
            cases[f'{tag}-blur']=(inp.name,ref.name,1360,1060)
    for w,h in [(854,480),(1280,720),(1920,1080),(2560,1440),(3840,2160)]:
        framefile(chart(w,h),d/f'chart-{h}.mkv')
    for s,t,w,h in [(480,1080,1920,1080),(720,1080,1920,1080),(1080,1080,1920,1080),(1080,1440,2560,1440),(2160,1080,1920,1080)]:
        cases[f'chart-{s}-{t}']=(f'chart-{s}.mkv',f'chart-{t}.mkv',w,h)
    for w,h in ((1280,720),(1920,1080)):
        chroma_framefile(w,h,d/f'chroma-{h}.mkv')
    cases['chroma-720-1080']=('chroma-720.mkv','chroma-1080.mkv',1920,1080)
    # Repeat the very same encoded intra packet. Decoding 8 different compressed
    # frames would silently change the intended capture as P-frames settle.
    for f in d.glob('*.mkv'):
        concat='ffconcat version 1.0\n'+('file '+f.name+'\nduration 0.041667\n')*8
        desc=d/'still.ffconcat'; desc.write_text(concat)
        tmp=d/'held.tmp';run(['ffmpeg','-nostdin','-v','error','-y','-f','concat','-safe','1','-i',str(desc),'-c','copy','-f','matroska',str(tmp)])
        tmp.replace(f)
    desc.unlink()
    (d/'cases.json').write_text(json.dumps(cases,indent=2)+'\n')
    (d/'input-sha256.json').write_text(json.dumps({f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in sorted(d.glob('*.mkv'))},indent=2)+'\n')
if __name__=='__main__':main()
