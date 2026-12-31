#!/usr/bin/env python3
"""Observe actual RGB output-raster identity, including real isolate preparation."""
from pathlib import Path
import argparse, subprocess
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/features/player/data/preview_lanczos.dart'
RENDER=ROOT/'lib/features/player/data/upscaling_preview_renderer.dart'
TEST=ROOT/'test/features/player/preview_lanczos_output_work_test.dart'
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s,stock):
    a='/// SDR RGB sample resampling, used only inside the one-shot preview isolate.'
    s=exact(s,a,'int debugPreviewLanczosCopyCount = 0;\nint debugPreviewLanczosCopyBytes = 0;\n\n'+a)
    if stock:
        a='  return img.Image.fromBytes(\n    width: width,\n    height: height,\n    bytes: out.buffer,\n    numChannels: 3,\n    order: img.ChannelOrder.rgb,\n  );'
        s=exact(s,a,a.replace('return img.Image','final result = img.Image')+'\n  return result;')
    return exact(s,'  return result;',"""  if (!identical(out, (result.data! as img.ImageDataUint8).data)) {
    debugPreviewLanczosCopyCount++;
    debugPreviewLanczosCopyBytes += out.lengthInBytes;
  }
  return result;""")
def instrument_renderer(s):
    pairs=[
        ("    void Function(int bytes)? debugOnPreparedInputBytes,\n  }) : _debugOnPreparedInputBytes = debugOnPreparedInputBytes,",
         "    void Function(int bytes)? debugOnPreparedInputBytes,\n    void Function(int copies, int bytes)? debugOnLanczosOutputCopies,\n  }) : _debugOnLanczosOutputCopies = debugOnLanczosOutputCopies,\n       _debugOnPreparedInputBytes = debugOnPreparedInputBytes,"),
        ("  final void Function(int bytes)? _debugOnPreparedInputBytes;",
         "  final void Function(int bytes)? _debugOnPreparedInputBytes;\n  final void Function(int copies, int bytes)? _debugOnLanczosOutputCopies;"),
        ("      _debugOnPreparedInputBytes?.call(prepared.input.lengthInBytes);",
         "      _debugOnPreparedInputBytes?.call(prepared.input.lengthInBytes);\n      _debugOnLanczosOutputCopies?.call(prepared.lanczosCopyCalls, prepared.lanczosCopyBytes);"),
        ("  int height,\n});\n\nFuture<bool> _renderAppleAnime4k(",
         "  int height,\n  int lanczosCopyCalls,\n  int lanczosCopyBytes,\n});\n\nFuture<bool> _renderAppleAnime4k("),
        ("  if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) return null;",
         "  debugPreviewLanczosCopyCount = 0;\n  debugPreviewLanczosCopyBytes = 0;\n  if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) return null;"),
        ("  return (\n    input: apple ? png! : yuv!.bytes,\n    yuvFrameOffset: yuv?.frameOffset ?? 0,\n    // Both halves start from the same source. Off has only presentation\n    // Lanczos; it is not JPEG/bilinear on one side and RGB on the other.\n    original: scale == 1\n        ? png!\n        : img.encodePng(previewLanczos3(rgb, width, height), level: 2),\n    width: width,\n    height: height,\n  );","  // Complete the second resize before sampling the worker's actual counters.\n  final original = scale == 1\n      ? png!\n      : img.encodePng(previewLanczos3(rgb, width, height), level: 2);\n  return (\n    input: apple ? png! : yuv!.bytes,\n    yuvFrameOffset: yuv?.frameOffset ?? 0,\n    original: original,\n    width: width,\n    height: height,\n    lanczosCopyCalls: debugPreviewLanczosCopyCount,\n    lanczosCopyBytes: debugPreviewLanczosCopyBytes,\n  );")
    ]
    for a,b in pairs:s=exact(s,a,b)
    return s
def instrument_test(s):
    s=exact(s,'List<int>? _work() => null;','List<int>? _work() => [debugPreviewLanczosCopyCount, debugPreviewLanczosCopyBytes];')
    return exact(s,'          // C60_PREPARED_COPY_OBSERVER','          debugOnLanczosOutputCopies: (copies, bytes) => work.add([copies, bytes]),')
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    originals={path:path.read_text() for path in [SOURCE,RENDER,TEST]}
    try:
        SOURCE.write_text(instrument(originals[SOURCE],a.stock));RENDER.write_text(instrument_renderer(originals[RENDER]));TEST.write_text(instrument_test(originals[TEST]))
        flags=['--dart-define=CYCLE60_LANCZOS_OUTPUT_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),'test/features/player/lanczos_scaling_test.dart','test/features/player/upscaling_preview_renderer_test.dart','test/features/player/lanczos_preview_image_test.dart','--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=420)
    finally:
        for path,orig in originals.items():path.write_text(orig)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    assert result.stdout.count('C60_LANCZOS_PIXELS phase=')==16
    assert result.stdout.count('C60_PREVIEW_PIXELS phase=')==4
if __name__=='__main__':main()
