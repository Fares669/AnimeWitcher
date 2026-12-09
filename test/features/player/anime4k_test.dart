import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every file the Anime4K repository ships that this app can use.
const _fullFolder = <String>[
  'Anime4K_Clamp_Highlights.glsl',
  'Anime4K_Restore_CNN_S.glsl',
  'Anime4K_Restore_CNN_M.glsl',
  'Anime4K_Restore_CNN_L.glsl',
  'Anime4K_Restore_CNN_VL.glsl',
  'Anime4K_Restore_CNN_UL.glsl',
  'Anime4K_Restore_CNN_Soft_S.glsl',
  'Anime4K_Restore_CNN_Soft_M.glsl',
  'Anime4K_Restore_CNN_Soft_L.glsl',
  'Anime4K_Restore_CNN_Soft_VL.glsl',
  'Anime4K_Restore_CNN_Soft_UL.glsl',
  'Anime4K_Upscale_CNN_x2_S.glsl',
  'Anime4K_Upscale_CNN_x2_M.glsl',
  'Anime4K_Upscale_CNN_x2_L.glsl',
  'Anime4K_Upscale_CNN_x2_VL.glsl',
  'Anime4K_Upscale_CNN_x2_UL.glsl',
  'Anime4K_Upscale_Denoise_CNN_x2_S.glsl',
  'Anime4K_Upscale_Denoise_CNN_x2_M.glsl',
  'Anime4K_Upscale_Denoise_CNN_x2_L.glsl',
  'Anime4K_Upscale_Denoise_CNN_x2_VL.glsl',
  'Anime4K_Upscale_Denoise_CNN_x2_UL.glsl',
];

Anime4kChain _chain(
  Anime4kMode mode, {
  Anime4kQuality quality = Anime4kQuality.m,
  List<String> folder = _fullFolder,
}) {
  return resolveAnime4kChain(mode: mode, quality: quality, available: folder);
}

