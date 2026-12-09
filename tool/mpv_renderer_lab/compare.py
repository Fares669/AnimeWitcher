#!/usr/bin/env python3
"""Compare caller-built libmpv libraries on one embedded EGL/OpenGL host."""
from argparse import ArgumentParser
from hashlib import sha256
from pathlib import Path
import itertools
import json
import os
import random
import re
import subprocess

from PIL import Image
import numpy as np


def arm(text):
    name, sep, libs = text.partition('=')
    dirs, mark, renderer = libs.partition('@')
    if (not sep or not re.fullmatch(r'[A-Za-z0-9_-]+', name) or not dirs
            or (mark and renderer not in {'gpu', 'gpu-next'})):
        raise ValueError(f'Bad arm: {text!r}')
    return name, dirs, renderer


def image(path):
    with Image.open(path) as im:
        return np.array(im.convert('RGB').transpose(Image.Transpose.FLIP_TOP_BOTTOM))


def thumbnail(im):
    return np.asarray(
        Image.fromarray(im).resize((64, 36), Image.Resampling.BOX)
    ).mean(axis=2)


def spatial(rgb, reference):
    t = thumbnail(rgb)
    r = thumbnail(reference)
    corr = float(np.corrcoef(t.ravel(), r.ravel())[0, 1]) if t.std() > 2 and r.std() > 2 else 0
    mae = float(np.abs(t - r).mean())
    return {'rho': corr, 'mean_abs': mae, 'passed': corr > .88 and mae < 18}


def digest(o):
    return sha256(o.tobytes()).hexdigest()


def details(s, tag):
    return dict(line.split(',', 2)[1:] for line in s.splitlines() if line.startswith(tag + ','))


def evidence(s):
    if 'Using the gpu-next renderer.' in s:
        pattern = r"Spent ([0-9.]+) ms on shader: ([^\r\n]+)"
        return [(n, float(ms)) for ms, n in re.findall(pattern, s) if float(ms) > 0]
    pattern = r"^pass '([^']+)': last ([1-9][0-9]*)us "
    return [(n, int(us) / 1000.) for n, us in re.findall(pattern, s, re.M)]


def luma_psnr(rgb, reference):
    delta = (rgb.astype(np.float32) - reference) @ np.array([.2126, .7152, .0722])
    mse = np.mean(delta[4:-4, 4:-4] ** 2)
    return None if mse == 0 else float(10 * np.log10(255 ** 2 / mse))


