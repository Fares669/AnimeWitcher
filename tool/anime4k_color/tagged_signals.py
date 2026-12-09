#!/usr/bin/env python3
"""Actual Vulkan libplacebo color controls. See color-and-clamp.md for scope.

Checks flat-field YCbCr matrices/ranges analytically; verifies true ten-bit
PQ/HLG/SDR by preserving coded levels not representable in an eight-bit FBO.
The diagnostic never feeds HDR through an SDR-trained shader. CPU NumPy +
FFmpeg with Vulkan/libplacebo are required. No online inputs or Apple GPU.
"""
import json
import subprocess as sp
import tempfile
from pathlib import Path
import zipfile

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
W, H, BW = 256, 64, 16
COLS = W // BW
Y = [16,17,20,35,65,112,175,218,234,235,50,82,123,170,88,182]
U = [128]*10 + [140,110,148,121,133,115]
V = [128]*10 + [109,151,111,137,159,99]
MATRICES = [('smpte170m','smpte170m',.299,.114),
            ('bt709','bt709',.2126,.0722),('bt2020nc','bt2020',.2627,.0593)]


def samples(bits, limited):
    channels = [np.array(x, dtype='f8') for x in [Y,U,V]]
    if not limited:
        channels[0] = np.rint((channels[0]-16)*255/219)
        for i in [1,2]: channels[i] = np.rint((channels[i]-128)*255/224+128)
    if bits == 10:
        for i,arr in enumerate(channels):
            # Include low bits that an 8-bit image cannot preserve, including
            # consecutive near-black and near-white values on neutral bars.
            arr *= 4
            if i == 0:
                arr[:10] = [64,65,66,67,68,932,933,934,935,936] if limited else [0,1,2,3,4,1019,1020,1021,1022,1023]
            else: arr[10:] += np.arange(COLS-10) % 4
    return channels


def render(wd, raw, in_fmt, out_fmt, lim, matrix, prim, transfer, shader=False, siting='left'):
    rgb = out_fmt == 'rgba'
    out_matrix = 'gbr' if rgb else matrix
    out_range = 'pc' if rgb or not lim else 'tv'
    cmd = ['ffmpeg','-v','error','-nostdin','-init_hw_device','vulkan=v:0','-filter_hw_device','v',
        '-threads','1','-filter_threads','1','-f','rawvideo','-pixel_format',in_fmt,'-video_size',f'{W}x{H}',
        '-color_range','tv' if lim else 'pc','-colorspace',matrix,'-color_primaries',prim,'-color_trc',transfer,
        '-chroma_sample_location',siting,'-i','pipe:0','-vf',
        f'format={in_fmt},hwupload,libplacebo=format={out_fmt}:colorspace={out_matrix}:range={out_range}:color_primaries={prim}:color_trc={transfer}:'
        'upscaler=lanczos:downscaler=lanczos:disable_linear=1:sigmoid=0:dithering=none:peak_detect=0'
        +(':custom_shader_path=restore.glsl' if shader else '') +f',hwdownload,format={out_fmt}',
        '-frames:v','1','-threads','1','-f','rawvideo','pipe:1']
    p=sp.run(cmd,input=raw,cwd=wd,capture_output=True,timeout=60)
    if p.returncode: raise RuntimeError(p.stderr.decode())
    return p.stdout


def pack(cs, bits):
    return b''.join(np.tile(np.repeat(c, BW//ss),(H//ss,1)).astype('u1' if bits==8 else '<u2').tobytes()
                    for c,ss in zip(cs,(1,2,2)))


def rgb(data): return np.frombuffer(data,'u1').reshape(H,W,4).astype('i2')[:,:,:3]


def main():
    report={'source':'256x64 deterministic neutral + color bars; 4:2:0, YUV range/matrix explicit',
            'renderer':'FFmpeg/libplacebo Vulkan; not an app capture, device display or HDR tone mapper',
            'sdr':[],'high_depth':[]}
    with tempfile.TemporaryDirectory() as t:
        wd=Path(t)
        with zipfile.ZipFile(ROOT/'assets/anime4k-preview/Anime4K_v4.0.zip') as ar:
            (wd/'restore.glsl').write_bytes(ar.read('Anime4K_Clamp_Highlights.glsl')+b'\n'+ar.read('Anime4K_Restore_CNN_S.glsl'))
        for m,p,kr,kb in MATRICES:
            for lim in [True,False]:
                cs=samples(8,lim); raw=pack(cs,8)
                out = rgb(render(wd,raw,'yuv420p','rgba',lim,m,p,'bt709'))
                restored=rgb(render(wd,raw,'yuv420p','rgba',lim,m,p,'bt709',shader=True))
                centers=out[H//2,BW//2::BW,:]
                yy=(cs[0]-(16 if lim else 0))/(219 if lim else 255)
                u=(cs[1]-128)/(224 if lim else 255);v=(cs[2]-128)/(224 if lim else 255)
                r=yy+2*(1-kr)*v;b=yy+2*(1-kb)*u;g=(yy-kr*r-kb*b)/(1-kr-kb)
                ref=np.rint(np.clip(np.stack((r,g,b),axis=-1),0,1)*255)
                delta=abs(centers-ref)
                assert delta.max()<=1,(m,lim,delta)
                diff=restored[H//2,BW//2::BW,:]-centers
                report['sdr'].append({'matrix':m,'range':'limited' if lim else 'full',
                    'flat_rgb_abs_error_to_analytic_max':int(delta.max()),
                    'flat_rgb_abs_error_to_analytic_mean':round(float(delta.mean()),4),
                    'restoreS_minus_off_max_abs_flat_rgb':int(abs(diff).max()),
                    'restoreS_minus_off_mean_flat_rgb':round(float(diff.mean()),4)})
                if m=='bt709' and lim:
                    centered=rgb(render(wd,raw,'yuv420p','rgba',lim,m,p,'bt709',siting='center'))
                    d=abs(out-centered)
                    report['siting_control_left_vs_center_rgb8']={'whole_max_abs':int(d.max()),
                        'changed_channels':int((d!=0).sum()),'flat_center_max_abs':int(d[H//2,BW//2::BW,:].max())}
        # Test in a format that can carry the actual ten bits, not an 8-bit
        # screenshot. Retain the same transfer/primaries/range in this control.
        for transfer in ['bt2020-10','smpte2084','arib-std-b67']:
            for lim in [True,False]:
                cs=samples(10,lim);raw=pack(cs,10)
                data=render(wd,raw,'yuv420p10le','yuv420p10le',lim,'bt2020nc','bt2020',transfer)
                y=np.frombuffer(data,'<u2',W*H).reshape(H,W)
                out=y[H//2,BW//2::BW].astype('i4')
                delta=out-cs[0]
                report['high_depth'].append({'input_transfer':transfer,'range':'limited' if lim else 'full',
                    'flat_y10_max_abs_error':int(abs(delta).max()),
                    'neutral_y10_in':cs[0][:10].astype(int).tolist(),'neutral_y10_out':out[:10].tolist()})
                # This is an empirical control. HDR/availability failures are
                # reported rather than silently accepting an 8-bit carrier.
    print(json.dumps(report,indent=2))


if __name__=='__main__': main()
