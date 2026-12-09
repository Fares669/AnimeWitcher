"""Cache exact evidence, not names. Never assume a renderer is unchanged."""
import hashlib
import json
import os
import secrets
import shutil
from functools import lru_cache
from pathlib import Path

# Driver and device can change without altering the probe binary. Cross-process
# reuse must be explicit, with a renderer identity supplied by the operator.
RUN_SCOPE = secrets.token_hex(16)
DRIVER_PREFIXES = ('EGL_', 'LIBGL_', 'MESA_', 'GALLIUM_', 'LP_', 'GFX_', 'VK_')
DRIVER_NAMES = ('DISPLAY', 'WAYLAND_DISPLAY', 'DRI_PRIME', 'LD_LIBRARY_PATH',
                'LD_PRELOAD', 'OPENBLAS_NUM_THREADS', 'OMP_NUM_THREADS')


@lru_cache(maxsize=256)
def _sha256(path, stat_key):
    value=hashlib.sha256()
    with open(path, 'rb') as binary:
        for block in iter(lambda: binary.read(1 << 20), b''):
            value.update(block)
    return value.hexdigest()


def digest(path):
    path = Path(path).resolve(strict=True)
    s = path.stat()
    return _sha256(path, (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns))


def file_key(path):
    p = Path(path).resolve(strict=True)
    return {'path': str(p), 'sha256': digest(p)}


def ffmpeg_key():
    return file_key(shutil.which('ffmpeg'))


def capture_key(source, probe, width, height, shader_paths, mode, kind, env, *, arm):
    relevant = {name: value for name, value in env.items()
                if (name.startswith(DRIVER_PREFIXES + ('AW_PROBE_',)) or name in DRIVER_NAMES)
                and name != 'AW_PROBE_TIME_WITNESS'}
    return {'source': file_key(source), 'probe': file_key(probe), 'ffmpeg': ffmpeg_key(),
            'size': [width, height], 'mode': mode, 'kind': kind, 'arm': arm,
            'shaders': [file_key(p) for p in shader_paths], 'render_env': relevant,
            'renderer_scope': env.get('AW_BENCH_RENDERER_KEY') or RUN_SCOPE,
            'harness': {name: digest(Path(__file__).with_name(name)) for name in
                        ('provenance.py', 'witness.py', 'study.py', 'timing.py')}}


def key_id(key):
    return hashlib.sha256(json.dumps(key, sort_keys=True).encode()).hexdigest()


def read_json(path):
    try:
        value = json.loads(path.read_text())
        return value if isinstance(value, dict) else {}
    except (ValueError, OSError):
        return {}


def cached(path, key, artifact=None):
    old = read_json(path)
    if old.get('provenance') != key or old.get('invalid'):
        return None
    if artifact is not None and (not artifact.is_file() or old.get('capture_sha256') != digest(artifact)):
        return None
    return old


def write_json(path, value):
    # Persist only a complete result, never half a validated result on interruption.
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_text(json.dumps(value, allow_nan=False))
    temporary.replace(path)
