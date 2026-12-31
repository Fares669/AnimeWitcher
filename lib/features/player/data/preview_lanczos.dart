import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// SDR RGB sample resampling, used only inside the one-shot preview isolate.
/// The anti-aliasing support widens when reducing a dimension; the learned
/// sampling lattice is never touched. Widening without renormalizing would
/// change exposure. Keep a float intermediate and quantize only the result.
img.Image previewLanczos3(img.Image rgb, int width, int height) {
  if (width == rgb.width && height == rgb.height) return rgb;
  final iw = rgb.width, ih = rgb.height;
  final input = rgb.getBytes(order: img.ChannelOrder.rgb);
  final x = _taps(iw, width);
  final y = _taps(ih, height);
  // The RGB raster is freshly owned. Fill its storage directly rather than
  // allocating a second raster and copying every row into Image.fromBytes.
  final result = img.Image(width: width, height: height, numChannels: 3);
  final out = (result.data! as img.ImageDataUint8).data;
  // Pick the smaller intermediate; bound the decoded input before calling.
  final verticalFirst = iw * height <= width * ih;
  final temp = Float32List(3 * (verticalFirst ? iw * height : width * ih));
  if (verticalFirst) {
    for (var j = 0; j < height; j++) {
      for (var i = 0; i < iw * 3; i++) {
        temp[j * iw * 3 + i] = y[j].read(input, i, iw * 3);
      }
    }
    for (var j = 0; j < height; j++) {
      for (var i = 0; i < width; i++) {
        for (var c = 0; c < 3; c++) {
          out[(j * width + i) * 3 + c] = x[i]
              .read(temp, j * iw * 3 + c, 3)
              .round()
              .clamp(0, 255);
        }
      }
    }
  } else {
    for (var j = 0; j < ih; j++) {
      for (var i = 0; i < width; i++) {
        for (var c = 0; c < 3; c++) {
          temp[(j * width + i) * 3 + c] = x[i].read(input, j * iw * 3 + c, 3);
        }
      }
    }
    for (var j = 0; j < height; j++) {
      for (var i = 0; i < width * 3; i++) {
        out[j * width * 3 + i] = y[j]
            .read(temp, i, width * 3)
            .round()
            .clamp(0, 255);
      }
    }
  }
  return result;
}

class _Tap {
  const _Tap(this.first, this.weights, this.center, this.next);
  final int first, center, next;
  final Float64List weights;
  double read(List<num> src, int base, int stride) {
    var sum = 0.0, idx = base + first * stride;
    for (final w in weights) {
      sum += w * src[idx];
      idx += stride;
    }
    final a = src[base + center * stride], b = src[base + next * stride];
    return sum + 0.7 * (sum.clamp(math.min(a, b), math.max(a, b)) - sum);
  }
}

List<_Tap> _taps(int n, int out) {
  final ratio = n / out, spread = math.max(1.0, n / out);
  return List.generate(out, (i) {
    if (out == n) return _Tap(i, Float64List.fromList([1]), i, i);
    final u = (i + 0.5) * ratio - 0.5, base = u.floor();
    final a = (u - 3 * spread).ceil(), b = (u + 3 * spread).floor();
    final lo = a.clamp(0, n - 1), hi = b.clamp(0, n - 1);
    final weights = Float64List(hi - lo + 1);
    var total = 0.0;
    for (var k = a; k <= b; k++) {
      final angle = math.pi * (k - u) / spread;
      final w = angle.abs() < .000001
          ? 1.0
          : 3 * math.sin(angle) * math.sin(angle / 3) / (angle * angle);
      weights[k.clamp(lo, hi) - lo] += w;
      total += w;
    }
    for (var j = 0; j < weights.length; j++) {
      weights[j] /= total;
    }
    return _Tap(lo, weights, base.clamp(0, n - 1), (base + 1).clamp(0, n - 1));
  }, growable: false);
}
