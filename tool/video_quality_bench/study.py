"""Controlled offscreen mpv render API comparisons, never device performance."""
import argparse, hashlib, json, os, re, subprocess
from pathlib import Path
import numpy as np
from PIL import Image
from scipy import ndimage as ndi
from provenance import cached, capture_key, digest, key_id, write_json
from witness import fixture_kind, fixture_witness, rgb_thumb, thumbnail_witness, valid_thumbnail

LUMA=(.2126,.7152,.0722)
def y(im):
    x=np.asarray(im,dtype=np.float32)
    return (x[...,0]*LUMA[0]+x[...,1]*LUMA[1]+x[...,2]*LUMA[2])/255
def grad(a):
    return (ndi.sobel(a,axis=1,mode='nearest')/8,ndi.sobel(a,axis=0,mode='nearest')/8)
def local_avg(a):return ndi.gaussian_filter(a,1.5,mode='nearest',truncate=3.5)
def metrics(o,r):
    # Exclude tiny mattes and resampler border differences from stress scores.
    o=np.asarray(o)[4:-4,4:-4];r=np.asarray(r)[4:-4,4:-4]
    a,b=y(o),y(r); e=a-b; dx,dy=grad(a);gx,gy=grad(b)
    g=np.hypot(gx,gy); m=g>max(.01,float(np.percentile(g,88)))
    gv=np.hypot(dx-gx,dy-gy)
    mu,mv=local_avg(a),local_avg(b)
    va=np.maximum(local_avg(a*a)-mu*mu,0);vb=np.maximum(local_avg(b*b)-mv*mv,0)
    cov=local_avg(a*b)-mu*mv
    ss=(2*mu*mv+.0001)*(2*cov+.0009)/((mu*mu+mv*mv+.0001)*(va+vb+.0009))
    hi=ndi.maximum_filter(b,5);lo=ndi.minimum_filter(b,5)
    excess=np.maximum(0,np.maximum(a-hi,lo-a))
    mse=float(np.mean(e*e)); dark=b<.12;light=b>.85
    return dict(y_psnr_db=None if mse==0 else -10*np.log10(mse),
      y_ssim=float(ss.mean()),edge_mae=float(gv[m].mean()) if m.any() else None,
      edge_gain=float(np.hypot(dx,dy)[m].mean()/g[m].mean()) if m.any() else None,
      gradient_mae=float(gv.mean()),luma_bias_8bit=float(e.mean()*255),
      abs_rgb_8bit=float(np.mean(np.abs(o.astype(np.int16)-r.astype(np.int16)))),
      overshoot_8bit=float(excess.mean()*255),
      shadow_bias_8bit=float(e[dark].mean()*255) if dark.any() else None,
      highlight_bias_8bit=float(e[light].mean()*255) if light.any() else None)
def geometry_chart(o,ref):
    # Count covered pixels inside the 20 parallel strokes on the gray panel
    # using the same fixed mid-luma threshold on prediction and ground truth.
    def width(im):
        a=y(im);h,w=a.shape; rows=np.arange(h)[:,None]
        # At x in grey 3rd panel, select y-band covering exactly the 20 narrow
        # parallel strokes. Fixed threshold half between dark stroke/background.
        x0=round(w*1030/1920);x1=round(w*1370/1920);x=np.arange(x0,x1)*1920/w
        base=(430+.11*x+18*np.sin(x/75))*h/1080
        mask=(rows>=base-4*h/1080)&(rows<=base+101*h/1080)
        return float(((a[:,x0:x1]<.46)&mask).sum()/len(x)/20)
    return width(o)-width(ref)

def options(kind):
    l=kind!='bilinear'; c='lanczos' if l else 'bilinear'
    op={'SCALE':c,'DSCALE':c,'CSCALE':('spline36' if kind=='reference' else c),
        'LINEAR_UP':('yes' if kind=='linear' else 'no'),
        'LINEAR_DOWN':('yes' if kind=='linear' else 'no'),
        'SIGMOID':('yes' if kind=='sigmoid' else 'no'),'CORRECT_DOWN':'yes','ALL_PASSES':'1','SHORT_CAPTURE':'1'}
    if kind=='geometry':op['CSCALE']='bilinear'
    if kind=='chroma':op['SCALE']=op['DSCALE']='bilinear'
    if l:op.update(RADIUS='3',RING='.7')
    return {'AW_PROBE_'+k:v for k,v in op.items()}
