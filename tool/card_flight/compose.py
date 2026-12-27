#!/usr/bin/env python3
"""Compose paired CardFlight PNG sequences without changing their timing."""

import argparse
import json
import subprocess
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


REPO = Path(__file__).resolve().parents[2]
FONTS = REPO / 'assets' / 'fonts' / 'readex_pro'
PALETTE = {
    'background': '#0c1018',
    'text': '#f4f3fa',
    'muted': '#aab4c7',
    'old': '#ffa668',
    'new': '#68e9c0',
    'stroke': '#303a4b',
}
LABELS = {
    'start': 'SOURCE CARD',
    'open': 'OPEN DETAILS',
    'drag': 'FINGER DOWN  /  SWIPE',
    'hold': 'FINGER STILL DOWN  /  HOLD',
    'up': 'FINGER STILL DOWN  /  MOVE UP',
    'down': 'FINGER STILL DOWN  /  MOVE DOWN',
    'retract': 'FINGER STILL DOWN  /  RETRACT',
    'commit': 'FINGER UP  /  BACK COMMITTED',
    'cancel': 'FINGER UP  /  BACK CANCELED',
    'landed': 'BACK TO THE SAME CARD',
    'restored': 'DETAILS RESTORED',
}


def font(weight, size):
    return ImageFont.truetype(str(FONTS / f'ReadexPro-{weight}.ttf'), size)


def compose(before, after, output):
    m1 = json.loads((before / 'capture.json').read_text())
    m2 = json.loads((after / 'capture.json').read_text())
    if m1 != m2:
        raise ValueError('The two captures do not share a timeline and renderer')
    w, h, fps, n = (m1[key] for key in ('width', 'height', 'fps', 'frames'))
    if (w, h, fps) != (390, 844, 30) or n <= 0:
        raise ValueError('Expected matching 390×844 captures at 30 fps')
    phases = m1['phases']
    if (not phases or phases[0]['frame'] != 0 or
            sorted({p['frame'] for p in phases}) != [p['frame'] for p in phases] or
            phases[-1]['frame'] >= n):
        raise ValueError('Invalid phase markers')

    cw, ch = 1000, 1060
    left, right, top = 74, 536, 144
    title, pill, small = font('Bold', 38), font('Bold', 19), font('Regular', 15)
    output.parent.mkdir(parents=True, exist_ok=True)
    command = [
        'ffmpeg', '-loglevel', 'error', '-y',
        '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{cw}x{ch}',
        '-r', str(fps), '-i', 'pipe:0', '-an', '-c:v', 'libx264',
        '-crf', '19', '-pix_fmt', 'yuv420p', '-movflags', '+faststart',
        str(output),
    ]
    phase = 0
    with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
        try:
            for i in range(n):
                if phase + 1 < len(phases) and i == phases[phase + 1]['frame']:
                    phase += 1
                stage = phases[phase]['label']
                border = (PALETTE['new'] if stage == 'commit' else
                          PALETTE['old'] if stage == 'cancel' else
                          PALETTE['stroke'])
                canvas = Image.new('RGB', (cw, ch), PALETTE['background'])
                d = ImageDraw.Draw(canvas)
                d.text((500, 41), 'CardFlight', font=title, anchor='mm',
                       fill=PALETTE['text'])
                d.text((500, 77), m1['renderer'], font=small, anchor='mm',
                       fill=PALETTE['muted'])
                for folder, x, label, color in (
                    (before, left, 'BEFORE', PALETTE['old']),
                    (after, right, 'AFTER', PALETTE['new']),
                ):
                    d.text((x + w // 2, 117), label, font=pill, anchor='mm',
                           fill=color)
                    d.rounded_rectangle((x - 3, top - 3, x + w + 2, top + h + 2),
                                        7, fill=border)
                    with Image.open(folder / f'frame_{i:04d}.png') as pic:
                        if pic.size != (w, h):
                            raise ValueError(f'Wrong frame size at {folder}, {i}')
                        canvas.paste(pic.convert('RGB'), (x, top))

                d.text((500, 1017), LABELS[stage], font=pill, anchor='mm',
                       fill=PALETTE['text'] if border == PALETTE['stroke'] else border)
                d.line((left, 1041, right + w, 1041), width=3, fill=PALETTE['stroke'])
                d.line((left, 1041, left + int((right + w - left) * i / (n - 1)), 1041),
                       width=3, fill=PALETTE['new'])
                for entry in phases:
                    if entry['label'] in ('commit', 'cancel'):
                        x = left + int((right + w - left) * entry['frame'] / (n - 1))
                        d.ellipse((x - 4, 1037, x + 4, 1045), fill=PALETTE['text'])
                encoder.stdin.write(canvas.tobytes())
        finally:
            encoder.stdin.close()
        if encoder.wait() != 0:
            raise RuntimeError('FFmpeg failed to encode the comparison')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('before', type=Path)
    parser.add_argument('after', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    compose(args.before, args.after, args.output)
