#include "include/media_kit_video/texture_sw.h"
#include "include/media_kit_video/video_output_manager.h"
#include <cassert>
#include <cstdio>
#include <cstdlib>

typedef struct _ProbeRegistrar {
  GObject parent_instance;
  FlTexture* texture;
  int registered, notifications, unregistered;
} ProbeRegistrar;
typedef struct _ProbeRegistrarClass { GObjectClass parent_class; } ProbeRegistrarClass;
static void probe_iface_init(FlTextureRegistrarInterface* iface) {
  iface->register_texture = [](FlTextureRegistrar* registrar, FlTexture* texture) -> gboolean {
    auto* p = (ProbeRegistrar*)registrar;
    assert(!p->texture && FL_IS_PIXEL_BUFFER_TEXTURE(texture));
    p->texture = texture;
    ++p->registered;
    return TRUE;
  };
  iface->mark_texture_frame_available = [](FlTextureRegistrar* registrar, FlTexture* texture) -> gboolean {
    auto* p = (ProbeRegistrar*)registrar;
    assert(p->texture == texture);
    ++p->notifications;
    return TRUE;
  };
  iface->unregister_texture = [](FlTextureRegistrar* registrar, FlTexture* texture) -> gboolean {
    auto* p = (ProbeRegistrar*)registrar;
    assert(p->texture == texture);
    p->texture = nullptr;
    ++p->unregistered;
    return TRUE;
  };
}
G_DEFINE_TYPE_WITH_CODE(ProbeRegistrar, probe_registrar, G_TYPE_OBJECT,
    G_IMPLEMENT_INTERFACE(fl_texture_registrar_get_type(), probe_iface_init))
static void probe_registrar_init(ProbeRegistrar*) {}
static void probe_registrar_class_init(ProbeRegistrarClass*) {}

struct Dimensions { int64_t id = 0, w = 0, h = 0; };
static void ready_probe(ProbeRegistrar* p, int after) {
  const gint64 deadline = g_get_monotonic_time() + 3000000;
  while (p->notifications <= after && g_get_monotonic_time() < deadline) {
    while (g_main_context_iteration(nullptr, FALSE)) {}
    g_usleep(1000);
  }
  assert(p->notifications > after);
}
static const guint8* sample(ProbeRegistrar* p, unsigned w, unsigned h) {
  const guint8* data = nullptr;
  guint32 sampled_width = 0, sampled_height = 0;
  auto* texture = FL_PIXEL_BUFFER_TEXTURE(p->texture);
  assert(FL_PIXEL_BUFFER_TEXTURE_GET_CLASS(texture)->copy_pixels(
      texture, &data, &sampled_width, &sampled_height, nullptr));
  std::fprintf(stderr, "expected %ux%u, native sample %ux%u\n",w,h,sampled_width,sampled_height);
  assert(data && sampled_width == w && sampled_height == h);
  unsigned colored = 0;
  for (unsigned y = 0; y < h; y += 3)
    for (unsigned x = 0; x < w; x += 3) {
      const auto* px = &data[(y * w + x) * 4];
      colored += px[0] > 45 || px[1] > 45 || px[2] > 45;
    }
  std::fprintf(stderr,"decoded non-black samples=%u\n",colored);
  assert(colored > w*h/50);
  return data;
}

int main(int argc, char** argv) {
  assert(argc == 2);
  auto* p = (ProbeRegistrar*)g_object_new(probe_registrar_get_type(),nullptr);
  auto* manager = video_output_manager_new(FL_TEXTURE_REGISTRAR(p), nullptr);
  auto* mpv = mpv_create();
  assert(mpv);
  assert(mpv_set_option_string(mpv,"vo","libmpv")==0);
  mpv_set_option_string(mpv, "audio", "no");
  mpv_set_option_string(mpv, "hwdec", "no");
  mpv_set_option_string(mpv, "keep-open", "yes");
  assert(mpv_initialize(mpv) == 0);
  Dimensions geometry;
  auto handle = (gint64)mpv;
  video_output_manager_create(manager,handle,VideoOutputConfiguration(320,180,false),
    [](gint64 id,gint64 w,gint64 h,gpointer data){
      auto* g = (Dimensions*)data;
      if (g->id) assert(g->id == id);
      *g = {id,w,h};
    },&geometry);
  const char* command[]={"loadfile",argv[1],nullptr};
  assert(mpv_command(mpv, command)==0);
  const gint64 playing_deadline = g_get_monotonic_time() + 3000000;
  double playing_position = 0.0;
  while (playing_position <= 0.15 && g_get_monotonic_time() < playing_deadline) {
    while (g_main_context_iteration(nullptr,FALSE)) {}
    mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &playing_position);
    g_usleep(1000);
  }
  std::fprintf(stderr, "decoded time-pos %.3f s\n", playing_position);
  assert(playing_position > 0.15);
  int pause = 1;
  assert(mpv_set_property(mpv,"pause",MPV_FORMAT_FLAG,&pause)==0);
  for (int i=0; i<10; ++i) {
    while (g_main_context_iteration(nullptr,FALSE)) {}
    g_usleep(10000);
  }
  const auto* inline_pixels = sample(p,320,180);
  int paused=0;
  assert(mpv_get_property(mpv,"pause",MPV_FORMAT_FLAG,&paused)==0 && paused);
  auto mark=p->notifications;
  auto id=geometry.id;
  video_output_manager_set_size(manager,handle,1280,720);
  assert(sample(p,320,180) == inline_pixels); // No relabeling old memory.
  assert(geometry.id==id && geometry.w==320 && geometry.h==180);
  ready_probe(p,mark);
  const auto* full_pixels = sample(p,1280,720);
  assert(full_pixels != inline_pixels);
  assert(geometry.id==id && geometry.w==1280 && geometry.h==720);
  mark=p->notifications;
  video_output_manager_set_size(manager,handle,320,180);
  assert(sample(p,1280,720) == full_pixels);
  ready_probe(p,mark);
  sample(p,320,180);
  assert(p->registered==1 && p->unregistered==0 && geometry.id==id);
  mark=p->notifications;
  video_output_manager_set_size(manager,handle,320,180);
  while (g_main_context_iteration(nullptr,FALSE)) {}
  assert(p->notifications==mark);
  video_output_manager_set_size(manager,handle,4000,1600);
  sample(p,320,180);
  ready_probe(p,mark);
  sample(p,1920,768);  // Large S/W targets fit the cap without stretching.
  assert(geometry.id==id && geometry.w==1920 && geometry.h==768);
  mark=p->notifications;
  // Disposal while resize redraw is queued must detach before the decoder dies.
  video_output_manager_set_size(manager,handle,1280,720);
  video_output_manager_dispose(manager,handle);
  assert(p->unregistered==1);
  mpv_terminate_destroy(mpv);
  while (g_main_context_iteration(nullptr,FALSE)) {}
  assert(p->notifications==mark && p->registered==1 && p->unregistered==1);
  g_object_unref(manager);
  g_object_unref(p);
  std::puts("PASS: no software buffer relabeling, both paused resize directions, one native texture lifetime");
}
