"""Export raw guarded measurements and lossless A/B assets with scene attribution."""
import argparse,csv,json,shutil,zipfile
from pathlib import Path
from statistics import mean
import numpy as np
from PIL import Image,ImageDraw,ImageFont
from provenance import digest, read_json

def writecsv(file,rows):
    if not rows:return
    keys=list(dict.fromkeys(k for row in rows for k in row))
    with file.open('w') as stream:
        writer=csv.DictWriter(stream,fieldnames=keys);writer.writeheader();writer.writerows(rows)

def export(d,out):
    out.mkdir(parents=True,exist_ok=True)
    quality=[]
    cases=read_json(d/'data'/'cases.json')
    for f in sorted((d/'results').glob('*.metrics')):
        x=read_json(f);a=read_json(f.with_suffix('.json'))
        if 'spatial_sentinel' not in a or not x:continue
        if 'capture_id' in a or 'capture_id' in x:
            case=cases.get(x['case'])
            if not case:continue
            _,ref,w,h=case
            gold=f.parent/f'ref-{Path(ref).stem}-{w}x{h}.png'
            gold_meta=read_json(gold.with_suffix('.json'))
            actual=f.with_suffix('.png')
            if not (x.get('capture_id')==a.get('capture_id') and
                    x.get('reference_capture_id')==gold_meta.get('capture_id') and
                    gold.is_file() and actual.is_file() and
                    digest(gold)==gold_meta.get('capture_sha256') and
                    digest(actual)==a.get('capture_sha256')):continue
        shaderlist=list(a['shaders'])
        if 'dark' in x['arm'] and (len(shaderlist)<3 or 'Clamp_Highlights' not in shaderlist[0] or 'Restore_CNN' not in shaderlist[2] or not any('adaptive-lines' in k.lower() for k in a['stages'])):continue
        x.update(rejected_capture_attempts=len(a['spatial_sentinel']['rejected_attempts']),min_input_correlation=a['spatial_sentinel']['correlation'],source_size=a['decoded'].removeprefix('decoded,').replace(',','x'))
        quality.append(x)
    writecsv(out/'quality.csv',quality)
    summary=[];trows=[];validity=[]
    for f in sorted((d/'timing').glob('*.json')):
        z=json.loads(f.read_text())
        validity.append({'clip':z['clip'],'arm':z['arm'],'run':z['run'],'valid':not z.get('invalid'),'rejected_attempts':len(z.get('spatial_rejections',z.get('failures',[])))})
        if z.get('invalid'):continue
        for n,(t,g) in enumerate(zip(z['frame_ms'],z['gap_ms'])):
            trows.append(dict(clip=z['clip'],arm=z['arm'],run=z['run'],frame=n+1,ms=t,gap_ms=g,cpu_ms_per_frame=z['cpu_ms'],rss_mib=z['rss_mib'],drop_counter_delta_run=z['drops_forced_no'][0]))
    writecsv(out/'timing.csv',trows);writecsv(out/'timing-validity.csv',validity)
    for clip,arm in sorted({(x['clip'],x['arm']) for x in trows}):
        rows=[x for x in trows if (x['clip'],x['arm'])==(clip,arm)];tt=[x['ms'] for x in rows]
        summary.append(dict(clip=clip,arm=arm,n=len(tt),mean_ms=mean(tt),p95_ms=np.percentile(tt,95),p95_gap_ms=np.percentile([x['gap_ms'] for x in rows],95),cpu_ms_per_frame=mean(x['cpu_ms_per_frame'] for x in rows),mean_process_peak_rss_mib=mean(x['rss_mib'] for x in rows)))
    writecsv(out/'timing-summary.csv',summary)
    order=[]
    for f in sorted((d/'order').glob('*-comparison.json')):
        z=json.loads(f.read_text())
        order.extend([{'case':z['case'],'arm':k,'identity_max_code':z['identity_max_code'],**v} for k,v in z['scores'].items()])
    writecsv(out/'order.csv',order)
    f=d/'temporal'/'temporal.json'
    if f.exists():shutil.copyfile(f,out/'temporal.json')
    shutil.copyfile(d/'data'/'input-sha256.json',out/'input-sha256.json')
    return quality,summary

def images(d,out):
    # These are actual pixel crops, not generative/re-created comparisons.
    v=out/'Visuals';v.mkdir(parents=True,exist_ok=True)
    records=[];font=ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',19)
    for case,region in [('more-55-720-compressed',(510,305,746,460)),('more-145-1080-blur',(843,260,1079,415))]:
        panel=[];short='-'.join(case.split('-')[:2])
        paths=[('Clean master',d/'results'/f'ref-{short}-ref-1920x1080.png')]
        paths += [(a,d/'results'/f'{case}__{a}.png') for a in ('Off-bilinear','Vyse-M-matched','A-S-stock','A-S-integrated','A-S-dark2')]
        for title,path in paths:
            if not path.exists():continue
            if 'dark' in title:
                seq=list(json.loads(path.with_suffix('.json').read_text())['shaders'])
                if 'Clamp_Highlights' not in seq[0]:continue
            f=v/(case+'_'+title.replace(' ','-')+'.png');shutil.copyfile(path,f);records.append(f)
            with Image.open(f) as im:panel.append((title,im.crop(region).resize((472,310),Image.Resampling.NEAREST)))
        sheet=Image.new('RGB',(3*472,2*(310+36)+45),(19,24,31));txt=ImageDraw.Draw(sheet)
        for i,(l,crop) in enumerate(panel):x=i%3*472;y0=i//3*346;sheet.paste(crop,(x,y0+31));txt.text((x+10,y0+3),l,fill='white',font=font)
        txt.text((10,701),case+' | Identical crop, 2x nearest | Morevna Project, CC BY-SA 4.0',fill='white',font=font)
        f=v/(case+'_details-2x.png');sheet.save(f);records.append(f)
    license=v/'CREDITS.txt';license.write_text('Source: Morevna Project, Morevna Episode 3.0.2 (English).\nhttps://morevnaproject.org/anime/episode-3/\nhttps://commons.wikimedia.org/wiki/File:Morevna_Episode_3.0.2_(English).webm\nFrame extractions, simulated degradation, shader rendering and comparison panels are adaptations under CC BY-SA 4.0.\nhttps://creativecommons.org/licenses/by-sa/4.0/\nA-S-integrated = reference mpv GLSL pipeline + Lanczos3 and new AutoPre; not a capture of iOS. A-S-dark2 adds optional medium lines. Both use original S weights. See report for renderer and limits.\n')
    with zipfile.ZipFile(out/'AnimeWitcher-Full-HD-comparisons.zip','w',zipfile.ZIP_STORED) as z:
        for f in records+[license]:z.write(f,f.name)
def main():
    p=argparse.ArgumentParser();p.add_argument('evidence',type=Path);p.add_argument('out',type=Path);p.add_argument('--images',action='store_true');a=p.parse_args()
    q,t=export(a.evidence,a.out)
    if a.images:images(a.evidence,a.out)
    print(f'{len(q)} valid quality cases; {len(t)} timing groups')
if __name__=='__main__':main()
