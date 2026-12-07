import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/lanczos_scaling.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as gen;

import 'cunny_pass_evidence.dart';

/// Read the enhanced PNG from the exact-size render target. In particular,
/// it never comes from media_kit's `screenshot`/`screenshot-raw` fallback:
/// the stock embedded mpv renderer can return *decoded*, unfiltered pixels.
Future<Uint8List?> renderUpscalingMpvPreview({
  required String libraryPath,
  required String inputPath,
  required String shaderChain,
  required int width,
  required int height,
  Set<String> requiredPasses = const {},
}) => Isolate.run(() {
  if (shaderChain.isEmpty ||
      width <= 0 ||
      width > 512 ||
      height <= 0 ||
      height > 512) {
    return null;
  }
  try {
    // Everything through EGL cleanup is synchronous on this worker. Awaiting
    // inside it could let Dart resume on a different native (EGL) thread.
    return using((arena) {
      final egl = _Egl(arena);
      try {
        if (!egl.activate()) return null;
        egl.createTarget(width, height);
        final mpv = _Mpv(DynamicLibrary.open(libraryPath));
        return mpv.render(
          arena,
          egl,
          inputPath,
          shaderChain,
          width,
          height,
          requiredPasses: requiredPasses,
        );
      } finally {
        egl.close();
      }
    });
  } catch (_) {
    return null;
  }
}, debugName: 'Upscaling still preview');

// Narrow EGL/render ABI; the mpv client functions are the existing generated
// bindings. All native objects are local to the one-shot (no Flutter texture,
// widget/player handle, global settings, or rendering thread callbacks).
typedef _Handle = Pointer<Void>;
typedef _HandleOut = Pointer<_Handle>;
typedef _I32Ptr = Pointer<Int32>;

final class _RenderParam extends Struct {
  @Int32()
  external int type;
  external _Handle data;
}

typedef _GlProc = _Handle Function(_Handle, Pointer<Utf8>);

final class _GlInit extends Struct {
  external Pointer<NativeFunction<_GlProc>> getProc;
  external _Handle context;
}

final class _Fbo extends Struct {
  @Int32()
  external int id;
  @Int32()
  external int width;
  @Int32()
  external int height;
  @Int32()
  external int internalFormat;
}

const _glRgba = 0x1908;
const _glUnsignedByte = 0x1401;
const _glRgba8 = 0x8058;
const _glTexture2d = 0x0de1;
const _glFramebuffer = 0x8d40;
const _glColorAttachment0 = 0x8ce0;
typedef _GenerateGl = Void Function(Int32, Pointer<Uint32>);
typedef _BindGl = Void Function(Uint32, Uint32);
typedef _TextureImage = Void Function(
  Uint32,
  Int32,
  Int32,
  Int32,
  Int32,
  Int32,
  Uint32,
  Uint32,
  _Handle,
);
typedef _AttachTexture = Void Function(Uint32, Uint32, Uint32, Uint32, Int32);
typedef _ReadPixels = Void Function(
  Int32,
  Int32,
  Int32,
  Int32,
  Uint32,
  Uint32,
  _Handle,
);

final class _Egl {
  _Egl(this.arena)
    : library = DynamicLibrary.open(
        Platform.isWindows
            ? 'libEGL.dll'
            : Platform.isAndroid
            ? 'libEGL.so'
            : 'libEGL.so.1',
      );

  final Arena arena;
  final DynamicLibrary library;
  _Handle _display = nullptr;
  _Handle _surface = nullptr;
  _Handle _context = nullptr;
  _Handle _previousDisplay = nullptr;
  _Handle _previousDraw = nullptr;
  _Handle _previousRead = nullptr;
  _Handle _previousContext = nullptr;
  int _previousApi = 0;
  bool _madeCurrent = false;
  int target = 0;

  static const _none = 0x3038;
  static const _openGlesApi = 0x30a0;
  static const _openGlApi = 0x30a2;

