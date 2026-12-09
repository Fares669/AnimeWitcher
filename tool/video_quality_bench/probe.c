// Test-only: real libmpv OpenGL render API. Never linked into the player.
// cc -O2 -Wall -Wextra probe.c $(pkg-config --cflags --libs mpv egl gl) -o probe
#define _DEFAULT_SOURCE
#define GL_GLEXT_PROTOTYPES 1
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/gl.h>
#include <GL/glext.h>
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "failed line %d: %s\n", __LINE__, #x); return 1; } } while (0)

static double ms(clockid_t clock) {
    struct timespec t;
    clock_gettime(clock, &t);
    return 1000. * t.tv_sec + t.tv_nsec / 1e6;
}
static void *gl_proc(void *ctx, const char *name) {
    (void)ctx;
    return (void *)eglGetProcAddress(name);
}
static int64_t number(mpv_handle *p, const char *name) {
    int64_t n;
    return mpv_get_property(p, name, MPV_FORMAT_INT64, &n) < 0 ? -1 : n;
}
static int drain(mpv_handle *log) {
    for (;;) {
        mpv_event *e = mpv_wait_event(log, 0);
        if (e->event_id == MPV_EVENT_NONE) return 1;
        if (e->event_id == MPV_EVENT_QUEUE_OVERFLOW) return 0;
        if (e->event_id != MPV_EVENT_LOG_MESSAGE) continue;
        mpv_event_log_message *m = e->data;
        if (strcmp(m->prefix, "libmpv_render")) continue;
        if (m->log_level <= MPV_LOG_LEVEL_ERROR) {
            fprintf(stderr, "%s", m->text);
            return 0;
        }
        // Real renderer trace labels/timers (not shader file comments).
        if (!strncmp(m->text, "pass 'user shader: ", 19) ||
            (getenv("AW_PROBE_ALL_PASSES") && !strncmp(m->text, "pass '", 6)))
            fputs(m->text, stdout);
    }
}
static int nonflat(const unsigned char *p, size_t n) {
    unsigned char seen[256] = {0};
    int count = 0;
    for (size_t i = 0; i < n; i += n < 4096 ? 1 : 29) if (!seen[p[i]]) {
        seen[p[i]] = 1;
        if (++count == 16) return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    // INPUT SHADER-or-empty FBO_WIDTH FBO_HEIGHT timing|capture OUTPUT_PPM-or-dash
    if (argc != 7) return 2;
    int w = atoi(argv[3]), h = atoi(argv[4]), capture = !strcmp(argv[5], "capture");
    CHECK(w > 0 && h > 0 && w <= 4096 && h <= 4096 && (capture || !strcmp(argv[5], "timing")));
    EGLDisplay d = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    EGLConfig cfg; EGLint n;
    CHECK(eglInitialize(d, NULL, NULL) && eglBindAPI(EGL_OPENGL_API));
    const EGLint attr[] = {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
                           EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE};
    CHECK(eglChooseConfig(d, attr, &cfg, 1, &n) && n == 1);
    const EGLint size[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
    EGLSurface s = eglCreatePbufferSurface(d, cfg, size);
    EGLContext c = eglCreateContext(d, cfg, EGL_NO_CONTEXT, NULL);
    CHECK(eglMakeCurrent(d, s, s, c));
    fprintf(stderr, "%s | %s\n", glGetString(GL_VERSION), glGetString(GL_RENDERER));
    mpv_handle *p = mpv_create();
    CHECK(p);
    const char *options[][2] = {
        {"config","no"},{"vo","libmpv"},{"audio","no"},{"hwdec","no"},{"load-scripts","no"},
        {"vd-lavc-dr","no"},{"vd-lavc-threads","1"},{"osc","no"},{"osd-level","0"},
        {"scale","bilinear"},{"dscale","bilinear"},{"cscale","bilinear"},{"dither-depth","no"},
        {"sigmoid-upscaling","no"},{"linear-upscaling","no"},{"linear-downscaling","no"},
        {"framedrop","no"},{"keep-open","yes"},{"loop-file",capture ? "inf" : "no"},
    };
    for (size_t i = 0; i < sizeof(options)/sizeof(options[0]); ++i)
        CHECK(mpv_set_option_string(p, options[i][0], options[i][1]) >= 0);
    // Bench-only overrides, before VO construction. Never change app options.
    const char *overrides[][2] = {
        {"AW_PROBE_SCALE","scale"},{"AW_PROBE_DSCALE","dscale"},{"AW_PROBE_CSCALE","cscale"},
        {"AW_PROBE_LINEAR_UP","linear-upscaling"},{"AW_PROBE_LINEAR_DOWN","linear-downscaling"},
        {"AW_PROBE_SIGMOID","sigmoid-upscaling"},{"AW_PROBE_CORRECT_DOWN","correct-downscaling"},
        {"AW_PROBE_RING","scale-antiring"},{"AW_PROBE_RING","dscale-antiring"},
        {"AW_PROBE_RING","cscale-antiring"},{"AW_PROBE_RADIUS","scale-radius"},
        {"AW_PROBE_RADIUS","dscale-radius"},{"AW_PROBE_RADIUS","cscale-radius"},
        // Set after the shared override so a downscale A/B changes one option.
        {"AW_PROBE_DOWN_RING","dscale-antiring"}
    };
    for (size_t i=0; i<sizeof(overrides)/sizeof(overrides[0]); ++i) {
        const char *v=getenv(overrides[i][0]);
        if(v) CHECK(mpv_set_option_string(p,overrides[i][1],v)>=0);
    }
    CHECK(mpv_initialize(p) >= 0);
    mpv_opengl_init_params gl = {.get_proc_address = gl_proc};
    mpv_render_param init[] = {{MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
                               {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},{0}};
    mpv_render_context *r = NULL;
    CHECK(mpv_render_context_create(&r, p, init) >= 0);
    mpv_handle *log = mpv_create_weak_client(p, NULL);
    CHECK(log && mpv_request_log_messages(log, capture ? "trace" : "error") >= 0);
    CHECK(mpv_set_property_string(p, "glsl-shaders", argv[2]) >= 0);
    const char *load[] = {"loadfile", argv[1], NULL};
    CHECK(mpv_command_async(p, 0, load) >= 0);

    GLuint fbo, tex;
    glGenTextures(1, &tex); glBindTexture(GL_TEXTURE_2D, tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glGenFramebuffers(1, &fbo); glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    glBindFramebuffer(GL_FRAMEBUFFER, 0); glBindTexture(GL_TEXTURE_2D, 0);
    int flip=1, block=0;
    mpv_opengl_fbo target = {(int)fbo,w,h,GL_RGBA8};
    mpv_render_param out[] = {{MPV_RENDER_PARAM_OPENGL_FBO,&target},{MPV_RENDER_PARAM_FLIP_Y,&flip},
                              {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME,&block},{0}};
    const size_t bytes = (size_t)w*h*3;
    unsigned char *prev = capture ? malloc(bytes) : NULL, *curr = capture ? malloc(bytes) : NULL;
    CHECK(!capture || (prev && curr));
    int stable=0, captured=0, frames=0, warmup=5;
    int short_capture=capture && getenv("AW_PROBE_SHORT_CAPTURE");
    int wanted=17;
    int64_t vo_start=-1, vd_start=-1;
    double start=0, cpu_start=0, last=0, end=0;
    double deadline = ms(CLOCK_MONOTONIC) + 90000;
    while (frames < wanted && !(short_capture && stable) && ms(CLOCK_MONOTONIC) < deadline) {
        CHECK(drain(log));
        if (!(mpv_render_context_update(r) & MPV_RENDER_UPDATE_FRAME)) { usleep(500); continue; }
        mpv_render_frame_info info = {0};
        mpv_render_param query = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &info};
        CHECK(mpv_render_context_get_info(r, query) >= 0);
        const int fresh = (info.flags & MPV_RENDER_FRAME_INFO_PRESENT) &&
                     !(info.flags & (MPV_RENDER_FRAME_INFO_REDRAW | MPV_RENDER_FRAME_INFO_REPEAT));
        const double t = ms(CLOCK_MONOTONIC);
        CHECK(mpv_render_context_render(r,out) >= 0);
        glFinish();
        const double finish = ms(CLOCK_MONOTONIC);
        mpv_render_context_report_swap(r);
        if (!fresh) continue;  // black startup/resize/pause redraws are not video frames
        frames++;
        if (frames == warmup) {
            start=last=finish;
            cpu_start=ms(CLOCK_PROCESS_CPUTIME_ID);
            vo_start=number(p,"frame-drop-count"); vd_start=number(p,"decoder-frame-drop-count");
        } else if (!capture && frames > warmup) {
            printf("frame,%d,%.6f,%.6f\n",frames-warmup,finish-t,finish-last);
            last=end=finish;
        }
        if (capture && frames >= 3 && !stable) {
            GLint saved; glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &saved);
            glBindFramebuffer(GL_READ_FRAMEBUFFER,fbo); glReadBuffer(GL_COLOR_ATTACHMENT0);
            glPixelStorei(GL_PACK_ALIGNMENT,1); glReadPixels(0,0,w,h,GL_RGB,GL_UNSIGNED_BYTE,curr);
            glPixelStorei(GL_PACK_ALIGNMENT,4); glBindFramebuffer(GL_READ_FRAMEBUFFER,(GLuint)saved);
            CHECK(glGetError()==GL_NO_ERROR);
            if (!nonflat(curr, bytes)) continue;
            if (captured) {
                unsigned long long sum=0; int max=0;
                for (size_t i=0; i<bytes; ++i) {
                    int delta=abs((int)prev[i]-curr[i]); sum+=(unsigned)delta; if(delta>max)max=delta;
                }
                stable=max<=2 && (double)sum/bytes<=.1;
                if (stable) printf("repeat,max=%d,mae=%.6f\n",max,(double)sum/bytes);
            }
            memcpy(prev,curr,bytes);
            captured=1;
        }
    }
    const double cpu_end=ms(CLOCK_PROCESS_CPUTIME_ID);
    CHECK((frames==wanted || (short_capture && stable)) && drain(log));
    for (size_t i=0; i<sizeof(overrides)/sizeof(overrides[0]); ++i) {
        if(!getenv(overrides[i][0])) continue;
        char *v=mpv_get_property_string(p,overrides[i][1]); CHECK(v);
        printf("option,%s,%s\n",overrides[i][1],v); mpv_free(v);
    }
    if(capture) {
        CHECK(stable);
        FILE *f=fopen(argv[6],"wb"); CHECK(f);
        fprintf(f,"P6\n%d %d\n255\n",w,h);
        CHECK(fwrite(prev,1,bytes,f)==bytes && !fclose(f));
    } else {
        struct rusage usage; CHECK(!getrusage(RUSAGE_SELF,&usage));
        printf("summary,%.6f,%.6f,%ld,%" PRId64 ",%" PRId64 "\n",
               end-start,cpu_end-cpu_start,usage.ru_maxrss,
               vo_start < 0 ? -1 : number(p,"frame-drop-count")-vo_start,
               vd_start < 0 ? -1 : number(p,"decoder-frame-drop-count")-vd_start);
    }
    // Optional real-frame witness AFTER timing/RSS sampling so a fast blank
    // render cannot look like an optimization. Do not rank rejected runs.
    if (!capture && getenv("AW_PROBE_TIME_WITNESS")) {
        unsigned char *witness=malloc(bytes); CHECK(witness);
        glBindFramebuffer(GL_READ_FRAMEBUFFER,fbo); glReadBuffer(GL_COLOR_ATTACHMENT0);
        glPixelStorei(GL_PACK_ALIGNMENT,1);
        glReadPixels(0,0,w,h,GL_RGB,GL_UNSIGNED_BYTE,witness);
        CHECK(glGetError()==GL_NO_ERROR);
        FILE *f=fopen(getenv("AW_PROBE_TIME_WITNESS"),"wb"); CHECK(f);
        fprintf(f,"P6\n%d %d\n255\n",w,h);
        CHECK(fwrite(witness,1,bytes,f)==bytes && !fclose(f));
        free(witness);
    }
    printf("decoded,%" PRId64 ",%" PRId64 "\n",number(p,"video-params/w"),number(p,"video-params/h"));
    free(prev); free(curr); mpv_destroy(log); mpv_render_context_free(r); mpv_terminate_destroy(p);
    glDeleteFramebuffers(1,&fbo); glDeleteTextures(1,&tex);
    eglMakeCurrent(d,EGL_NO_SURFACE,EGL_NO_SURFACE,EGL_NO_CONTEXT);
    eglDestroyContext(d,c); eglDestroySurface(d,s); eglTerminate(d);
    return 0;
}
