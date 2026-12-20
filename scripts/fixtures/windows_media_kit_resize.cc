// ABI-shaped test double for the pinned plugin. Exercise the generated
// production VideoOutput without a Windows GPU, D3D, EGL, mpv or Flutter SDK.
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <functional>
#include <future>
#include <iostream>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <stdexcept>

using HANDLE = void*;
struct ID3D11Texture2D { int pixel = 0; };
namespace Microsoft::WRL {
template<class T> struct ComPtr : std::shared_ptr<T> {
  using std::shared_ptr<T>::shared_ptr;
  // Model WRL's overloaded operator&: it returns a COM out-parameter
  // proxy, not the address of the owning ComPtr accepted by the callback.
  struct ComPtrRef {};
  ComPtrRef operator&() { return {}; }
  void Reset() { this->reset(); }
};
}
struct FlutterDesktopGpuSurfaceDescriptor {
  size_t struct_size, width, height, visible_width, visible_height;
  HANDLE handle;
  int format;
  void* release_context;
  void (*release_callback)(void*);
};
struct FlutterDesktopPixelBuffer {
  const uint8_t* buffer;
  size_t width, height;
  void* release_context;
  void (*release_callback)(void*);
};
constexpr int kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle = 1;
constexpr int kFlutterDesktopPixelFormatBGRA8888 = 2;

namespace flutter {
using Gpu = std::function<const FlutterDesktopGpuSurfaceDescriptor*(int,int)>;
using Sw = std::function<const FlutterDesktopPixelBuffer*(int,int)>;
struct GpuSurfaceTexture { Gpu cb; GpuSurfaceTexture(int, Gpu cb) : cb(cb) {} };
struct PixelBufferTexture { Sw cb; explicit PixelBufferTexture(Sw cb) : cb(cb) {} };
struct TextureVariant {
  Gpu gpu;
  Sw sw;
  explicit TextureVariant(GpuSurfaceTexture t) : gpu(t.cb) {}
  explicit TextureVariant(PixelBufferTexture t) : sw(t.cb) {}
};
struct Registry {
  TextureVariant* active = nullptr;
  int registered = 0, unregistered = 0, frames = 0;
  int64_t RegisterTexture(TextureVariant* item) {
    ++registered;
    active = item;
    return 17;
  }
  template<class F> void UnregisterTexture(int64_t id, F f) {
    assert(id == 17 && active);
    ++unregistered;
    active = nullptr;
    f();
  }
  void MarkTextureFrameAvailable(int64_t id) {
    assert(id == 17 && active);
    ++frames;
  }
};
struct PluginRegistrarWindows {
  Registry registry;
  Registry* texture_registrar() { return &registry; }
};
}

