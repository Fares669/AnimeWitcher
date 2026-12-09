import unittest
from pathlib import Path
import numpy as np
from PIL import Image, ImageFilter
from fixtures import chart
from study import chain, geometry_chart, metrics
class QA(unittest.TestCase):
    def test_identity_negative_controls(self):
        target=chart(320,180);s=metrics(target,target)
        self.assertIsNone(s['y_psnr_db'])
        self.assertAlmostEqual(s['y_ssim'],1,places=5)
        for k in ('edge_mae','gradient_mae','overshoot_8bit','abs_rgb_8bit','luma_bias_8bit'):
            self.assertEqual(s[k],0)
        self.assertEqual(geometry_chart(target,target),0)
        blurred=Image.fromarray(target).filter(ImageFilter.GaussianBlur(1))
        self.assertGreater(metrics(blurred,target)['edge_mae'],0)
    def test_darkening_is_source_stage_not_pre_clamp(self):
        p=[Path(f).name for f in chain('A-S',Path('/shaders'),Path('/candidate'),Path('/dark2')).split(':')]
        self.assertEqual(p,['Anime4K_Clamp_Highlights.glsl','dark2','Anime4K_Restore_CNN_S.glsl','Anime4K_Upscale_CNN_x2_S.glsl','AutoPre-x2.glsl','AutoPre-x4.glsl'])
        self.assertEqual(chain('off',Path('/img')),'')
        self.assertNotIn('Upscale',chain('V-VL',Path('/img')))
if __name__=='__main__':unittest.main()
