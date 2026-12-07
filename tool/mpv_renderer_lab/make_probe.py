#!/usr/bin/env python3
"""Generate the desktop embedded-GL probe from the existing offscreen probe."""
from pathlib import Path
import sys

repo = Path(__file__).resolve().parents[2]
src = (repo / 'tool/video_quality_bench/probe.c').read_text()


def once(a, b):
    global src
    if src.count(a) != 1:
        raise ValueError(f'Unexpected base probe: {a}')
    src = src.replace(a, b)


once('#define _DEFAULT_SOURCE\n', '#define _GNU_SOURCE\n')
once('#include <inttypes.h>', '#include <inttypes.h>\n#include <dlfcn.h>')
# The tested minimal libraries may be built without Lua. No user config is read.
once('{"load-scripts","no"},', '')
once('{"osc","no"},', '')
once(
    '        if (strcmp(m->prefix, "libmpv_render")) continue;',
    '''        if (strncmp(m->prefix, "libmpv_render", 13)) continue;
        if (strstr(m->text, "Using the ") || strstr(m->text, "Spent ")
            || strstr(m->text, "Restore-CNN") || strstr(m->text, "De-Ring")) {
            printf("renderer,%s,%s", m->prefix, m->text);
        }''',
)
once(
    '''    mpv_render_param init[] = {{MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
                               {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},{0}};
    mpv_render_context *r = NULL;
    CHECK(mpv_render_context_create(&r, p, init) >= 0);
    mpv_handle *log = mpv_create_weak_client(p, NULL);
    CHECK(log && mpv_request_log_messages(log, capture ? "trace" : "error") >= 0);
    CHECK(mpv_set_property_string(p, "glsl-shaders", argv[2]) >= 0);''',
    '''    const char *selected = getenv("AW_LAB_RENDERER");
    if (selected && !*selected) selected = NULL;
    const unsigned long api = mpv_client_api_version();
    if (selected && api < MPV_MAKE_VERSION(2, 7)) {
        fprintf(stderr, "Explicit renderer selection unsupported at client API %lu.%lu\\n",
                api >> 16, api & 0xfffful);
        return 3;
    }
    mpv_handle *log = mpv_create_weak_client(p, NULL);
    CHECK(log && mpv_request_log_messages(log, capture ? "trace" : "v") >= 0);
    CHECK(mpv_set_property_string(p, "glsl-shaders", argv[2]) >= 0);
    Dl_info lib;
    if (dladdr((void *)mpv_client_api_version, &lib))
        printf("library,%s\\n", lib.dli_fname);
    printf("client-api,%lu.%lu\\n", api >> 16, api & 0xfffful);
    mpv_render_param init[] = {
        {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
        {selected ? MPV_RENDER_PARAM_RENDERER : MPV_RENDER_PARAM_INVALID, (void *)selected},
        {0},
    };
    mpv_render_context *r = NULL;
    const int init_result = mpv_render_context_create(&r, p, init);
    if (init_result < 0) {
        (void)drain(log);
        fprintf(stderr, "Embedded renderer initialization: %s\\n", mpv_error_string(init_result));
        return 4;
    }''',
)
once('    int wanted=17;',
     '''    int wanted=17;
    const int require_capture = getenv("AW_LAB_CAPTURE_FRAMES") ?
        atoi(getenv("AW_LAB_CAPTURE_FRAMES")) : 4;
    CHECK(require_capture > 0 && require_capture <= wanted);''')
once('!(short_capture && stable) && ms', '!(short_capture && stable && frames >= require_capture) && ms')
once(
    '''    printf("decoded,%" PRId64''',
    '''    for (const char **key = (const char *[]){"mpv-version","ffmpeg-version","libplacebo-version",
            "current-vo","video-format","video-codec","video-params/pixelformat",
            "video-params/colormatrix","video-params/colorlevels","hwdec-current",
            "glsl-shaders", "vo-passes", NULL}; *key; key++) {
        char *value = mpv_get_property_string(p, *key);
        printf("property,%s,%s\\n", *key, value ? value : "(unavailable)");
        mpv_free(value);
    }
    printf("decoded,%" PRId64''',
)
Path(sys.argv[1]).write_text(src)