def chain(mode,root,auto=None,dark=None):
    if mode=='off': seq=[]
    else:
        size=mode.split('-')[-1];scalePrefix='Anime4K_'
        seq=['Clamp_Highlights','Restore_CNN_'+size]
        if mode.startswith('A-'):
            seq+=['Upscale_CNN_x2_'+size,'AutoDownscalePre_x2','AutoDownscalePre_x4']
            if size!='S': seq+=['Upscale_CNN_x2_'+('M' if size=='VL' else 'S')]
        seq=[auto/('AutoPre-'+f.split('_')[-1]+'.glsl') if auto and f.startswith('AutoDownscale') else root/(scalePrefix+f+'.glsl') for f in seq]
    if dark:seq.insert(1 if seq else 0,dark)
    return ':'.join(str(p.resolve()) for p in seq)
def renderer_line(stderr):
    # The probe prints GL_VERSION | GL_RENDERER. Dependency/cache warnings can
    # appear first, so don't accidentally record a warning as the renderer.
    return next((line for line in stderr.splitlines() if ' | ' in line), 'unreported GL renderer')


def readback_options(lines,env):
    opts={l.split(',')[1]:l.split(',')[2] for l in lines if l.startswith('option,')}
    for k,j in [('scale','SCALE'),('dscale','DSCALE'),('cscale','CSCALE'),('linear-upscaling','LINEAR_UP'),('linear-downscaling','LINEAR_DOWN'),('sigmoid-upscaling','SIGMOID')]:
        if opts.get(k)!=env['AW_PROBE_'+j]:
            raise ValueError(f'option {k}: wanted {env["AW_PROBE_"+j]}, got {opts.get(k)}')
    return opts


def render(args,inp,w,h,mode,kind,target,auto=None,dark=None):
    target=Path(target);log=target.with_suffix('.json')
    env={**os.environ,**options(kind)}
    sh=chain(mode,args.shaders,auto=auto,dark=dark)
    paths=sh.split(':') if sh else []
    key=capture_key(inp,args.probe,w,h,paths,mode,kind,env,
                    arm={'entry':'capture','source_frame':0})
    old=cached(log,key,target)
    if old and 'spatial_sentinel' in old:
        return old
    # An interrupted or now-invalid replacement must never leave the old sidecar
    # looking like an accepted result for this new run.
    log.unlink(missing_ok=True)
    ppm=target.with_suffix('.ppm')
    # Independent decoder thumbnail: a stable, nonzero row is NOT a valid
    # image. Some headless drivers returned a single lit scanline consistently.
    tn=subprocess.check_output(['ffmpeg','-nostdin','-v','error','-i',str(inp),'-frames:v','1','-vf','scale=64:36:flags=area','-threads','1','-f','rawvideo','-pix_fmt','rgb24','-'])
    source=np.frombuffer(tn,np.uint8).reshape((36,64,3))
    if source.mean(axis=-1).std()<2:raise ValueError('scene unsuited to spatial sentinel')
    failures=[]
    for attempt in range(12):
        ppm.unlink(missing_ok=True)
        p=subprocess.run([args.probe,inp,sh,str(w),str(h),'capture',ppm],capture_output=True,env=env,timeout=140,text=True)
        if p.returncode or not ppm.is_file():
            lines=p.stderr.splitlines()
            failures.append('renderer-error: '+(lines[-1] if lines else f'exit {p.returncode}'))
            continue
        try:
            with Image.open(ppm) as im: candidate=im.transpose(Image.Transpose.FLIP_TOP_BOTTOM)
        except OSError:
            failures.append('unreadable capture');continue
        if candidate.size!=(w,h) or candidate.mode!='RGB':
            failures.append(f'wrong capture shape or format: {candidate.size} {candidate.mode}');continue
        witness=thumbnail_witness(rgb_thumb(candidate),source)
        if not valid_thumbnail(witness):
            failures.append(f"content mismatch corr={witness['correlation']:.3f}, MAE={witness['thumbnail_mae_8bit']:.3f}")
            continue
        fixture_stats, rejected=fixture_witness(np.asarray(candidate),fixture_kind(inp))
        if rejected:
            failures.append('; '.join(rejected));continue
        break
    else: raise RuntimeError(f'{p.args}: {failures} {p.stderr[-1200:]}')
    lines=p.stdout.splitlines();names=list(dict.fromkeys(l.split("':",1)[0][6:] for l in lines if l.startswith("pass '")))
    assert any('Restore-CNN' in x for x in names) == (mode!='off'),(mode,names)
    assert sum('user shader:' in x for x in names)>0 or mode=='off'
    opts=readback_options(lines,env)
    if dark:assert any('adaptive-lines' in x.lower() for x in names),names
    candidate.save(target,compress_level=2); ppm.unlink()
    record={'spatial_sentinel':{**witness,**fixture_stats,'rejected_attempts':failures},
            'options':opts,'stages':names,'decoded':next(l for l in lines if l.startswith('decoded,')),
            'shaders':{Path(x['path']).name:x['sha256'] for x in key['shaders']},
            'renderer':renderer_line(p.stderr),'provenance':key,'capture_id':key_id(key),
            'capture_sha256':digest(target)}
    write_json(log,record)
    return record
