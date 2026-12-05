// Headless CI witness: same libmpv OpenGL render API and non-advanced context
// used by media_kit_video's desktop texture. Read pixels ONLY in this test.
// pkg-config: mpv egl gl; run through check.py with a deterministic still clip.
#define _DEFAULT_SOURCE
#include <EGL/egl.h>
#include <EGL/eglext.h>
#define GL_GLEXT_PROTOTYPES 1
#include <GL/gl.h>
#include <GL/glext.h>
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static void *gl_proc(void *unused, const char *name) {
    (void)unused;
    return (void *)eglGetProcAddress(name);
}
static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
int main(int argc, char **argv) {
    // args: deterministic YUV clip, shader, true FBO width/height, output.ppm
    if (argc != 6) return 2;
    const int width = atoi(argv[3]), height = atoi(argv[4]);
    if (width <= 0 || height <= 0 || width > 1920 || height > 1080) return 2;
    EGLDisplay d = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    EGLint major, minor, count;
    if (!eglInitialize(d, &major, &minor) || !eglBindAPI(EGL_OPENGL_API)) return 3;
    const EGLint attr[] = {EGL_SURFACE_TYPE,EGL_PBUFFER_BIT,EGL_RENDERABLE_TYPE,EGL_OPENGL_BIT,
                           EGL_RED_SIZE,8,EGL_GREEN_SIZE,8,EGL_BLUE_SIZE,8,EGL_NONE};
    EGLConfig cfg;
    if (!eglChooseConfig(d, attr, &cfg, 1, &count) || count != 1) return 3;
    const EGLint size[] = {EGL_WIDTH,width,EGL_HEIGHT,height,EGL_NONE};
    EGLSurface surface = eglCreatePbufferSurface(d,cfg,size);
    EGLContext glctx = eglCreateContext(d,cfg,EGL_NO_CONTEXT,NULL);
    if (!eglMakeCurrent(d,surface,surface,glctx)) return 3;
    fprintf(stderr,"GL: %s; %s\n",glGetString(GL_VERSION),glGetString(GL_RENDERER));

    mpv_handle *mpv = mpv_create();
    if (!mpv) return 3;
    if (mpv_set_option_string(mpv,"config","no") < 0 ||
        mpv_set_option_string(mpv,"vo","libmpv") < 0 ||
        mpv_set_option_string(mpv,"scale","bilinear") < 0 ||
        mpv_set_option_string(mpv,"dscale","bilinear") < 0 ||
        mpv_set_option_string(mpv,"cscale","bilinear") < 0 ||
        mpv_set_option_string(mpv,"sigmoid-upscaling","no") < 0 ||
        mpv_set_option_string(mpv,"linear-downscaling","no") < 0 ||
        mpv_set_option_string(mpv,"linear-upscaling","no") < 0 ||
        mpv_set_option_string(mpv,"ao","null") < 0 ||
        mpv_set_option_string(mpv,"hwdec","no") < 0 ||
        mpv_set_option_string(mpv,"vd-lavc-dr","no") < 0 ||
        mpv_set_option_string(mpv,"vd-lavc-threads","1") < 0 ||
        mpv_set_option_string(mpv,"load-scripts","no") < 0 ||
        mpv_set_option_string(mpv,"osc","no") < 0 ||
        mpv_set_option_string(mpv,"osd-level","0") < 0 ||
        mpv_set_option_string(mpv,"dither-depth","no") < 0 ||
        mpv_set_option_string(mpv,"loop-file","inf") < 0 ||
        mpv_initialize(mpv) < 0) return 3;
    mpv_opengl_init_params gl = {.get_proc_address=gl_proc};
    mpv_render_param init[]={{MPV_RENDER_PARAM_API_TYPE,MPV_RENDER_API_TYPE_OPENGL},
                             {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,&gl},{0}};
    mpv_render_context *r=NULL;
    if(mpv_render_context_create(&r,mpv,init) < 0) return 3;
    mpv_handle *weak=mpv_create_weak_client(mpv,NULL);
    if(!weak || mpv_request_log_messages(weak,"trace") < 0) return 3;
    if (mpv_set_property_string(mpv,"glsl-shaders",argv[2]) < 0) return 3;
    const char *load[]={"loadfile", argv[1],NULL};
    if(mpv_command_async(mpv,0,load) < 0) return 3;
    int flip=1;
    GLuint tfbo,tex;
    glGenTextures(1,&tex); glBindTexture(GL_TEXTURE_2D,tex);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,width,height,0,GL_RGBA,GL_UNSIGNED_BYTE,NULL);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
    glGenFramebuffers(1,&tfbo); glBindFramebuffer(GL_FRAMEBUFFER,tfbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,tex,0);
    if(glCheckFramebufferStatus(GL_FRAMEBUFFER)!=GL_FRAMEBUFFER_COMPLETE) return 3;
    glBindFramebuffer(GL_FRAMEBUFFER,0); glBindTexture(GL_TEXTURE_2D,0);
    mpv_opengl_fbo fbo={(int)tfbo,width,height,GL_RGBA8};
    mpv_render_param out[]={{MPV_RENDER_PARAM_OPENGL_FBO,&fbo},{MPV_RENDER_PARAM_FLIP_Y,&flip},{0}};
    // GL timers arrive asynchronously. A full-size software test needs a
    // longer deadline, not a fake oversized drawable or synthetic timings.
    const int goal=24;
    double end=now()+(width > 512 || height > 512 ? 100.0 : 25.0);
    // A render update can also be the initial black redraw or file loop/EOF,
    // not a decoded video frame. Capture two identical, non-flat frames of
    // this deterministic repeated still and keep those bytes; do not score
    // an arbitrary final FBO (which can be an unrelated clear).
    size_t bytes=(size_t)width*height*3;
    unsigned char *rgb=malloc(bytes), *scratch=malloc(bytes);
    int captures=0;
    if (!rgb || !scratch) return 3;
    int frames=0, failed=0;
    while(now()<end && frames<goal){
        if(mpv_render_context_update(r)&MPV_RENDER_UPDATE_FRAME) {
            if(mpv_render_context_render(r,out)<0) { failed=1; break; }
            mpv_render_context_report_swap(r);
            frames++;
            if (frames>=4 && captures<2) {
                GLint prev;
                glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING,&prev);
                glBindFramebuffer(GL_READ_FRAMEBUFFER,tfbo);
                glReadBuffer(GL_COLOR_ATTACHMENT0); glPixelStorei(GL_PACK_ALIGNMENT,1);
                glReadPixels(0,0,width,height,GL_RGB,GL_UNSIGNED_BYTE,scratch);
                glBindFramebuffer(GL_READ_FRAMEBUFFER,(GLuint)prev);
                glPixelStorei(GL_PACK_ALIGNMENT,4);
                unsigned char seen[256]={0};
                int levels=0;
                for(size_t i=0;i<bytes && levels<16;i++)
                    if(!seen[scratch[i]]){ seen[scratch[i]]=1; levels++; }
                if(levels>=16){
                    if(!captures) memcpy(rgb,scratch,bytes);
                    else if(memcmp(rgb,scratch,bytes)){ fprintf(stderr,"nonidentical fixture frames\n"); failed=1; }
                    captures++;
                }
            }
        }
        for(int n=0;n<8192;n++){
            mpv_event *ev=mpv_wait_event(weak,0);
            if(!ev || ev->event_id==MPV_EVENT_NONE) break;
            if(ev->event_id==MPV_EVENT_QUEUE_OVERFLOW) {failed=1;break;}
            if(ev->event_id!=MPV_EVENT_LOG_MESSAGE) continue;
            mpv_event_log_message *msg=ev->data;
            if(strcmp(msg->prefix,"libmpv_render")!=0) continue;
            if(msg->log_level<=MPV_LOG_LEVEL_ERROR) {
                failed=1;
                // The driver can dump hundreds of numbered source lines.
                if (strstr(msg->text, "error:")) fputs(msg->text,stderr);
            } else if(msg->log_level==MPV_LOG_LEVEL_TRACE && !strncmp(msg->text,"pass '",6)
                      && strstr(msg->text,"CuNNy-")) {
                fputs(msg->text,stdout);
            }
        }
        if(failed) break;
        usleep(3000);
    }
    if(captures!=2) { fprintf(stderr,"no stable decoded-frame readback\n"); failed=1; }
    if(!failed && frames==goal) {
        FILE *out_file=fopen(argv[5],"wb");
        if (!out_file) return 3;
        fprintf(out_file,"P6\n%d %d\n255\n",width,height);
        if(fwrite(rgb,1,bytes,out_file)!=bytes||fclose(out_file)) return 3;
    }
    free(rgb); free(scratch);
    int64_t sw=0, sh=0;
    if (mpv_get_property(mpv,"video-params/w",MPV_FORMAT_INT64,&sw)<0 ||
        mpv_get_property(mpv,"video-params/h",MPV_FORMAT_INT64,&sh)<0) failed=1;
    fprintf(stderr,"decoded=%lldx%lld, FBO=%dx%d, frames=%d, renderer_error=%d\n",
            (long long)sw,(long long)sh,width,height,frames,failed);
    mpv_destroy(weak); mpv_render_context_free(r); mpv_terminate_destroy(mpv);
    glDeleteFramebuffers(1,&tfbo); glDeleteTextures(1,&tex);
    eglMakeCurrent(d,EGL_NO_SURFACE,EGL_NO_SURFACE,EGL_NO_CONTEXT);
    eglDestroyContext(d,glctx); eglDestroySurface(d,surface); eglTerminate(d);
    return failed || frames!=goal;
}
