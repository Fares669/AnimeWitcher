import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
from PIL import Image

from fixtures import chart, chroma_framefile, chroma_planes
from provenance import cached, capture_key, digest, key_id, write_json
from timing import timing_match
from witness import (CHROMA_CB_CR, chroma_rgb8, fixture_kind, fixture_witness,
                     rgb_thumb, thumbnail_witness, valid_thumbnail)


class WitnessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.chart = chart(640, 360)

    def test_correct_geometry_and_swatch_witness(self):
        stat, rejected = fixture_witness(self.chart, 'chart')
        self.assertEqual(rejected, [])
        self.assertEqual(stat['chart_swatches']['max_abs_rgb_error_8bit'], 0)
        self.assertLess(max(stat['row_repeat_fraction'], stat['column_repeat_fraction']), .4)

    def test_full_size_detects_repeats_hidden_from_thumbnails(self):
        ref = rgb_thumb(Image.fromarray(self.chart))
        for axis in (0, 1):
            damaged = self.chart.copy()
            if axis == 0:
                damaged[1::2] = damaged[::2]
            else:
                damaged[:, 1::2] = damaged[:, ::2]
            self.assertTrue(valid_thumbnail(thumbnail_witness(rgb_thumb(Image.fromarray(damaged)), ref)))
            stats, rejected = fixture_witness(damaged, 'chart')
            self.assertIn('full-resolution repeated row/column pattern', rejected)
            self.assertGreater(max(stats['row_repeat_fraction'], stats['column_repeat_fraction']), .99)
        self.assertEqual(fixture_witness(damaged, None), ({}, []))

    def test_rgb_swap_hidden_by_mean_fails_color_witness(self):
        damaged = self.chart[..., [0, 2, 1]]
        ref = rgb_thumb(Image.fromarray(self.chart))
        self.assertTrue(valid_thumbnail(thumbnail_witness(rgb_thumb(Image.fromarray(damaged)), ref)))
        self.assertIn('geometry chart RGB swatches mismatch', fixture_witness(damaged, 'chart')[1])

    def test_independent_lanes_catch_cr_replaced_by_cb(self):
        _, cb, cr = chroma_planes(216, 144)
        for k, (u, v) in enumerate(CHROMA_CB_CR):
            y, x = (k // 3) * 36 + 18, (k % 3) * 36 + 18
            self.assertEqual((cb[y,x], cr[y,x]), (u,v))
        self.assertFalse(np.array_equal(cb, cr))
        expected = chroma_rgb8().reshape((2, 3, 3)).astype(np.uint8)
        reference = expected.repeat(72, 0).repeat(72, 1)
        self.assertEqual(fixture_witness(reference, 'chroma')[1], [])
        # If Cr tracks Cb, distinct Cr-only swatches become neutral.
        damaged = reference.copy();damaged[72:144, :144] = reference[0,0]
        self.assertIn('independent Cb/Cr swatches mismatch', fixture_witness(damaged, 'chroma')[1])
        self.assertEqual(fixture_kind('chroma-720.mkv'), 'chroma')
        self.assertIsNone(fixture_kind('some-chroma-720.mkv'))


    @unittest.skipUnless(shutil.which('ffmpeg'), 'FFmpeg is needed for fixture round trip')
    def test_ffmpeg_does_not_convert_the_chroma_fixture_codes(self):
        # FFmpeg may silently convert an untagged raw input when output tags
        # are requested. Verify all three planes, including the constant Y.
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp) / 'chroma-144.mkv'
            chroma_framefile(216, 144, out)
            decoded = subprocess.check_output(['ffmpeg','-nostdin','-v','error','-i',str(out),
                                               '-frames:v','1','-pix_fmt','yuv420p','-f','rawvideo','-'])
        self.assertEqual(decoded, b''.join(plane.tobytes() for plane in chroma_planes(216,144)))


    def test_timing_needs_one_reference_passing_both_gates(self):
        low_error = {'correlation': .5, 'thumbnail_mae_8bit': 5,
                     'thumbnail_rgb_mae_8bit': [5] * 3}
        correlated = {'correlation': .95, 'thumbnail_mae_8bit': 24,
                      'thumbnail_rgb_mae_8bit': [24] * 3}
        with patch('timing.thumbnail_witness', side_effect=[low_error, correlated]):
            self.assertIsNone(timing_match(None, [None, None]))


class CacheTests(unittest.TestCase):
    def test_changes_invalidate_even_with_same_paths_and_names(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            source, probe, sh, artifact, record = [directory / n for n in ('clip.mkv','probe','mode.glsl','x.png','x.json')]
            for path in (source, probe, sh, artifact):path.write_bytes(b'old')
            first_env = {'AW_BENCH_RENDERER_KEY':'Renderer A','AW_PROBE_SCALE':'bilinear',
                         'AW_PROBE_TIME_WITNESS':'/tmp/a','UNRELATED_TOKEN':'secret'}

            def key(env=None, size=(320,180), arm=None, shaders=(sh,)):
                return capture_key(source,probe,*size,shaders,'A-S','bilinear',env or first_env,
                                   arm=arm or {'entry':'capture','source_frame':0})
            ref = key()
            write_json(record, {'provenance': ref,'capture_sha256': digest(artifact)})
            self.assertEqual(key_id(key()), key_id(ref))
            self.assertIsNotNone(cached(record, key(), artifact))
            self.assertEqual(key(dict(first_env, AW_PROBE_TIME_WITNESS='/tmp/b')), ref)
            self.assertNotIn('secret', str(ref))
            for changed in (key(size=(640,360)), key(arm={'entry':'capture','source_frame':1}),
                            key(shaders=()), key(dict(first_env, AW_PROBE_SCALE='lanczos')),
                            key(dict(first_env, AW_BENCH_RENDERER_KEY='Renderer B'))):
                self.assertIsNone(cached(record, changed, artifact))
            for path in (source,probe,sh):
                stamp=path.stat().st_mtime_ns
                path.write_bytes(b'new');os.utime(path,ns=(stamp,stamp))
                self.assertIsNone(cached(record, key(), artifact))
                path.write_bytes(b'old')
            artifact.write_bytes(b'new')
            self.assertIsNone(cached(record,key(),artifact))
            record.write_text('{partial')
            self.assertIsNone(cached(record,key()))


if __name__ == '__main__':
    unittest.main()
