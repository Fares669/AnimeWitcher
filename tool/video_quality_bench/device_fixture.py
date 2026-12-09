"""Generate ordinary tagged H.264 playback fixtures for physical-device A/B.

Encoding/decoding these clips on a workstation is NOT evidence that VideoToolbox
was active; the playback test must record the active route on the device.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

import numpy as np

from fixtures import chroma_planes
from provenance import digest, write_json
from witness import CHROMA_CB_CR, CHROMA_Y, chroma_rgb8

TARGETS = {720: (1280, '3.2'), 1080: (1920, '4.1'), 2160: (3840, '5.1')}
FPS = 24
STAMPS = (0, 1, 2)


def decode_planes(path, w, h, stamp):
    frame = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-threads', '1', '-ss', str(stamp),
        '-i', str(path), '-map', '0:v:0', '-frames:v', '1', '-threads', '1',
        '-pix_fmt', 'yuv420p', '-f', 'rawvideo', '-'])
    n = w * h
    a = np.frombuffer(frame, np.uint8)
    if len(a) != n * 3 // 2:
        raise ValueError(f'{path}: wrong decoded size at {stamp}s: {len(a)} bytes')
    return hashlib.sha256(frame).hexdigest(), (
        a[:n].reshape(h, w), a[n:5*n//4].reshape(h//2, w//2), a[5*n//4:].reshape(h//2, w//2))


def sample_medians(planes):
    medians = []
    for i in range(len(CHROMA_CB_CR)):
        medians.append([])
        for p in planes:
            h, w = p.shape
            x, y = round(w * (i % 3 + .5) / 3), round(h * (i // 3 + .5) / 2)
            # Skip both chroma boundaries and H.264 deblocking at the outer edges.
            medians[-1].append(int(np.median(p[y-8:y+9, x-8:x+9])))
    return medians


def build(out, h):
    w, level = TARGETS[h]
    path = out / f'aw-chroma-{h}p-bt709.mp4'
    temporary = path.with_suffix('.tmp.mp4')
    expected = [(CHROMA_Y, *uv) for uv in CHROMA_CB_CR]
    subprocess.run([
        'ffmpeg', '-nostdin', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'yuv420p',
        '-s', f'{w}x{h}', '-r', str(FPS), '-i', 'pipe:0', '-filter_threads', '1',
        '-vf', 'setparams=range=limited:color_primaries=bt709:color_trc=bt709:colorspace=bt709,loop=loop=-1:size=1',
        '-frames:v', str(3 * FPS), '-an', '-c:v', 'libx264', '-threads', '2', '-preset', 'fast',
        '-profile:v', 'high', '-level:v', level, '-g', str(FPS), '-sc_threshold', '0', '-bf', '0',
        '-crf', '12', '-pix_fmt', 'yuv420p', '-color_range', 'tv', '-colorspace', 'bt709',
        '-color_primaries', 'bt709', '-color_trc', 'bt709', '-chroma_sample_location', 'left',
        '-movflags', '+faststart+write_colr', str(temporary)],
        input=b''.join(plane.tobytes() for plane in chroma_planes(w,h)), check=True)
    stream = json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-show_streams', '-select_streams', 'v:0', '-of', 'json',
        str(temporary)]))['streams'][0]
    tags = {k: stream[k] for k in ('codec_name','profile','width','height','pix_fmt','color_range',
                                   'color_space','color_transfer','color_primaries','chroma_location',
                                   'avg_frame_rate','nb_frames')}
    tag_expected = ('h264','High',w,h,'yuv420p','tv','bt709','bt709','bt709','left','24/1','72')
    if tuple(tags.values()) != tag_expected:
        raise ValueError(f'not a tagged H.264 high-profile fixture: {tags}')
    stamps = []
    for stamp in STAMPS:
        frame_hash, planes = decode_planes(temporary, w, h, stamp)
        centers = sample_medians(planes)
        error = int(np.max(np.abs(np.asarray(centers) - expected)))
        if error > 2:
            raise ValueError(f'bad fixture centers {error}/255 at {stamp}s, wanted {expected}, got {centers}')
        stamps.append({'seconds':stamp, 'decoded_frame_sha256':frame_hash, 'center_ycbcr8':centers,
                       'max_center_error_codes':error})
    temporary.replace(path)
    return {'path':path.name, 'file_sha256':digest(path), 'stream':tags, 'samples':stamps}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('out',type=Path)
    p.add_argument('--heights',choices=TARGETS,type=int,nargs='+',default=list(TARGETS))
    args = p.parse_args(); args.out.mkdir(parents=True,exist_ok=True)
    clips = [build(args.out,h) for h in dict.fromkeys(args.heights)]
    write_json(args.out/'manifest.json', {
        'ffmpeg':subprocess.check_output(['ffmpeg','-version'],text=True).splitlines()[0],
        'sample_centers_normalized': [[(k % 3 + .5) / 3, (k // 3 + .5) / 2] for k in range(6)],
        'expected_rgb8':chroma_rgb8().astype(int).tolist(), 'clips':clips})
    for clip in clips:
        print(clip['file_sha256'],clip['path'],flush=True)


if __name__ == '__main__':main()