void main() {
  test('stored shader names keep case/whitespace and fallback compatibility', () {
    for (final mode in Anime4kMode.values) {
      expect(Anime4kModeName.fromName(' ${mode.name.toUpperCase()} '), mode);
    }
    for (final quality in Anime4kQuality.values) {
      expect(Anime4kQualitySuffix.fromName(' ${quality.name.toUpperCase()} '), quality);
    }
    expect(Anime4kModeName.fromName(null), Anime4kMode.off);
    expect(Anime4kModeName.fromName('unsupported'), Anime4kMode.off);
    expect(Anime4kQualitySuffix.fromName(null), Anime4kQuality.m);
    expect(Anime4kQualitySuffix.fromName('unsupported'), Anime4kQuality.m);
  });

  group('mode off', () {
    test('resolves to nothing at all', () {
      final chain = _chain(Anime4kMode.off);
      expect(chain.files, isEmpty);
      expect(chain.missing, isEmpty);
      expect(chain.isEmpty, isTrue);
    });
  });

  group('the documented pipelines', () {
    test('A restores, then upscales twice', () {
      expect(_chain(Anime4kMode.a).files, <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_M.glsl',
        'Anime4K_Upscale_CNN_x2_M.glsl',
        'Anime4K_Upscale_CNN_x2_S.glsl',
      ]);
    });

    test('B is A with the soft restore', () {
      expect(
        _chain(Anime4kMode.b).files,
        contains('Anime4K_Restore_CNN_Soft_M.glsl'),
      );
      expect(
        _chain(Anime4kMode.b).files,
        isNot(contains('Anime4K_Restore_CNN_M.glsl')),
      );
    });

    test('C denoises while upscaling and does not restore', () {
      final files = _chain(Anime4kMode.c).files;
      expect(files, <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Upscale_Denoise_CNN_x2_M.glsl',
        // The first x2 stage expands the pixel workload. Later CNN work uses
        // the stage-aware S ceiling rather than paying M cost again.
        'Anime4K_Upscale_CNN_x2_S.glsl',
      ]);
    });

    test('the doubled modes run their restore twice, at two sizes', () {
      final files = _chain(Anime4kMode.aa).files;
      expect(files, <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_M.glsl',
        'Anime4K_Upscale_CNN_x2_M.glsl',
        'Anime4K_Restore_CNN_S.glsl',
        'Anime4K_Upscale_CNN_x2_S.glsl',
      ]);
    });

    test('C+A adds a cheaper restore after the denoising upscale', () {
      expect(_chain(Anime4kMode.ca).files, <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Upscale_Denoise_CNN_x2_M.glsl',
        'Anime4K_Restore_CNN_S.glsl',
        'Anime4K_Upscale_CNN_x2_S.glsl',
      ]);
    });
  });

  group('no shader is used twice', () {
    test('across every mode and quality', () {
      // Anime4K states a shader file may appear only once in a pipeline;
      // repeating one makes mpv reject the chain.
      for (final mode in Anime4kMode.values) {
        for (final quality in Anime4kQuality.values) {
          final files = _chain(mode, quality: quality).files;
          expect(
            files.toSet(),
            hasLength(files.length),
            reason: 'mode ${mode.label} at ${quality.suffix} repeats a file',
          );
        }
      }
    });

    test('at S the repeated pass is skipped rather than upgraded', () {
      final files = _chain(Anime4kMode.a, quality: Anime4kQuality.s).files;
      expect(files.toSet(), hasLength(files.length));
      expect(files, contains('Anime4K_Upscale_CNN_x2_S.glsl'));
      expect(files, isNot(contains('Anime4K_Upscale_CNN_x2_M.glsl')));
    });
  });

  group('a folder that is missing files', () {
    test('falls back to a smaller network rather than giving up', () {
      final onlySmall = <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_S.glsl',
        'Anime4K_Upscale_CNN_x2_S.glsl',
        'Anime4K_Upscale_CNN_x2_M.glsl',
      ];
      final chain = _chain(
        Anime4kMode.a,
        quality: Anime4kQuality.ul,
        folder: onlySmall,
      );
      // UL was asked for and none exists, so each step takes the largest
      // downward-only candidate that does: M first, S after the x2 stage.
      expect(chain.files, <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_S.glsl',
        'Anime4K_Upscale_CNN_x2_M.glsl',
        'Anime4K_Upscale_CNN_x2_S.glsl',
      ]);
      expect(chain.missing, isEmpty);
      expect(chain.isComplete, isTrue);
    });

    test('reports a family it has nothing for', () {
      final noRestore = _fullFolder
          .where((name) => !name.contains('Restore'))
          .toList();
      final chain = _chain(Anime4kMode.a, folder: noRestore);

      expect(chain.missing, <String>['Anime4K_Restore_CNN_M.glsl']);
      expect(chain.files, isNot(contains('Anime4K_Restore_CNN_M.glsl')));
      expect(chain.isComplete, isFalse);
      // What is left still upscales, so the viewer gets something.
      expect(chain.files, contains('Anime4K_Upscale_CNN_x2_M.glsl'));
    });

    test('an empty folder resolves to nothing rather than a broken chain', () {
      final chain = _chain(Anime4kMode.a, folder: const <String>[]);
      expect(chain.files, isEmpty);
      expect(chain.isEmpty, isTrue);
      expect(chain.missing, isNotEmpty);
    });

    test('a step skipped for the one-use rule is not called missing', () {
      // At S the late stage cannot legally upgrade, and the only S upscale is
      // already in the chain. The pass is skipped by the one-use rule, not
      // reported as a missing download.
      final chain = _chain(
        Anime4kMode.a,
        quality: Anime4kQuality.s,
        folder: const <String>[
          'Anime4K_Clamp_Highlights.glsl',
          'Anime4K_Restore_CNN_S.glsl',
          'Anime4K_Upscale_CNN_x2_S.glsl',
        ],
      );
      expect(chain.files, <String>[
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_S.glsl',
        'Anime4K_Upscale_CNN_x2_S.glsl',
      ]);
      expect(chain.missing, isEmpty);
    });

    test('the clamp shader alone is not a pipeline', () {
      // It only guards the passes around it. On its own it would cost a
      // render pass to change nothing.
      final chain = _chain(
        Anime4kMode.a,
        folder: const <String>['Anime4K_Clamp_Highlights.glsl'],
      );
      expect(chain.files, isEmpty);
    });

    test('surrounding whitespace in a listing is ignored', () {
      final chain = _chain(
        Anime4kMode.c,
        folder: const <String>[
          '  Anime4K_Clamp_Highlights.glsl ',
          'Anime4K_Upscale_Denoise_CNN_x2_M.glsl',
          '',
          '   ',
          'Anime4K_Upscale_CNN_x2_S.glsl',
        ],
      );
      expect(chain.files, hasLength(3));
    });
  });

  group('the value handed to mpv', () {
    test('joins with a colon on Unix', () {
      expect(
        anime4kGlslShadersValue(<String>[
          '/home/me/shaders/one.glsl',
          '/home/me/shaders/two.glsl',
        ], onWindows: false),
        '/home/me/shaders/one.glsl:/home/me/shaders/two.glsl',
      );
    });

    test('joins with a semicolon on Windows, leaving the drive alone', () {
      // mpv's manual: file list options use ':' on Unix and ';' on Windows.
      // Joining with a colon there hands mpv one unparseable path, and
      // escaping the drive colon makes it worse — C\:\shaders is not a path
      // anything can open. Neither failure says a word: the picture simply
      // comes out untouched, which reads as "Anime4K does not do much".
      expect(
        anime4kGlslShadersValue(<String>[
          r'C:\shaders\Anime4K_Clamp_Highlights.glsl',
          r'C:\shaders\Anime4K_Upscale_CNN_x2_M.glsl',
        ], onWindows: true),
        r'C:\shaders\Anime4K_Clamp_Highlights.glsl;'
        r'C:\shaders\Anime4K_Upscale_CNN_x2_M.glsl',
      );
    });

    test('the separator is what gets escaped, and only it', () {
      // A colon is legal inside a Unix filename and a semicolon inside a
      // Windows one, so each platform escapes its own separator and nothing
      // else.
      expect(
        anime4kGlslShadersValue(<String>['/od/d:d/one.glsl'], onWindows: false),
        r'/od/d\:d/one.glsl',
      );
      expect(
        anime4kGlslShadersValue(<String>[r'C:\od;d\one.glsl'], onWindows: true),
        r'C:\od\;d\one.glsl',
      );
    });

    test('a single path needs no separator at all', () {
      expect(
        anime4kGlslShadersValue(<String>[
          r'C:\shaders\one.glsl',
        ], onWindows: true),
        r'C:\shaders\one.glsl',
      );
    });

    test('nothing in, nothing out', () {
      expect(anime4kGlslShadersValue(const <String>[], onWindows: true), '');
      expect(anime4kGlslShadersValue(const <String>[], onWindows: false), '');
    });

    test('the separator itself is named per platform', () {
      expect(anime4kListSeparator(onWindows: true), ';');
      expect(anime4kListSeparator(onWindows: false), ':');
    });
  });

  group('names round-trip through storage', () {
    test('modes', () {
      for (final mode in Anime4kMode.values) {
        expect(Anime4kModeName.fromName(mode.name), mode);
      }
      expect(Anime4kModeName.fromName(null), Anime4kMode.off);
      expect(Anime4kModeName.fromName('nonsense'), Anime4kMode.off);
    });

    test('qualities', () {
      for (final quality in Anime4kQuality.values) {
        expect(Anime4kQualitySuffix.fromName(quality.name), quality);
      }
      expect(Anime4kQualitySuffix.fromName(null), Anime4kQuality.m);
      expect(Anime4kQualitySuffix.fromName('XXL'), Anime4kQuality.m);
    });
  });

  group('is the feature on', () {
    test('a stored flag decides it', () {
      expect(
        anime4kEnabledFrom(stored: true, mode: Anime4kMode.off),
        isTrue,
        reason: 'enabled with no pipeline running is a real state now',
      );
      expect(anime4kEnabledFrom(stored: false, mode: Anime4kMode.a), isFalse);
    });

    test('an install from before the flag keeps what it had', () {
      // Mode and feature used to be one value, so "not off" was how being on
      // was recorded. Reading a missing flag as false would switch Anime4K
      // off for everyone already using it.
      expect(anime4kEnabledFrom(stored: null, mode: Anime4kMode.a), isTrue);
      expect(anime4kEnabledFrom(stored: null, mode: Anime4kMode.ca), isTrue);
      expect(anime4kEnabledFrom(stored: null, mode: Anime4kMode.off), isFalse);
    });

    test('stopping the pipeline from the player is not switching off', () {
      // Choosing "off" in the player sets the mode and leaves the flag, so
      // the button that chose it stays on screen to choose again.
      expect(anime4kEnabledFrom(stored: true, mode: Anime4kMode.off), isTrue);
    });
  });

  group('GPU video-output validation', () {
    test('accepts mpv outputs that implement custom shaders', () {
      for (final vo in <String>['gpu', 'gpu-next', 'libmpv', '  GPU  ']) {
        expect(anime4kGpuRendererSupportsShaders(vo), isTrue, reason: vo);
      }
    });

    test('rejects outputs without the mpv GLSL render stage', () {
      for (final vo in <String>['', 'null', 'xv', 'mediacodec_embed']) {
        expect(anime4kGpuRendererSupportsShaders(vo), isFalse, reason: vo);
      }
    });
  });

  group('where it is offered at all', () {
    test('desktop on the mpv backend, and nowhere else', () {
      expect(
        anime4kAvailableOn(isNativePlatform: true, usingAdaptiveBackend: false),
        isTrue,
      );
    });

    test('native mobile playback is supported', () {
      expect(
        anime4kAvailableOn(isNativePlatform: true, usingAdaptiveBackend: false),
        isTrue,
      );
    });

    test('not on the backend that has no shader stage', () {
      expect(
        anime4kAvailableOn(isNativePlatform: true, usingAdaptiveBackend: true),
        isFalse,
      );
    });
  });
}