def mats(case,candidates,dark):
    # Tier before/after is a matched isolated variable; native physical routes
    # are not claimed. Compressed and blurred scenes span 2 open works.
    base=[('Off-bilinear','off','bilinear',None,None),('Off-lanczos','off','lanczos',None,None),
          ('A-S-stock','A-S','bilinear',None,None),('A-S-lanczos','A-S','lanczos',None,None)]
    if case.startswith('chroma-'):
        return base[:2] + [('G-only','off','geometry',None,None),('C-only','off','chroma',None,None)]
    if not case.startswith('chart-2160'):
        base+= [('Vyse-M-matched','V-M','bilinear',None,None),('A-M-stock','A-M','bilinear',None,None)]
    if case in ('more-145-1080-blur','nama-67-blur','more-55-720-compressed','chart-720-1080'):
        base+=[('Vyse-VL-matched','V-VL','bilinear',None,None),('A-VL-stock','A-VL','bilinear',None,None)]
    if case in ('chart-720-1080','chart-2160-1080','more-55-720-compressed','more-145-1080-blur'):
        base += [('Off-linear','off','linear',None,None),('Off-sigmoid','off','sigmoid',None,None),
            ('G-only','off','geometry',None,None),('C-only','off','chroma',None,None)]
    if candidates:base.append(('A-S-integrated','A-S','lanczos',candidates,None))
    elif dark:base.append(('A-S-candidate','A-S','lanczos',None,None))
    if dark:
        base.append(('A-S-dark2','A-S','lanczos',candidates,dark[1]))
        if case in ('chart-1080-1080','more-145-1080-blur'):
            base.extend([(f'A-S-dark{i}','A-S','lanczos',candidates,dark[i-1]) for i in [1,3,4]])
    return base
def main():
    p=argparse.ArgumentParser();p.add_argument('data',type=Path);p.add_argument('out',type=Path);p.add_argument('--probe',required=True,type=Path);p.add_argument('--shaders',required=True,type=Path);p.add_argument('--auto',type=Path);p.add_argument('--dark',nargs=4,type=Path);p.add_argument('--cases',nargs='+');p.add_argument('--arm-regex',default='.*')
    a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
    choices=json.loads((a.data/'cases.json').read_text())
    hashes=json.loads((a.data/'input-sha256.json').read_text())
    for fname in sorted({p for k in a.cases or choices for p in choices[k][:2]}):
        if hashlib.sha256((a.data/fname).read_bytes()).hexdigest()!=hashes[fname]:
            raise ValueError(f'input no longer matches prepared fixture: {fname}')
    for case in a.cases or choices:
        src,ref,w,h=choices[case];r=a.out/f'ref-{Path(ref).stem}-{w}x{h}.png'
        reference_record=render(a,a.data/ref,w,h,'off','reference',r)
        with Image.open(r) as im: reference=np.array(im)
        for tag,mode,kind,auto,dark in mats(case,a.auto,a.dark):
            if not re.fullmatch(a.arm_regex,tag):continue
            f=a.out/f'{case}__{tag}.png';score=f.with_suffix('.metrics')
            output_record=render(a,a.data/src,w,h,mode,kind,f,auto,dark)
            with Image.open(f) as im: arr=np.array(im)
            m=metrics(arr,reference)
            if case.startswith('chart-'):m['stroke_width_bias_px']=geometry_chart(arr,reference)
            write_json(score,dict(case=case,arm=tag,capture_id=output_record['capture_id'],
                                  reference_capture_id=reference_record['capture_id'],**m))
            print(case,tag,'%.4f'%m['edge_mae'] if m['edge_mae'] is not None else 'no reference luma edge',flush=True)
if __name__=='__main__':main()
