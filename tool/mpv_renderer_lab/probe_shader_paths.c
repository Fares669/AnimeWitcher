// Test-only: check the libmpv option ABI without opening a renderer or a file.
#include <mpv/client.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
    const char *path[] = {"/test/A,phase.glsl", "/test/B:phase.glsl"};
    const char *request = "/test/A,phase.glsl:/test/B\\:phase.glsl";
    mpv_handle *mpv = mpv_create();
    if (!mpv)
        return 1;
    int passed = 0;
    if (mpv_set_option_string(mpv, "config", "no") < 0 ||
        mpv_initialize(mpv) < 0 ||
        mpv_set_property_string(mpv, "glsl-shaders", request) < 0)
        goto done;

    char *version = mpv_get_property_string(mpv, "mpv-version");
    char *serialized = mpv_get_property_string(mpv, "glsl-shaders");
    printf("%s string=%s\n", version ? version : "unknown version",
           serialized ? serialized : "(unavailable)");
    mpv_free(version);
    mpv_free(serialized);

    mpv_node node = {0};
    if (mpv_get_property(mpv, "glsl-shaders", MPV_FORMAT_NODE, &node) < 0)
        goto done;
    if (node.format == MPV_FORMAT_NODE_ARRAY && node.u.list &&
        node.u.list->num == 2) {
        passed = 1;
        for (int i = 0; i < 2; i++) {
            mpv_node item = node.u.list->values[i];
            if (item.format != MPV_FORMAT_STRING ||
                !item.u.string || strcmp(item.u.string, path[i]) != 0) {
                passed = 0;
                break;
            }
            printf("node[%d]=%s\n", i, item.u.string);
        }
    }
    mpv_free_node_contents(&node);
done:
    mpv_terminate_destroy(mpv);
    return !passed;
}