  late final _initialize = library
      .lookupFunction<
        Uint32 Function(_Handle, _I32Ptr, _I32Ptr),
        int Function(_Handle, _I32Ptr, _I32Ptr)
      >('eglInitialize');
  late final _bindApi = library
      .lookupFunction<Uint32 Function(Uint32), int Function(int)>('eglBindAPI');
  late final _makeCurrent = library
      .lookupFunction<
        Uint32 Function(_Handle, _Handle, _Handle, _Handle),
        int Function(_Handle, _Handle, _Handle, _Handle)
      >('eglMakeCurrent');
  late final _destroyContext = library
      .lookupFunction<
        Uint32 Function(_Handle, _Handle),
        int Function(_Handle, _Handle)
      >('eglDestroyContext');
  late final _destroySurface = library
      .lookupFunction<
        Uint32 Function(_Handle, _Handle),
        int Function(_Handle, _Handle)
      >('eglDestroySurface');
  late final getProc = library
      .lookupFunction<
        _Handle Function(Pointer<Utf8>),
        _Handle Function(Pointer<Utf8>)
      >('eglGetProcAddress');

  _I32Ptr _attributes(List<int> values) {
    final result = arena<Int32>(values.length + 1);
    result.asTypedList(values.length + 1).setAll(0, [...values, _none]);
    return result;
  }

  bool activate() {
    // Prefer a truly offscreen display on Linux, also working without X11 and
    // Wayland. On Android/Windows use their public EGL implementation (ANGLE
    // is already shipped with the Windows video output). Never terminate a
    // default display that other contexts in the process may share.
    if (Platform.isLinux) {
      final platformDisplay = getProc(
        'eglGetPlatformDisplayEXT'.toNativeUtf8(allocator: arena),
      );
      if (platformDisplay == nullptr) return false;
      _display =
          platformDisplay
              .cast<
                NativeFunction<_Handle Function(Uint32, _Handle, _I32Ptr)>
              >()
              .asFunction<_Handle Function(int, _Handle, _I32Ptr)>()(
            0x31dd,
            nullptr,
            nullptr, // EGL_PLATFORM_SURFACELESS_MESA
          );
    } else {
      _display = library
          .lookupFunction<_Handle Function(_Handle), _Handle Function(_Handle)>(
            'eglGetDisplay',
          )(nullptr);
    }
    if (_display == nullptr || _initialize(_display, nullptr, nullptr) == 0) {
      return false;
    }
    _previousApi = library.lookupFunction<Uint32 Function(), int Function()>(
      'eglQueryAPI',
    )();
    final getCurrent = library
        .lookupFunction<_Handle Function(), _Handle Function()>(
          'eglGetCurrentContext',
        );
    _previousContext = getCurrent();
    if (_previousContext != nullptr) {
      _previousDisplay = library
          .lookupFunction<_Handle Function(), _Handle Function()>(
            'eglGetCurrentDisplay',
          )();
      final currentSurface = library
          .lookupFunction<_Handle Function(Int32), _Handle Function(int)>(
            'eglGetCurrentSurface',
          );
      _previousDraw = currentSurface(0x3059); // EGL_DRAW
      _previousRead = currentSurface(0x305a); // EGL_READ
    }
    final desktopGl = Platform.isLinux;
    if (_bindApi(desktopGl ? _openGlApi : _openGlesApi) == 0) return false;

    final attributes = _attributes([
      0x3033, 0x0001, // EGL_SURFACE_TYPE = EGL_PBUFFER_BIT
      0x3040,
      desktopGl ? 0x0008 : 0x0040, // EGL_OPENGL_BIT or EGL_OPENGL_ES3_BIT
      0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, // RGBA
    ]);
    final config = arena<_Handle>();
    final count = arena<Int32>();
    final chooseConfig = library
        .lookupFunction<
          Uint32 Function(_Handle, _I32Ptr, _HandleOut, Int32, _I32Ptr),
          int Function(_Handle, _I32Ptr, _HandleOut, int, _I32Ptr)
        >('eglChooseConfig');
    if (chooseConfig(_display, attributes, config, 1, count) == 0 ||
        count.value != 1) {
      return false;
    }
    // Resolve cleanup before allocating the associated native objects.
    if (!library.providesSymbol('eglDestroySurface') ||
        !library.providesSymbol('eglDestroyContext')) {
      return false;
    }
    final makeCurrent = _makeCurrent;
    final createSurface = library
        .lookupFunction<
          _Handle Function(_Handle, _Handle, _I32Ptr),
          _Handle Function(_Handle, _Handle, _I32Ptr)
        >('eglCreatePbufferSurface');
    final createContext = library
        .lookupFunction<
          _Handle Function(_Handle, _Handle, _Handle, _I32Ptr),
          _Handle Function(_Handle, _Handle, _Handle, _I32Ptr)
        >('eglCreateContext');
    _surface = createSurface(
      _display,
      config.value,
      _attributes([0x3057, 1, 0x3056, 1]),
    );
    if (_surface == nullptr) return false;
    _context = createContext(
      _display,
      config.value,
      nullptr,
      desktopGl ? nullptr : _attributes([0x3098, 3]),
    );
    if (_context == nullptr) return false;
    _madeCurrent = makeCurrent(_display, _surface, _surface, _context) != 0;
    return _madeCurrent;
  }