int current_pixel = 0;
bool failed = false, paused = false, fail_allocation = false;
std::function<void()> while_resizing;
struct ANGLESurfaceManager {
  int w, h;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> external{new ID3D11Texture2D()};
  ANGLESurfaceManager(int w, int h) : w(w), h(h) {}
  void SetSize(int width, int height) {
    if (w == width && h == height) return;
    if (fail_allocation) {
      w = h = 0;
      throw std::runtime_error("allocation failure");
    }
    external = Microsoft::WRL::ComPtr<ID3D11Texture2D>(new ID3D11Texture2D());
    w = width;
    h = height;
    if (while_resizing) while_resizing();
  }
  HANDLE handle() { return external.get(); }
  auto SharePresentedTexture() { return external; }
  void Draw(const std::function<void()>& f) { f(); }
  void Read() { external->pixel = current_pixel; }
  void MakeCurrent(bool) {}
};
struct ThreadPool {
  template<class F> auto Post(F&& f) {
    std::packaged_task<std::invoke_result_t<F>()> t(std::forward<F>(f));
    auto result = t.get_future();
    t();
    return result;
  }
};
using mpv_handle = int;
using mpv_render_context = int;
struct mpv_render_param { int type; const void* data; };
struct mpv_opengl_init_params { void* (*proc)(void*, const char*); void* ctx; };
struct mpv_opengl_fbo { int fbo, w, h, internal_format; };
struct mpv_node;
struct node_list { int num; char** keys; mpv_node* values; };
struct mpv_node { int format; struct { node_list* list; int64_t int64; } u; };
enum {
  MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,
  MPV_RENDER_PARAM_INVALID, MPV_RENDER_PARAM_OPENGL_FBO,
  MPV_RENDER_PARAM_SW_SIZE, MPV_RENDER_PARAM_SW_FORMAT,
  MPV_RENDER_PARAM_SW_STRIDE, MPV_RENDER_PARAM_SW_POINTER,
  MPV_FORMAT_FLAG, MPV_FORMAT_NODE, MPV_FORMAT_NODE_MAP, MPV_FORMAT_INT64,
};
constexpr char MPV_RENDER_API_TYPE_OPENGL[] = "opengl";
constexpr char MPV_RENDER_API_TYPE_SW[] = "sw";
void* eglGetProcAddress(const char*) { return nullptr; }
void mpv_set_option_string(mpv_handle*, const char*, const char*) {}
int mpv_render_context_create(mpv_render_context** result, mpv_handle*, mpv_render_param*) {
  *result = new int;
  return 0;
}
std::function<void()> frame;
void mpv_render_context_set_update_callback(mpv_render_context*, void(*cb)(void*), void* p) {
  frame = cb ? std::function<void()>([cb, p]() { cb(p); }) : std::function<void()>();
}
void mpv_render_context_free(mpv_render_context* p) { delete p; }
int mpv_get_property(mpv_handle*, const char*, int type, void* data) {
  if (type == MPV_FORMAT_FLAG) *static_cast<int*>(data) = paused;
  if (type == MPV_FORMAT_NODE) static_cast<mpv_node*>(data)->format = 0;
  return 0;
}
void mpv_free_node_contents(mpv_node*) {}
int mpv_render_context_render(mpv_render_context*, mpv_render_param* params) {
  if (failed) return -1;
  ++current_pixel;
  size_t pitch = 0;
  size_t width = 0;
  for (; params->type != MPV_RENDER_PARAM_INVALID; ++params) {
    if (params->type == MPV_RENDER_PARAM_SW_SIZE) {
      width = static_cast<size_t>(*static_cast<const int32_t*>(params->data));
    } else if (params->type == MPV_RENDER_PARAM_SW_STRIDE) {
      pitch = *static_cast<const size_t*>(params->data);
    } else if (params->type == MPV_RENDER_PARAM_SW_POINTER) {
      assert(width > 0 && pitch == 4 * width);
      auto* pixels = static_cast<uint8_t*>(const_cast<void*>(params->data));
      pixels[0] = pixels[pitch] = static_cast<uint8_t>(current_pixel);
    }
  }
  return 0;
}

// INSERT_VIDEO_OUTPUT

int main() {
  for (bool hardware : {true, false}) {
    flutter::PluginRegistrarWindows registrar;
    ThreadPool worker;
    auto& registry = registrar.registry;
    paused = false;
    current_pixel = 0;
    int notifications = 0;
    {
      VideoOutput output(123, {640, 360, hardware}, &registrar, &worker);
      output.SetTextureUpdateCallback([&](int64_t id, int64_t w, int64_t h) {
        assert(id == 17);
        ++notifications;
        if (notifications == 1) return;
        assert(w > 0 && h > 0);
        if (hardware) {
          auto* d = registry.active->gpu(0,0);
          assert(d && d->width == static_cast<size_t>(w));
          d->release_callback(d->release_context);
          assert(d->height == static_cast<size_t>(h));
        } else {
          auto* d = registry.active->sw(0,0);
          assert(d && d->width == static_cast<size_t>(w));
          d->release_callback(d->release_context);
        }
      });
      auto read = [&](size_t width, int pixel) {
        if (hardware) {
          auto* d = registry.active->gpu(0,0);
          assert(d && d->width == width);
          assert(static_cast<ID3D11Texture2D*>(d->handle)->pixel == pixel);
          d->release_callback(d->release_context);
        } else {
          auto* d = registry.active->sw(0,0);
          assert(d && d->width == width && d->buffer[0] == pixel);
          assert(d->buffer[4 * width] == pixel);
          d->release_callback(d->release_context);
        }
      };
      frame();
      read(640, 1);
      while_resizing = [&]() { read(640, 1); };
      output.SetSize(1280, 720);
      failed = true;
      frame();
      failed = false;
      assert(notifications == 2 && registry.frames == 1);
      read(640, 1);
      while_resizing = {};
      frame();
      read(1280, 2);
      paused = true;
      if (hardware) {
        fail_allocation = true;
        output.SetSize(640, 360);
        fail_allocation = false;
        read(1280, 2);
        frame();
      } else {
        output.SetSize(640, 360);
      }
      read(640, 3);
      assert(registry.registered == 1 && registry.unregistered == 0);
      assert(notifications == 4 && registry.frames == 3);
    }
    assert(registry.unregistered == 1 && !frame);
  }
  std::cout << "PASS Windows MediaKit generated VideoOutput: GPU/SW retention, "
               "stable ID, failed replacement, paused reverse resize, teardown\n";
}