def main():
    p = ArgumentParser(description=__doc__)
    p.add_argument('--probe', type=Path, required=True)
    p.add_argument('--input', type=Path, required=True, help='repeat one 4:2:0 frame with distinct PTS')
    p.add_argument('--reference', type=Path, required=True, help='reference RGB still, top-left first')
    p.add_argument('--shaders', type=Path, required=True, help='extracted upstream Clamp and Restore S')
    p.add_argument('--arm', type=arm, action='append', required=True,
                   help='name=colon-separated-library-directories[@gpu|@gpu-next]')
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--size', default='1280x720')
    p.add_argument('--driver', choices=('llvmpipe', 'softpipe'), default='llvmpipe')
    p.add_argument('--capture-attempts', type=int, default=3)
    p.add_argument('--rounds', type=int, default=0, help='randomized software timing rounds')
    a = p.parse_args()
    if len({name for name, _, _ in a.arm}) != len(a.arm):
        p.error('arm names must be distinct')
    w, h = map(int, a.size.split('x'))
    a.out.mkdir(parents=True, exist_ok=True)
    (a.out / 'cache').mkdir(exist_ok=True)
    static = {
        **os.environ,
        'LIBGL_ALWAYS_SOFTWARE': '1',
        'LP_NUM_THREADS': '3',
        'GALLIUM_DRIVER': a.driver,
        'EGL_PLATFORM': 'surfaceless',
        'XDG_CACHE_HOME': str((a.out / 'cache').resolve()),
        'AW_PROBE_SCALE': 'lanczos',
        'AW_PROBE_DSCALE': 'lanczos',
        'AW_PROBE_CSCALE': 'lanczos',
        'AW_PROBE_CORRECT_DOWN': 'yes',
        'AW_PROBE_LINEAR_UP': 'no',
        'AW_PROBE_LINEAR_DOWN': 'no',
        'AW_PROBE_SIGMOID': 'no',
        'AW_PROBE_RING': '0.7',
        'AW_PROBE_RADIUS': '3',
        'AW_PROBE_DOWN_RING': '0',
        'AW_PROBE_ALL_PASSES': '1',
        'AW_PROBE_SHORT_CAPTURE': '1',
        'AW_LAB_CAPTURE_FRAMES': '13',
    }
    # Do not activate patches from an earlier iOS chroma lab.
    static.pop('AW_TEST_IOS_LA', None)
    reference = np.asarray(
        Image.open(a.reference).convert('RGB').resize((w, h), Image.Resampling.LANCZOS)
    )
    shader_paths = [a.shaders.resolve() / f'Anime4K_{s}.glsl'
                    for s in ('Clamp_Highlights', 'Restore_CNN_S')]
    shaders = ':'.join(map(str, shader_paths))
    plans = [(name, ld, renderer, mode) for name, ld, renderer in a.arm
             for mode in ('off', 'restore')]
    results = {'input_sha256': sha256(a.input.read_bytes()).hexdigest(),
               'reference_sha256': sha256(a.reference.read_bytes()).hexdigest(),
               'shader_sha256': {s.name: sha256(s.read_bytes()).hexdigest() for s in shader_paths},
               'render_target': [w, h], 'captures': {}, 'timings': {}, 'pairwise_rgb': []}
    images = {}

    def execute(plan, operation, label):
        name, ld, renderer, mode = plan
        base = a.out / f'{name}-{mode}-{label}'
        ppm = Path(f'{base}.ppm')
        try:
            run = subprocess.run(
                [str(a.probe.resolve()), str(a.input.resolve()), shaders if mode == 'restore' else '',
                 str(w), str(h), operation, str(ppm) if operation == 'capture' else '-'],
                capture_output=True, timeout=45, text=True,
                env={**static, 'LD_LIBRARY_PATH': ld, 'AW_LAB_RENDERER': renderer,
                     'AW_PROBE_TIME_WITNESS': str(ppm)},
            )
        except subprocess.TimeoutExpired as e:
            Path(f'{base}.out').write_bytes(e.stdout or b'')
            Path(f'{base}.err').write_bytes(e.stderr or b'')
            return {'timeout': 45}, None, ''
        Path(f'{base}.out').write_text(run.stdout)
        Path(f'{base}.err').write_text(run.stderr)
        prop = details(run.stdout, 'property')
        opts = details(run.stdout, 'option')
        loaded = next((x.split(',', 1)[1] for x in run.stdout.splitlines()
                       if x.startswith('library,')), None)
        requested_library = next((Path(p) / 'libmpv.so.2' for p in ld.split(':')
                                  if (Path(p) / 'libmpv.so.2').is_file()), None)
        matches_library = (loaded is not None and requested_library is not None
                           and Path(loaded).resolve() == requested_library.resolve())
        numeric = {'scale-radius': 3., 'dscale-radius': 3., 'cscale-radius': 3.,
                   'scale-antiring': .7, 'dscale-antiring': 0., 'cscale-antiring': .7}
        try:
            matches_scaler = all(float(opts.get(k, 'nan')) == v for k, v in numeric.items())
        except ValueError:
            matches_scaler = False
        # 0.36 returns an exact comma-joined list after a colon-separated
        # write. Check these complete known strings, never split a path echo.
        expected_echo = {shaders, ','.join(map(str, shader_paths))} if mode == 'restore' else {''}
        configured = (matches_library and matches_scaler and prop.get('current-vo') == 'libmpv'
                      and all(opts.get(key) == 'lanczos' for key in ('scale', 'dscale', 'cscale'))
                      and all(opts.get(key) == 'no' for key in ('linear-upscaling', 'linear-downscaling', 'sigmoid-upscaling'))
                      and opts.get('correct-downscaling') == 'yes'
                      and prop.get('hwdec-current') == 'no'
                      and prop.get('video-params/pixelformat') == 'yuv420p'
                      and prop.get('glsl-shaders') in expected_echo
                      and (not renderer or f'Using the {renderer} renderer.' in run.stdout))
        info = {'exit': run.returncode, 'configured': configured, 'property': prop, 'options': opts,
                'driver': run.stderr.splitlines()[0] if run.stderr else '',
                'client_api': next((x.split(',', 1)[1] for x in run.stdout.splitlines()
                                    if x.startswith('client-api,')), None),
                'library': loaded,
                'matches_requested_library': matches_library,
                'matches_scaler_controls': matches_scaler}
        if not (configured and run.returncode == 0 and ppm.is_file()):
            return info, None, run.stdout
        rgb = image(ppm)
        if rgb.shape != (h, w, 3):
            return info, None, run.stdout
        info['spatial'] = spatial(rgb, reference)
        if not info['spatial']['passed']:
            return info, None, run.stdout
        return info, rgb, run.stdout

    for plan in plans:
        name, _, _, mode = plan
        key = f'{name}/{mode}'
        attempts = []
        for n in range(a.capture_attempts):
            info, rgb, stdout = execute(plan, 'capture', f'capture-{n}')
            attempts.append(info)
            if rgb is None:
                continue
            measured = evidence(stdout)
            labels = {n for n, _ in measured if 'Restore-CNN' in n or 'De-Ring' in n}
            info |= {'sha256_rgb': digest(rgb), 'luma_psnr': luma_psnr(rgb, reference),
                     'measured_anime4k_pass_names': sorted(labels)}
            images[key] = rgb
            Image.fromarray(rgb).save(a.out / f'{name}-{mode}.png')
            break
        results['captures'][key] = attempts

    for first, second in itertools.combinations(images, 2):
        delta = np.abs(images[first].astype(np.int16) - images[second])
        results['pairwise_rgb'].append({
            'first': first, 'second': second,
            'mean': float(delta.mean()), 'max': int(delta.max()),
            'different_pixel_fraction': float(np.any(delta != 0, axis=2).mean()),
        })

    rng = random.Random(20261207)
    for n in range(a.rounds):
        order = plans[:]
        rng.shuffle(order)
        for plan in order:
            key = f'{plan[0]}/{plan[3]}'
            if key not in images:
                continue
            info, rgb, stdout = execute(plan, 'timing', f'timing-{n}')
            if rgb is not None:
                delta = np.abs(rgb.astype(np.int16) - images[key])
                info['timing_capture_rgb_max'] = int(delta.max())
                info['timing_capture_rgb_mae'] = float(delta.mean())
                if delta.max() <= 2 and delta.mean() <= .1:
                    info['frame_ms'] = [float(ms) for ms in re.findall(
                        r'^frame,\d+,([0-9.]+),', stdout, re.M)]
                    info['process_summary'] = next((x for x in stdout.splitlines()
                                                    if x.startswith('summary,')), None)
            results['timings'].setdefault(key, []).append(info)

    (a.out / 'report.json').write_text(json.dumps(results, indent=2) + '\n')
    print(f'{len(images)}/{len(plans)} spatially verified captures; {a.out / "report.json"}')


if __name__ == '__main__':
    main()