  Pointer<NativeFunction<T>> _gl<T extends Function>(String name) {
    final symbol = getProc(name.toNativeUtf8(allocator: arena));
    if (symbol == nullptr) throw UnsupportedError('EGL renderer unavailable');
    return symbol.cast();
  }

  late final _bindFramebuffer = _gl<_BindGl>('glBindFramebuffer')
      .asFunction<void Function(int, int)>();
  late final _glError = _gl<Uint32 Function()>('glGetError')
      .asFunction<int Function()>();

  void createTarget(int width, int height) {
    // Not the pbuffer's default backbuffer, which a backend may clear or
    // recycle. A private texture attachment is stable through GPU readback.
    // It is owned by our unshared GL context and released with that context.
    final id = arena<Uint32>();
    _gl<_GenerateGl>('glGenTextures')
        .asFunction<void Function(int, Pointer<Uint32>)>()(1, id);
    final texture = id.value;
    final bindTexture = _gl<_BindGl>('glBindTexture')
        .asFunction<void Function(int, int)>();
    bindTexture(_glTexture2d, texture);
    _gl<_TextureImage>('glTexImage2D')
        .asFunction<
          void Function(int, int, int, int, int, int, int, int, _Handle)
        >()(
      _glTexture2d,
      0,
      _glRgba8,
      width,
      height,
      0,
      _glRgba,
      _glUnsignedByte,
      nullptr,
    );
    _gl<_GenerateGl>('glGenFramebuffers')
        .asFunction<void Function(int, Pointer<Uint32>)>()(1, id);
    target = id.value;
    _bindFramebuffer(_glFramebuffer, target);
    _gl<_AttachTexture>('glFramebufferTexture2D')
        .asFunction<void Function(int, int, int, int, int)>()(
      _glFramebuffer,
      _glColorAttachment0,
      _glTexture2d,
      texture,
      0,
    );
    final status = _gl<Uint32 Function(Uint32)>('glCheckFramebufferStatus')
        .asFunction<int Function(int)>()(_glFramebuffer);
    _bindFramebuffer(_glFramebuffer, 0);
    bindTexture(_glTexture2d, 0);
    if (texture == 0 || target == 0 || status != 0x8cd5 || _glError() != 0) {
      throw UnsupportedError('RGBA8 preview target unavailable');
    }
  }

  Uint8List? pixels(int width, int height, Arena frame) {
    final read = _gl<_ReadPixels>('glReadPixels')
        .asFunction<void Function(int, int, int, int, int, int, _Handle)>();
    final raw = frame<Uint8>(width * height * 4);
    _bindFramebuffer(_glFramebuffer, target);
    read(0, 0, width, height, _glRgba, _glUnsignedByte, raw.cast());
    _bindFramebuffer(_glFramebuffer, 0);
    if (_glError() != 0) return null;
    final bytes = raw.asTypedList(width * height * 4);
    var visible = false;
    for (var i = 0; i < bytes.length; i += 4) {
      if (bytes[i] != 0 || bytes[i + 1] != 0 || bytes[i + 2] != 0) {
        visible = true;
        break;
      }
    }
    if (!visible) return null;
    return img.encodePng(
      img.Image.fromBytes(
        width: width,
        height: height,
        bytes: bytes.buffer,
        order: img.ChannelOrder.rgba,
      ),
      level: 2,
    );
  }

  void close() {
    if (_madeCurrent) {
      _makeCurrent(_display, nullptr, nullptr, nullptr);
    }
    if (_context != nullptr) _destroyContext(_display, _context);
    if (_surface != nullptr) _destroySurface(_display, _surface);
    if (_previousApi != 0) _bindApi(_previousApi);
    if (_madeCurrent && _previousContext != nullptr) {
      _makeCurrent(
        _previousDisplay,
        _previousDraw,
        _previousRead,
        _previousContext,
      );
    }
  }
}

final class _Mpv {
  _Mpv(DynamicLibrary library)
    : client = gen.MPV(library),
      create = library
          .lookupFunction<
            Int32 Function(
              _HandleOut,
              Pointer<gen.mpv_handle>,
              Pointer<_RenderParam>,
            ),
            int Function(
              _HandleOut,
              Pointer<gen.mpv_handle>,
              Pointer<_RenderParam>,
            )
          >('mpv_render_context_create'),
      update = library
          .lookupFunction<Uint64 Function(_Handle), int Function(_Handle)>(
            'mpv_render_context_update',
          ),
      draw = library
          .lookupFunction<
            Int32 Function(_Handle, Pointer<_RenderParam>),
            int Function(_Handle, Pointer<_RenderParam>)
          >('mpv_render_context_render'),
      freeContext = library
          .lookupFunction<Void Function(_Handle), void Function(_Handle)>(
            'mpv_render_context_free',
          );

  final gen.MPV client;
  final int Function(_HandleOut, Pointer<gen.mpv_handle>, Pointer<_RenderParam>)
  create;
  final int Function(_Handle) update;
  final int Function(_Handle, Pointer<_RenderParam>) draw;
  final void Function(_Handle) freeContext;

  Uint8List? render(
    Arena arena,
    _Egl egl,
    String input,
    String shaders,
    int width,
    int height, {
    Set<String> requiredPasses = const {},
  }) {
    final handle = client.mpv_create();
    if (handle == nullptr) return null;
    final apiAddress = arena<_Handle>();
    Pointer<gen.mpv_handle> trace = nullptr;
    final getProc = NativeCallable<_GlProc>.isolateLocal(
      (_Handle _, Pointer<Utf8> name) => egl.getProc(name),
    );
    try {
      Pointer<Int8> string(String value) =>
          value.toNativeUtf8(allocator: arena).cast();
      for (final option in {
        'config': 'no',
        'load-scripts': 'no',
        'vo': 'libmpv',
        'audio': 'no',
        'hwdec': 'no',
        'gpu-hwdec-interop': 'no',
        'vd-lavc-dr': 'no',
        'vd-lavc-threads': '1',
        // The private Y4M still was encoded as full-range BT.601. The Y4M
        // header cannot express its matrix; don't let mpv guess it from
        // dimensions. This format filter tags the samples, not a conversion.
        'vf': 'format=colormatrix=bt.601:colorlevels=full',
        ...mpvLanczos3Options,
        'keep-open': 'yes',
        'framedrop': 'no',
        'osc': 'no',
        'osd-level': '0',
        'dither-depth': 'no',
        'glsl-shaders': shaders,
      }.entries) {
        if (client.mpv_set_option_string(
              handle,
              string(option.key),
              string(option.value),
            ) <
            0) {
          return null;
        }
      }
      if (client.mpv_initialize(handle) < 0) return null;
      for (final e in mpvLanczos3Options.entries) {
        final value = client.mpv_get_property_string(handle, string(e.key));
        if (value == nullptr) return null;
        try {
          if (!mpvScalingOptionMatches(
            e.value,
            value.cast<Utf8>().toDartString(),
          )) {
            return null;
          }
        } finally {
          client.mpv_free(value.cast());
        }
      }
      trace = client.mpv_create_weak_client(handle, nullptr);
      if (trace == nullptr ||
          client.mpv_request_log_messages(trace, string('trace')) < 0) {
        return null;
      }
      final init = arena<_GlInit>();
      init.ref.getProc = getProc.nativeFunction;
      final args = arena<_RenderParam>(4);
      args[0]
        ..type = 1
        ..data = string('opengl').cast(); // API_TYPE
      args[1]
        ..type = 2
        ..data = init.cast(); // OPENGL_INIT_PARAMS
      if (create(apiAddress, handle, args) < 0 || apiAddress.value == nullptr) {
        return null;
      }
      final api = apiAddress.value;
      final cmd = arena<Pointer<Int8>>(3);
      cmd[0] = string('loadfile');
      cmd[1] = string(input);
      if (client.mpv_command_async(handle, 0, cmd) < 0) return null;
      final fbo = arena<_Fbo>();
      fbo.ref
        ..id = egl.target
        ..width = width
        ..height = height
        ..internalFormat = _glRgba8;
      final flip = arena<Int32>();
      args[0]
        ..type = 3
        ..data = fbo.cast(); // OPENGL_FBO
      args[1]
        ..type = 4
        ..data = flip.cast(); // FLIP_Y=0: readback row zero = top of image
      args[2]
        ..type = 12
        ..data = (arena<Int32>()).cast(); // Don't block for a display time.
      final clock = Stopwatch()..start();
      var playbackReady = false;
      var renderedReadyFrame = false;
      var sawShaderPass = false;
      var readbackAttempts = 0;
      final hybrid =
          requiredPasses.any((name) => name.startsWith('AWHybrid-RestoreS-'))
          ? HybridPassSequence(requiredPasses)
          : null;
      final missing = hybrid == null ? requiredPasses.toSet() : <String>{};
      bool proven() => sawShaderPass && (hybrid?.complete ?? missing.isEmpty);
      // A synchronous cold shader compile can finish just past the polling
      // deadline. If that draw has already supplied the full pass evidence
      // and the still is ready, allow exactly one held-frame draw/readback.
      // Do not extend polling for a missing event or retry a late blank frame.
      bool pendingProvenFrame() =>
          playbackReady &&
          !renderedReadyFrame &&
          proven() &&
          readbackAttempts == 0;
      while (clock.elapsed < const Duration(seconds: 4) ||
          pendingProvenFrame()) {
        final pending = (update(api) & 1) != 0;
        if (pending || playbackReady && !renderedReadyFrame) {
          if (draw(api, args) < 0) {
            return null;
          }
          renderedReadyFrame = playbackReady;
        }
        while (true) {
          final event = client.mpv_wait_event(handle, 0).ref;
          if (event.event_id == gen.mpv_event_id.MPV_EVENT_NONE) break;
          if (event.event_id == gen.mpv_event_id.MPV_EVENT_PLAYBACK_RESTART) {
            playbackReady = true;
          }
          if (event.event_id == gen.mpv_event_id.MPV_EVENT_SHUTDOWN ||
              event.event_id == gen.mpv_event_id.MPV_EVENT_QUEUE_OVERFLOW ||
              event.event_id == gen.mpv_event_id.MPV_EVENT_END_FILE) {
            return null;
          }
        }
        // Verbose shader logs cannot crowd the one-shot playback event queue.
        while (true) {
          final event = client.mpv_wait_event(trace, 0).ref;
          if (event.event_id == gen.mpv_event_id.MPV_EVENT_NONE) break;
          if (event.event_id == gen.mpv_event_id.MPV_EVENT_SHUTDOWN ||
              event.event_id == gen.mpv_event_id.MPV_EVENT_QUEUE_OVERFLOW) {
            return null;
          }
          if (event.event_id == gen.mpv_event_id.MPV_EVENT_LOG_MESSAGE) {
            final message = event.data.cast<gen.mpv_event_log_message>().ref;
            final prefix = message.prefix.cast<Utf8>().toDartString();
            if (!CunnyTraceEvidence.isRenderer(prefix)) continue;
            if (message.log_level > 0 && message.log_level <= 20) {
              return null;
            }
            if (message.log_level == 70 &&
                message.text.cast<Uint8>()[0] == 112) {
              final log = message.text.cast<Utf8>().toDartString();
              if (log.startsWith("pass 'user shader: ")) {
                // This is the executed pass list, not hook registration or
                // a shader echo. A still's first GPU timing may be zero.
                sawShaderPass = true;
                if (hybrid != null) {
                  hybrid.record(log);
                } else {
                  missing.removeWhere(
                    (name) => log.startsWith("pass 'user shader: $name ("),
                  );
                }
              }
            }
          }
        }
        // mpv queues both decoded frames and starting redraws, and may move
        // a queued frame to its current-frame slot if the host misses its
        // display deadline. Render the *held* still after playback reports
        // readiness, even if a separate update flag has already cleared.
        if (renderedReadyFrame && proven()) {
          final pixels = egl.pixels(width, height, arena);
          if (pixels != null) return pixels;
          if (++readbackAttempts >= 5) return null;
          // A finite repeat of the same pixels may be queued next. Avoid
          // reading the same blank target repeatedly before it is drawn.
          renderedReadyFrame = false;
          sleep(const Duration(milliseconds: 45));
        }
        sleep(const Duration(milliseconds: 3));
      }
      return null;
    } finally {
      if (trace != nullptr) client.mpv_destroy(trace);
      final api = apiAddress.value;
      if (api != nullptr) freeContext(api);
      client.mpv_terminate_destroy(handle);
      getProc.close();
    }
  }
}
