#ifndef _CRT_SECURE_NO_WARNINGS
#define _CRT_SECURE_NO_WARNINGS
#endif

#include "image_decoder.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdint.h>
#include <limits.h>

#if defined(_WIN32) || defined(_WIN64)
#pragma comment(lib, "ole32.lib")
#endif

#ifdef __cplusplus
extern "C" {
#endif

// ============================================================================
// Portable helpers for unaligned little-endian reads (safe on ARM)
// ============================================================================

static inline int read_int32_le(const unsigned char* p) {
    return (int)((unsigned int)p[0] | ((unsigned int)p[1] << 8) |
                 ((unsigned int)p[2] << 16) | ((unsigned int)p[3] << 24));
}

static inline short read_int16_le(const unsigned char* p) {
    return (short)((unsigned short)p[0] | ((unsigned short)p[1] << 8));
}

// ============================================================================
// 1. Detection algorithm for white/black/transparent margins
// ============================================================================

static int classify_pixel(unsigned char r, unsigned char g, unsigned char b, unsigned char a) {
    if (a < 30) return 0;                             // Transparent
    if (r > 240 && g > 240 && b > 240) return 1;     // White
    if (r < 25 && g < 25 && b < 25) return 2;        // Black
    return 3;                                          // Other
}

struct MarginPixel {
    unsigned char red, green, blue, alpha;
};

// Only the exported decoder entry points need C linkage.
#ifdef __cplusplus
}
#endif

template <typename PixelAt>
static void find_margins(PixelAt&& pixel_at, int w, int h,
                         int* out_left, int* out_top, int* out_right, int* out_bottom) {
    // Sample 8 points: corners and edge midpoints.
    const int points[8][2] = {
        {0, 0}, {w - 1, 0}, {0, h - 1}, {w - 1, h - 1},
        {w / 2, 0}, {w / 2, h - 1}, {0, h / 2}, {w - 1, h / 2},
    };

    int counts[4] = {0, 0, 0, 0};
    for (const auto& xy : points) {
        const auto color = pixel_at(xy[0], xy[1]);
        counts[classify_pixel(color.red, color.green, color.blue, color.alpha)]++;
    }

    // Need majority (>= 5 out of 8) to confidently determine background type.
    int bg_type = 3;
    if (counts[0] >= 5) bg_type = 0;
    else if (counts[1] >= 5) bg_type = 1;
    else if (counts[2] >= 5) bg_type = 2;

    if (bg_type == 3) {
        *out_left = 0;
        *out_top = 0;
        *out_right = w;
        *out_bottom = h;
        return;
    }

    auto is_bg = [&](int x, int y) {
        const auto color = pixel_at(x, y);
        const auto r = color.red, g = color.green, b = color.blue, a = color.alpha;
        if (bg_type == 0) return a < 40;
        if (bg_type == 1) return (r > 235 && g > 235 && b > 235 && a > 100);
        if (bg_type == 2) return (r < 30 && g < 30 && b < 30 && a > 100);
        return false;
    };

    // We need only enough non-background pixels to accept a row or column.
    auto row_has_content = [&](int y) {
        int remaining = w / 100 + 2;
        for (int x = 0; x < w; x++) {
            if (!is_bg(x, y) && --remaining == 0) return true;
        }
        return false;
    };
    auto column_has_content = [&](int x) {
        int remaining = h / 100 + 2;
        for (int y = 0; y < h; y++) {
            if (!is_bg(x, y) && --remaining == 0) return true;
        }
        return false;
    };

    int top = 0, bottom = h, left = 0, right = w;
    for (int y = 0; y < h; y++) {
        if (!row_has_content(y)) continue;
        top = y;
        // This is a known matching row, and everything before it failed.
        // On a blank axis no reverse scan can yield a different answer.
        bottom = top + 1;
        for (int last = h - 1; last > top; last--) {
            if (row_has_content(last)) {
                bottom = last + 1;
                break;
            }
        }
        break;
    }
    for (int x = 0; x < w; x++) {
        if (!column_has_content(x)) continue;
        left = x;
        right = left + 1;
        for (int last = w - 1; last > left; last--) {
            if (column_has_content(last)) {
                right = last + 1;
                break;
            }
        }
        break;
    }

    if (right - left < w / 4 || bottom - top < h / 4) {
        *out_left = 0;
        *out_top = 0;
        *out_right = w;
        *out_bottom = h;
    } else {
        *out_left = left;
        *out_top = top;
        *out_right = right;
        *out_bottom = bottom;
    }
}

#ifdef __cplusplus
extern "C" {
#endif

static void find_margins_rgba(const unsigned char* pixels, int w, int h,
                              int* left, int* top, int* right, int* bottom) {
    find_margins([&](int x, int y) {
        const auto* p = pixels + ((size_t)y * w + x) * 4;
        return MarginPixel{p[0], p[1], p[2], p[3]};
    }, w, h, left, top, right, bottom);
}

// ============================================================================
// 2. Custom Regional BMP Decoder (Multiplatform)
// ============================================================================

struct BmpDecoderContext {
    FILE* file;
    int width;
    int height;
    int pixel_offset;
    bool is_top_down;
};

struct ImageHeaderProbe {
    unsigned char bytes[12];
    size_t length;
};

static BmpDecoderContext* init_bmp_decoder(const char* file_path, ImageHeaderProbe* probe) {
    FILE* f = fopen(file_path, "rb");
    if (!f) return NULL;

    unsigned char header[54];
    const size_t read = fread(header, 1, sizeof(header), f);
    if (probe) {
        probe->length = read < sizeof(probe->bytes) ? read : sizeof(probe->bytes);
        memcpy(probe->bytes, header, probe->length);
    }
    if (read != sizeof(header)) {
        fclose(f);
        return NULL;
    }

    if (header[0] != 'B' || header[1] != 'M') {
        fclose(f);
        return NULL;
    }

    // Use portable little-endian readers — avoids UB and ARM bus errors
    int width          = read_int32_le(&header[18]);
    int height         = read_int32_le(&header[22]);
    int pixel_offset   = read_int32_le(&header[10]);
    int bits_per_pixel = read_int16_le(&header[28]);

    if (bits_per_pixel != 32) {
        fclose(f);
        return NULL;
    }

    bool is_top_down = false;
    if (height < 0) {
        height = -height;
        is_top_down = true;
    }

    BmpDecoderContext* ctx = (BmpDecoderContext*)malloc(sizeof(BmpDecoderContext));
    if (!ctx) {
        fclose(f);
        return NULL;
    }
    ctx->file = f;
    ctx->width = width;
    ctx->height = height;
    ctx->pixel_offset = pixel_offset;
    ctx->is_top_down = is_top_down;

    return ctx;
}

static bool decode_bmp_region(BmpDecoderContext* ctx, int left, int top, int right, int bottom, int sample_size, unsigned char* out_rgba_buffer) {
    if (!ctx || !ctx->file || !out_rgba_buffer) return false;

    int dest_width  = (right - left) / sample_size;
    int dest_height = (bottom - top) / sample_size;
    if (dest_width <= 0 || dest_height <= 0) return false;

    int row_stride = ctx->width * 4;

    // Full-width unscaled pixels arrive in file order. Reuse a limited
    // input block and write the converted display rows once; reversing
    // the destination order handles a bottom-up BMP without random I/O.
    if (sample_size == 1 && left == 0 && right == ctx->width &&
        row_stride > 0 && dest_height >= 32 && ctx->pixel_offset >= 0) {
        const int row = ctx->is_top_down ? top : ctx->height - bottom;
        const int last = row + dest_height - 1;
        const size_t stride = (size_t)row_stride;
        int batch = 32768 / row_stride;
        if (batch > dest_height) batch = dest_height;
        if (batch >= 2 && row >= 0 &&
            last <= (LONG_MAX - ctx->pixel_offset) / row_stride &&
            (size_t)dest_height <= SIZE_MAX / stride) {
            if (ctx->is_top_down) {
                // The destination already owns these contiguous display rows.
                // Read each bounded batch directly there and exchange B/R in
                // place; green and alpha need no second store.
                const long offset = (long)ctx->pixel_offset + (long)row * row_stride;
                if (fseek(ctx->file, offset, SEEK_SET) != 0) return false;
                for (int consumed = 0; consumed < dest_height;) {
                    int take = dest_height - consumed;
                    if (take > batch) take = batch;
                    auto* dst = out_rgba_buffer + (size_t)consumed * stride;
                    if (fread(dst, stride, take, ctx->file) != (size_t)take) return false;
                    const size_t bytes = stride * (size_t)take;
                    for (size_t x = 0; x < bytes; x += 4) {
                        const unsigned char blue = dst[x];
                        dst[x] = dst[x + 2];
                        dst[x + 2] = blue;
                    }
                    consumed += take;
                }
                return true;
            }
            auto* input = (unsigned char*)malloc(stride * batch);
            if (input) {
                const long offset = (long)ctx->pixel_offset + (long)row * row_stride;
                bool ok = fseek(ctx->file, offset, SEEK_SET) == 0;
                for (int consumed = 0; ok && consumed < dest_height;) {
                    int take = dest_height - consumed;
                    if (take > batch) take = batch;
                    ok = fread(input, stride, take, ctx->file) == (size_t)take;
                    if (!ok) break;
                    for (int local = 0; local < take; local++) {
                        const int y = consumed + local;
                        const int target = ctx->is_top_down ? y : (dest_height - 1 - y);
                        const auto* src = input + (size_t)local * stride;
                        auto* dst = out_rgba_buffer + (size_t)target * stride;
                        for (size_t x = 0; x < stride; x += 4) {
                            dst[x] = src[x + 2];
                            dst[x + 1] = src[x + 1];
                            dst[x + 2] = src[x];
                            dst[x + 3] = src[x + 3];
                        }
                    }
                    consumed += take;
                }
                free(input);
                return ok;
            }
        }
    }

    // Allocate a single row buffer — one fseek + fread per row instead of per pixel.
    // This reduces syscall overhead from O(w*h) to O(h), giving 10-100× speedup.
    unsigned char* row_buf = (unsigned char*)malloc(row_stride);
    if (!row_buf) return false;

    for (int dy = 0; dy < dest_height; dy++) {
        int sy = top + dy * sample_size;
        int file_y = ctx->is_top_down ? sy : (ctx->height - 1 - sy);
        long row_offset = (long)ctx->pixel_offset + (long)file_y * row_stride;

        if (fseek(ctx->file, row_offset, SEEK_SET) != 0) {
            free(row_buf);
            return false;
        }
        if ((int)fread(row_buf, 1, row_stride, ctx->file) != row_stride) {
            free(row_buf);
            return false;
        }

        unsigned char* dest_row = out_rgba_buffer + dy * dest_width * 4;
        for (int dx = 0; dx < dest_width; dx++) {
            int sx = left + dx * sample_size;
            const unsigned char* bgra = row_buf + sx * 4;
            dest_row[dx * 4]     = bgra[2]; // R
            dest_row[dx * 4 + 1] = bgra[1]; // G
            dest_row[dx * 4 + 2] = bgra[0]; // B
            dest_row[dx * 4 + 3] = bgra[3]; // A
        }
    }

    free(row_buf);
    return true;
}

static void free_bmp_decoder(BmpDecoderContext* ctx) {
    if (ctx) {
        if (ctx->file) fclose(ctx->file);
        free(ctx);
    }
}

// ============================================================================
// 3. Definition of the unified context and decoder selector
// ============================================================================

enum DecoderType {
    TYPE_BMP,
    TYPE_NATIVE
};

#ifdef _WIN32
#include <windows.h>
#include <wincodec.h>
struct WinNativeContext {
    IWICImagingFactory* factory;
    IWICBitmapDecoder* decoder;
    IWICBitmapFrameDecode* frame;
};
#endif

#ifdef __APPLE__
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#endif

#ifdef __ANDROID__
typedef struct AImageDecoder AImageDecoder;
#endif

#if !defined(__APPLE__) && !defined(__ANDROID__) && !defined(_WIN32)
typedef struct _GdkPixbuf GdkPixbuf;
struct LinuxPixels {
    unsigned char* owned_rgba;  // Non-GTK codec owns a malloc'd RGBA buffer.
    GdkPixbuf* pixbuf;           // Otherwise the pixbuf owns the borrowed bytes.
    const unsigned char* bytes;
    size_t row_stride;
    int channels;
};
#endif

struct ImageDecoderContext {
    DecoderType type;
    int width;
    int height;
    int crop_left;
    int crop_top;
    int crop_width;
    int crop_height;
    union {
        BmpDecoderContext* bmp_ctx;
        #ifdef __APPLE__
        struct {
            CGImageSourceRef source;  // Source stream (for metadata/crop detection)
            CGImageRef cached_image;  // Decoded full image, cached across tile calls
        } apple_ctx;
        #endif
        #ifdef __ANDROID__
        struct {
            unsigned char* file_bytes;      // Raw image bytes loaded once into RAM
            size_t file_size;
            AImageDecoder* cached_decoder;  // Reusable decoder — avoids per-tile recreate
            unsigned char* full_rgba;       // Full pre-decoded RGBA for O(1) tile extraction
        } android_mem;
        #endif
        #ifdef _WIN32
        WinNativeContext win_ctx;
        #endif
        #if !defined(__APPLE__) && !defined(__ANDROID__) && !defined(_WIN32)
        LinuxPixels linux_ctx;
        #endif
    };
};

// All platform selectors try the same BMP fast path before their native codecs.
static ImageDecoderContext* try_bmp_decoder(const char* file_path, bool crop_borders, int* out_width, int* out_height,
                                            ImageHeaderProbe* probe = nullptr) {
    BmpDecoderContext* bmp = init_bmp_decoder(file_path, probe);
    if (!bmp) return NULL;

    ImageDecoderContext* ctx = (ImageDecoderContext*)malloc(sizeof(ImageDecoderContext));
    if (!ctx) {
        free_bmp_decoder(bmp);
        return NULL;
    }
    ctx->type = TYPE_BMP;
    ctx->bmp_ctx = bmp;
    ctx->width = ctx->crop_width = bmp->width;
    ctx->height = ctx->crop_height = bmp->height;
    ctx->crop_left = ctx->crop_top = 0;

    const int sample = 16;
    const int dest_w = ctx->width / sample;
    const int dest_h = ctx->height / sample;
    if (crop_borders && dest_w > 0 && dest_h > 0) {
        unsigned char* temp_buf = (unsigned char*)malloc((size_t)dest_w * dest_h * 4);
        if (temp_buf) {
            if (decode_bmp_region(bmp, 0, 0, ctx->width, ctx->height, sample, temp_buf)) {
                int left, top, right, bottom;
                find_margins_rgba(temp_buf, dest_w, dest_h, &left, &top, &right, &bottom);
                ctx->crop_left = left * sample;
                ctx->crop_top = top * sample;
                ctx->crop_width = (right - left) * sample;
                ctx->crop_height = (bottom - top) * sample;
            }
            free(temp_buf);
        }
    }
    *out_width = ctx->crop_width;
    *out_height = ctx->crop_height;
    return ctx;
}

// ============================================================================
// APPLE Implementation (macOS / iOS)
// ============================================================================
#ifdef __APPLE__

static void perform_apple_autocrop(ImageDecoderContext* ctx) {
    int w = ctx->width;
    int h = ctx->height;

    CFTypeRef keys[3] = { kCGImageSourceCreateThumbnailFromImageAlways, kCGImageSourceThumbnailMaxPixelSize, kCGImageSourceCreateThumbnailWithTransform };
    int max_size = 256;
    CFNumberRef max_size_num = CFNumberCreate(NULL, kCFNumberIntType, &max_size);
    CFTypeRef values[3] = { kCFBooleanTrue, max_size_num, kCFBooleanTrue };
    CFDictionaryRef options = CFDictionaryCreate(NULL, keys, values, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(max_size_num);

    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(ctx->apple_ctx.source, 0, options);
    CFRelease(options);

    if (!thumb) {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    int thumb_w = (int)CGImageGetWidth(thumb);
    int thumb_h = (int)CGImageGetHeight(thumb);

    unsigned char* temp_buf = (unsigned char*)malloc(thumb_w * thumb_h * 4);
    if (!temp_buf) {
        CGImageRelease(thumb);
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    CGColorSpaceRef color_space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        temp_buf,
        thumb_w,
        thumb_h,
        8,
        thumb_w * 4,
        color_space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
    );
    CGColorSpaceRelease(color_space);

    if (context) {
        CGRect rect = CGRectMake(0, 0, thumb_w, thumb_h);
        CGContextDrawImage(context, rect, thumb);
        CGContextRelease(context);

        int left = 0, top = 0, right = thumb_w, bottom = thumb_h;
        find_margins_rgba(temp_buf, thumb_w, thumb_h, &left, &top, &right, &bottom);

        ctx->crop_left   = (left * w) / thumb_w;
        ctx->crop_top    = (top * h) / thumb_h;
        ctx->crop_width  = ((right - left) * w) / thumb_w;
        ctx->crop_height = ((bottom - top) * h) / thumb_h;
    } else {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
    }

    free(temp_buf);
    CGImageRelease(thumb);
}

ImageDecoderContext* init_decoder(const char* file_path, bool crop_borders, int* out_width, int* out_height) {
    if (auto* bmp = try_bmp_decoder(file_path, crop_borders, out_width, out_height)) return bmp;

    CFStringRef path_str = CFStringCreateWithCString(NULL, file_path, kCFStringEncodingUTF8);
    if (!path_str) return NULL;
    
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, path_str, kCFURLPOSIXPathStyle, false);
    CFRelease(path_str);
    if (!url) return NULL;
    
    CGImageSourceRef source = CGImageSourceCreateWithURL(url, NULL);
    CFRelease(url);
    if (!source) return NULL;
    
    CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
    if (!properties) {
        CFRelease(source);
        return NULL;
    }
    
    int w = 0, h = 0;
    CFNumberRef width_num = (CFNumberRef)CFDictionaryGetValue(properties, kCGImagePropertyPixelWidth);
    CFNumberRef height_num = (CFNumberRef)CFDictionaryGetValue(properties, kCGImagePropertyPixelHeight);
    if (width_num) CFNumberGetValue(width_num, kCFNumberIntType, &w);
    if (height_num) CFNumberGetValue(height_num, kCFNumberIntType, &h);
    CFRelease(properties);

    // Decode the full image once and cache it — avoids re-decoding on every tile call.
    // kCGImageSourceShouldCacheImmediately ensures immediate decode into memory.
    CFStringRef cache_key = kCGImageSourceShouldCacheImmediately;
    CFDictionaryRef decode_opts = CFDictionaryCreate(NULL,
        (const void**)&cache_key, (const void*[]){ kCFBooleanTrue },
        1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CGImageRef cached_image = CGImageSourceCreateImageAtIndex(source, 0, decode_opts);
    CFRelease(decode_opts);
    if (!cached_image) {
        CFRelease(source);
        return NULL;
    }
    
    ImageDecoderContext* ctx = (ImageDecoderContext*)malloc(sizeof(ImageDecoderContext));
    ctx->type = TYPE_NATIVE;
    ctx->width = w;
    ctx->height = h;
    ctx->apple_ctx.source = source;
    ctx->apple_ctx.cached_image = cached_image;
    
    if (crop_borders) {
        perform_apple_autocrop(ctx);
    } else {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
    }

    *out_width = ctx->crop_width;
    *out_height = ctx->crop_height;
    return ctx;
}

bool decode_region(ImageDecoderContext* ctx, int left, int top, int right, int bottom, int sample_size, unsigned char* out_rgba_buffer) {
    if (!ctx || !out_rgba_buffer) return false;

    // Translate coordinates from cropped space to base space
    int raw_left   = left  + ctx->crop_left;
    int raw_top    = top   + ctx->crop_top;
    int raw_right  = right + ctx->crop_left;
    int raw_bottom = bottom + ctx->crop_top;

    if (ctx->type == TYPE_BMP) {
        return decode_bmp_region(ctx->bmp_ctx, raw_left, raw_top, raw_right, raw_bottom, sample_size, out_rgba_buffer);
    }

    // Reuse the cached CGImageRef — no full re-decode per tile.
    CGImageRef full_image = ctx->apple_ctx.cached_image;
    if (!full_image) return false;
    
    CGRect crop_rect = CGRectMake(raw_left, raw_top, raw_right - raw_left, raw_bottom - raw_top);
    CGImageRef cropped_image = CGImageCreateWithImageInRect(full_image, crop_rect);
    if (!cropped_image) return false;
    
    int dest_width  = (raw_right - raw_left) / sample_size;
    int dest_height = (raw_bottom - raw_top) / sample_size;
    if (dest_width <= 0 || dest_height <= 0) {
        CGImageRelease(cropped_image);
        return false;
    }
    
    CGColorSpaceRef color_space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        out_rgba_buffer,
        dest_width,
        dest_height,
        8,
        dest_width * 4,
        color_space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
    );
    CGColorSpaceRelease(color_space);
    if (!context) {
        CGImageRelease(cropped_image);
        return false;
    }
    
    CGRect dest_rect = CGRectMake(0, 0, dest_width, dest_height);
    CGContextDrawImage(context, dest_rect, cropped_image);
    CGContextRelease(context);
    CGImageRelease(cropped_image);
    
    return true;
}

void free_decoder(ImageDecoderContext* ctx) {
    if (ctx) {
        if (ctx->type == TYPE_BMP) {
            free_bmp_decoder(ctx->bmp_ctx);
        } else {
            if (ctx->apple_ctx.cached_image) CGImageRelease(ctx->apple_ctx.cached_image);
            if (ctx->apple_ctx.source)       CFRelease(ctx->apple_ctx.source);
        }
        free(ctx);
    }
}

#endif

// ============================================================================
// ANDROID Implementation (Dynamic NDK Loading)
// ============================================================================
#ifdef __ANDROID__
#include <android/rect.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>

typedef struct AImageDecoder AImageDecoder;
typedef struct AImageDecoderHeaderInfo AImageDecoderHeaderInfo;

typedef int (*fn_AImageDecoder_createFromFd)(int, AImageDecoder**);
typedef int (*fn_AImageDecoder_createFromBuffer)(const void*, size_t, AImageDecoder**);
typedef const AImageDecoderHeaderInfo* (*fn_AImageDecoder_getHeaderInfo)(const AImageDecoder*);
typedef int32_t (*fn_AImageDecoderHeaderInfo_getWidth)(const AImageDecoderHeaderInfo*);
typedef int32_t (*fn_AImageDecoderHeaderInfo_getHeight)(const AImageDecoderHeaderInfo*);
typedef void (*fn_AImageDecoder_delete)(AImageDecoder*);
typedef int (*fn_AImageDecoder_setCrop)(AImageDecoder*, ARect);
typedef int (*fn_AImageDecoder_setTargetSize)(AImageDecoder*, int32_t, int32_t);
typedef int (*fn_AImageDecoder_setAndroidBitmapFormat)(AImageDecoder*, int32_t);
typedef int (*fn_AImageDecoder_decodeImage)(AImageDecoder*, void*, size_t, size_t);

static fn_AImageDecoder_createFromFd pAImageDecoder_createFromFd = NULL;
static fn_AImageDecoder_createFromBuffer pAImageDecoder_createFromBuffer = NULL;
static fn_AImageDecoder_getHeaderInfo pAImageDecoder_getHeaderInfo = NULL;
static fn_AImageDecoderHeaderInfo_getWidth pAImageDecoderHeaderInfo_getWidth = NULL;
static fn_AImageDecoderHeaderInfo_getHeight pAImageDecoderHeaderInfo_getHeight = NULL;
static fn_AImageDecoder_delete pAImageDecoder_delete = NULL;
static fn_AImageDecoder_setCrop pAImageDecoder_setCrop = NULL;
static fn_AImageDecoder_setTargetSize pAImageDecoder_setTargetSize = NULL;
static fn_AImageDecoder_setAndroidBitmapFormat pAImageDecoder_setAndroidBitmapFormat = NULL;
static fn_AImageDecoder_decodeImage pAImageDecoder_decodeImage = NULL;

static bool load_imagedecoder_symbols() {
    static bool resolved = false;
    static bool available = false;
    if (resolved) return available;

    void* handle = dlopen("libjnigraphics.so", RTLD_NOW | RTLD_GLOBAL);
    if (!handle) {
        resolved = true;
        available = false;
        return false;
    }

    pAImageDecoder_createFromFd = (fn_AImageDecoder_createFromFd)dlsym(handle, "AImageDecoder_createFromFd");
    pAImageDecoder_createFromBuffer = (fn_AImageDecoder_createFromBuffer)dlsym(handle, "AImageDecoder_createFromBuffer");
    pAImageDecoder_getHeaderInfo = (fn_AImageDecoder_getHeaderInfo)dlsym(handle, "AImageDecoder_getHeaderInfo");
    pAImageDecoderHeaderInfo_getWidth = (fn_AImageDecoderHeaderInfo_getWidth)dlsym(handle, "AImageDecoderHeaderInfo_getWidth");
    pAImageDecoderHeaderInfo_getHeight = (fn_AImageDecoderHeaderInfo_getHeight)dlsym(handle, "AImageDecoderHeaderInfo_getHeight");
    pAImageDecoder_delete = (fn_AImageDecoder_delete)dlsym(handle, "AImageDecoder_delete");
    pAImageDecoder_setCrop = (fn_AImageDecoder_setCrop)dlsym(handle, "AImageDecoder_setCrop");
    pAImageDecoder_setTargetSize = (fn_AImageDecoder_setTargetSize)dlsym(handle, "AImageDecoder_setTargetSize");
    pAImageDecoder_setAndroidBitmapFormat = (fn_AImageDecoder_setAndroidBitmapFormat)dlsym(handle, "AImageDecoder_setAndroidBitmapFormat");
    pAImageDecoder_decodeImage = (fn_AImageDecoder_decodeImage)dlsym(handle, "AImageDecoder_decodeImage");

    available = (pAImageDecoder_createFromFd && pAImageDecoder_createFromBuffer && pAImageDecoder_getHeaderInfo &&
                 pAImageDecoderHeaderInfo_getWidth && pAImageDecoderHeaderInfo_getHeight &&
                 pAImageDecoder_delete && pAImageDecoder_setCrop &&
                 pAImageDecoder_setTargetSize && pAImageDecoder_setAndroidBitmapFormat &&
                 pAImageDecoder_decodeImage);
    resolved = true;
    return available;
}

static void perform_android_autocrop(ImageDecoderContext* ctx) {
    int w = ctx->width;
    int h = ctx->height;

    if (!ctx->android_mem.file_bytes || !load_imagedecoder_symbols()) {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    AImageDecoder* decoder = NULL;
    int result = pAImageDecoder_createFromBuffer(ctx->android_mem.file_bytes, ctx->android_mem.file_size, &decoder);
    if (result != 0 || !decoder) {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    int thumb_w = 256;
    int thumb_h = (h * thumb_w) / w;
    if (thumb_h <= 0) thumb_h = 1;

    result = pAImageDecoder_setTargetSize(decoder, thumb_w, thumb_h);
    if (result != 0) {
        pAImageDecoder_delete(decoder);
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    pAImageDecoder_setAndroidBitmapFormat(decoder, 1);

    unsigned char* temp_buf = (unsigned char*)malloc(thumb_w * thumb_h * 4);
    if (!temp_buf) {
        pAImageDecoder_delete(decoder);
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    size_t stride = thumb_w * 4;
    size_t buffer_size = stride * thumb_h;
    result = pAImageDecoder_decodeImage(decoder, temp_buf, stride, buffer_size);

    if (result == 0) {
        int left = 0, top = 0, right = thumb_w, bottom = thumb_h;
        find_margins_rgba(temp_buf, thumb_w, thumb_h, &left, &top, &right, &bottom);

        ctx->crop_left = (left * w) / thumb_w;
        ctx->crop_top = (top * h) / thumb_h;
        ctx->crop_width = ((right - left) * w) / thumb_w;
        ctx->crop_height = ((bottom - top) * h) / thumb_h;
    } else {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
    }

    free(temp_buf);
    pAImageDecoder_delete(decoder);
}

ImageDecoderContext* init_decoder(const char* file_path, bool crop_borders, int* out_width, int* out_height) {
    if (auto* bmp = try_bmp_decoder(file_path, crop_borders, out_width, out_height)) return bmp;

    if (!load_imagedecoder_symbols()) {
        return NULL;
    }

    FILE* f = fopen(file_path, "rb");
    if (!f) return NULL;

    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);

    unsigned char* file_bytes = (unsigned char*)malloc(size);
    if (!file_bytes) {
        fclose(f);
        return NULL;
    }

    size_t read_bytes = fread(file_bytes, 1, size, f);
    fclose(f);
    if (read_bytes < size) {
        free(file_bytes);
        return NULL;
    }

    AImageDecoder* decoder = NULL;
    int result = pAImageDecoder_createFromBuffer(file_bytes, size, &decoder);
    if (result != 0 || !decoder) {
        free(file_bytes);
        return NULL;
    }

    const AImageDecoderHeaderInfo* info = pAImageDecoder_getHeaderInfo(decoder);
    int32_t w = pAImageDecoderHeaderInfo_getWidth(info);
    int32_t h = pAImageDecoderHeaderInfo_getHeight(info);

    ImageDecoderContext* ctx = (ImageDecoderContext*)malloc(sizeof(ImageDecoderContext));
    if (!ctx) {
        pAImageDecoder_delete(decoder);
        free(file_bytes);
        return NULL;
    }
    ctx->type = TYPE_NATIVE;
    ctx->width = w;
    ctx->height = h;
    ctx->android_mem.file_bytes = file_bytes;
    ctx->android_mem.file_size = size;
    // A dimensions-only request should not allocate a full-size RGBA image.
    // Keep the metadata decoder (and its borrowed input) for the first tile.
    ctx->android_mem.cached_decoder = decoder;
    ctx->android_mem.full_rgba = NULL;

    if (crop_borders) {
        perform_android_autocrop(ctx);
    } else {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
    }

    *out_width = ctx->crop_width;
    *out_height = ctx->crop_height;
    return ctx;
}

static void prepare_android_full_pixels(ImageDecoderContext* ctx) {
    auto* decoder = ctx->android_mem.cached_decoder;
    if (!decoder) return; // the cache already attempted a full decode

    pAImageDecoder_setAndroidBitmapFormat(decoder, 1); // ANDROID_BITMAP_FORMAT_RGBA_8888
    const size_t stride = (size_t)ctx->width * 4;
    const size_t length = stride * (size_t)ctx->height;
    auto* pixels = (unsigned char*)malloc(length);
    if (pixels && pAImageDecoder_decodeImage(decoder, pixels, stride, length) != 0) {
        free(pixels);
        pixels = NULL;
    }

    // Only the fallback needs the compressed buffer once the first
    // full-pixel attempt has ended. The decoder borrows it until deletion.
    pAImageDecoder_delete(decoder);
    ctx->android_mem.cached_decoder = NULL;
    ctx->android_mem.full_rgba = pixels;
    if (pixels) {
        free(ctx->android_mem.file_bytes);
        ctx->android_mem.file_bytes = NULL;
        ctx->android_mem.file_size = 0;
    }
}

bool decode_region(ImageDecoderContext* ctx, int left, int top, int right, int bottom, int sample_size, unsigned char* out_rgba_buffer) {
    if (!ctx || !out_rgba_buffer) return false;

    int raw_left   = left  + ctx->crop_left;
    int raw_top    = top   + ctx->crop_top;
    int raw_right  = right + ctx->crop_left;
    int raw_bottom = bottom + ctx->crop_top;

    if (ctx->type == TYPE_BMP) {
        return decode_bmp_region(ctx->bmp_ctx, raw_left, raw_top, raw_right, raw_bottom, sample_size, out_rgba_buffer);
    }

    int dest_width  = (raw_right  - raw_left) / sample_size;
    int dest_height = (raw_bottom - raw_top)  / sample_size;
    if (dest_width <= 0 || dest_height <= 0) return false;

    prepare_android_full_pixels(ctx);

    // Fast path: copy from pre-decoded RGBA buffer (no decompression)
    if (ctx->android_mem.full_rgba) {
        int src_w = ctx->width;
        // With a full-width 1:1 tile all requested rows are contiguous.
        // Small spans, cropped widths and sampled tiles keep the row/pixel path.
        if (sample_size == 1 && dest_height >= 256 && raw_left == 0 &&
            raw_right == src_w && raw_top >= 0 && raw_bottom <= ctx->height) {
            const size_t stride = (size_t)src_w * 4;
            memcpy(out_rgba_buffer, ctx->android_mem.full_rgba + (size_t)raw_top * stride,
                   stride * (size_t)dest_height);
            return true;
        }
        for (int dy = 0; dy < dest_height; dy++) {
            int sy = raw_top + dy * sample_size;
            const unsigned char* src_row = ctx->android_mem.full_rgba + (size_t)sy * src_w * 4;
            unsigned char* dst_row = out_rgba_buffer + (size_t)dy * dest_width * 4;
            if (sample_size == 1) {
                // Optimized: single memcpy for contiguous row slice
                memcpy(dst_row, src_row + raw_left * 4, (size_t)dest_width * 4);
            } else {
                for (int dx = 0; dx < dest_width; dx++) {
                    int sx = raw_left + dx * sample_size;
                    memcpy(dst_row + dx * 4, src_row + sx * 4, 4);
                }
            }
        }
        return true;
    }

    // Fallback: use AImageDecoder (if pre-decode failed)
    if (!ctx->android_mem.file_bytes || !load_imagedecoder_symbols()) return false;
    AImageDecoder* decoder = ctx->android_mem.cached_decoder;
    bool owns_decoder = false;
    if (!decoder) {
        int cr = pAImageDecoder_createFromBuffer(
            ctx->android_mem.file_bytes, ctx->android_mem.file_size, &decoder);
        if (cr != 0 || !decoder) return false;
        owns_decoder = true;
    }

    int total_dest_width  = ctx->width  / sample_size;
    int total_dest_height = ctx->height / sample_size;

    int result = pAImageDecoder_setTargetSize(decoder, total_dest_width, total_dest_height);
    if (result != 0) {
        if (owns_decoder) pAImageDecoder_delete(decoder);
        return false;
    }

    int scaled_left   = raw_left   / sample_size;
    int scaled_top    = raw_top    / sample_size;
    int scaled_right  = scaled_left + dest_width;
    int scaled_bottom = scaled_top  + dest_height;

    ARect crop_rect = { scaled_left, scaled_top, scaled_right, scaled_bottom };
    result = pAImageDecoder_setCrop(decoder, crop_rect);
    if (result != 0) {
        if (owns_decoder) pAImageDecoder_delete(decoder);
        return false;
    }

    pAImageDecoder_setAndroidBitmapFormat(decoder, 1); // ANDROID_BITMAP_FORMAT_RGBA_8888

    size_t stride      = (size_t)dest_width * 4;
    size_t buffer_size = stride * (size_t)dest_height;
    result = pAImageDecoder_decodeImage(decoder, out_rgba_buffer, stride, buffer_size);

    if (owns_decoder) pAImageDecoder_delete(decoder);
    return result == 0;
}

void free_decoder(ImageDecoderContext* ctx) {
    if (ctx) {
        if (ctx->type == TYPE_BMP) {
            free_bmp_decoder(ctx->bmp_ctx);
        } else {
            if (ctx->android_mem.cached_decoder) {
                pAImageDecoder_delete(ctx->android_mem.cached_decoder);
                ctx->android_mem.cached_decoder = NULL;
            }
            if (ctx->android_mem.full_rgba) {
                free(ctx->android_mem.full_rgba);
            }
            if (ctx->android_mem.file_bytes) {
                free(ctx->android_mem.file_bytes);
            }
        }
        free(ctx);
    }
}

#endif

// ============================================================================
// WINDOWS Implementation (WIC - Windows Imaging Component)
// ============================================================================
#ifdef _WIN32

static void perform_win_autocrop(ImageDecoderContext* ctx) {
    int w = ctx->width;
    int h = ctx->height;

    int thumb_w = 256;
    int thumb_h = (h * thumb_w) / w;
    if (thumb_h <= 0) thumb_h = 1;

    IWICBitmapScaler* scaler = NULL;
    HRESULT hr = ctx->win_ctx.factory->CreateBitmapScaler(&scaler);
    if (FAILED(hr)) {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    hr = scaler->Initialize(ctx->win_ctx.frame, thumb_w, thumb_h, WICBitmapInterpolationModeLinear);
    if (FAILED(hr)) {
        scaler->Release();
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    IWICFormatConverter* converter = NULL;
    hr = ctx->win_ctx.factory->CreateFormatConverter(&converter);
    if (FAILED(hr)) {
        scaler->Release();
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    hr = converter->Initialize(
        scaler,
        GUID_WICPixelFormat32bppRGBA,
        WICBitmapDitherTypeNone,
        NULL,
        0.0f,
        WICBitmapPaletteTypeCustom
    );
    scaler->Release();
    if (FAILED(hr)) {
        converter->Release();
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    unsigned char* temp_buf = (unsigned char*)malloc(thumb_w * thumb_h * 4);
    if (!temp_buf) {
        converter->Release();
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
        return;
    }

    hr = converter->CopyPixels(
        NULL,
        thumb_w * 4,
        thumb_w * thumb_h * 4,
        temp_buf
    );
    converter->Release();

    if (SUCCEEDED(hr)) {
        int left = 0, top = 0, right = thumb_w, bottom = thumb_h;
        find_margins_rgba(temp_buf, thumb_w, thumb_h, &left, &top, &right, &bottom);

        ctx->crop_left = (left * w) / thumb_w;
        ctx->crop_top = (top * h) / thumb_h;
        ctx->crop_width = ((right - left) * w) / thumb_w;
        ctx->crop_height = ((bottom - top) * h) / thumb_h;
    } else {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = w;
        ctx->crop_height = h;
    }

    free(temp_buf);
}

ImageDecoderContext* init_decoder(const char* file_path, bool crop_borders, int* out_width, int* out_height) {
    if (auto* bmp = try_bmp_decoder(file_path, crop_borders, out_width, out_height)) return bmp;

    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) {
        return NULL;
    }

    IWICImagingFactory* factory = NULL;
    hr = CoCreateInstance(
        CLSID_WICImagingFactory,
        NULL,
        CLSCTX_INPROC_SERVER,
        IID_PPV_ARGS(&factory)
    );
    if (FAILED(hr) || !factory) {
        return NULL;
    }

    int wlen = MultiByteToWideChar(CP_UTF8, 0, file_path, -1, NULL, 0);
    if (wlen <= 0) {
        factory->Release();
        return NULL;
    }
    wchar_t* wpath = (wchar_t*)malloc(wlen * sizeof(wchar_t));
    MultiByteToWideChar(CP_UTF8, 0, file_path, -1, wpath, wlen);

    IWICBitmapDecoder* decoder = NULL;
    hr = factory->CreateDecoderFromFilename(
        wpath,
        NULL,
        GENERIC_READ,
        WICDecodeMetadataCacheOnDemand,
        &decoder
    );
    free(wpath);
    if (FAILED(hr) || !decoder) {
        factory->Release();
        return NULL;
    }

    IWICBitmapFrameDecode* frame = NULL;
    hr = decoder->GetFrame(0, &frame);
    if (FAILED(hr) || !frame) {
        decoder->Release();
        factory->Release();
        return NULL;
    }

    UINT w = 0, h = 0;
    frame->GetSize(&w, &h);

    ImageDecoderContext* ctx = (ImageDecoderContext*)malloc(sizeof(ImageDecoderContext));
    ctx->type = TYPE_NATIVE;
    ctx->width = (int)w;
    ctx->height = (int)h;
    ctx->win_ctx.factory = factory;
    ctx->win_ctx.decoder = decoder;
    ctx->win_ctx.frame = frame;

    if (crop_borders) {
        perform_win_autocrop(ctx);
    } else {
        ctx->crop_left = 0;
        ctx->crop_top = 0;
        ctx->crop_width = ctx->width;
        ctx->crop_height = ctx->height;
    }

    *out_width = ctx->crop_width;
    *out_height = ctx->crop_height;
    return ctx;
}

bool decode_region(ImageDecoderContext* ctx, int left, int top, int right, int bottom, int sample_size, unsigned char* out_rgba_buffer) {
    if (!ctx || !out_rgba_buffer) return false;

    int raw_left = left + ctx->crop_left;
    int raw_top = top + ctx->crop_top;
    int raw_right = right + ctx->crop_left;
    int raw_bottom = bottom + ctx->crop_top;

    if (ctx->type == TYPE_BMP) {
        return decode_bmp_region(ctx->bmp_ctx, raw_left, raw_top, raw_right, raw_bottom, sample_size, out_rgba_buffer);
    }

    IWICBitmapClipper* clipper = NULL;
    HRESULT hr = ctx->win_ctx.factory->CreateBitmapClipper(&clipper);
    if (FAILED(hr)) return false;

    WICRect rect = { raw_left, raw_top, raw_right - raw_left, raw_bottom - raw_top };
    hr = clipper->Initialize(ctx->win_ctx.frame, &rect);
    if (FAILED(hr)) {
        clipper->Release();
        return false;
    }

    int dest_width = (raw_right - raw_left) / sample_size;
    int dest_height = (raw_bottom - raw_top) / sample_size;

    IWICBitmapScaler* scaler = NULL;
    hr = ctx->win_ctx.factory->CreateBitmapScaler(&scaler);
    if (FAILED(hr)) {
        clipper->Release();
        return false;
    }

    hr = scaler->Initialize(clipper, dest_width, dest_height, WICBitmapInterpolationModeLinear);
    clipper->Release();
    if (FAILED(hr)) {
        scaler->Release();
        return false;
    }

    IWICFormatConverter* converter = NULL;
    hr = ctx->win_ctx.factory->CreateFormatConverter(&converter);
    if (FAILED(hr)) {
        scaler->Release();
        return false;
    }

    hr = converter->Initialize(
        scaler,
        GUID_WICPixelFormat32bppRGBA,
        WICBitmapDitherTypeNone,
        NULL,
        0.0f,
        WICBitmapPaletteTypeCustom
    );
    scaler->Release();
    if (FAILED(hr)) {
        converter->Release();
        return false;
    }

    hr = converter->CopyPixels(
        NULL,
        dest_width * 4,
        dest_width * dest_height * 4,
        out_rgba_buffer
    );
    converter->Release();

    return SUCCEEDED(hr);
}

void free_decoder(ImageDecoderContext* ctx) {
    if (ctx) {
        if (ctx->type == TYPE_BMP) {
            free_bmp_decoder(ctx->bmp_ctx);
        } else {
            if (ctx->win_ctx.frame) ctx->win_ctx.frame->Release();
            if (ctx->win_ctx.decoder) ctx->win_ctx.decoder->Release();
            if (ctx->win_ctx.factory) ctx->win_ctx.factory->Release();
            CoUninitialize();
        }
        free(ctx);
    }
}

#endif

// ============================================================================
// Fallback / LINUX (libjpeg + libpng + BMP native support)
// ============================================================================
#if !defined(__APPLE__) && !defined(__ANDROID__) && !defined(_WIN32)

#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>

// The Linux Flutter runner already requires GTK 3. Use its stable pixbuf ABI
// for JPEG/PNG when the optional native codecs aren't available. No codec
// headers, codec-specific ABI guesses, or extra Cairo/GTK initialization.
typedef struct _GError GError;
struct PixbufApi {
    GdkPixbuf* (*open_file)(const char*, GError**);
    const unsigned char* (*read_pixels)(const GdkPixbuf*);
    int (*width)(const GdkPixbuf*);
    int (*height)(const GdkPixbuf*);
    int (*row_stride)(const GdkPixbuf*);
    int (*channels)(const GdkPixbuf*);
    void (*unref)(void*);
};

static PixbufApi pixbuf_api = {};
static pthread_once_t pixbuf_api_once = PTHREAD_ONCE_INIT;

static void load_pixbuf_api() {
    void* handle = dlopen("libgdk_pixbuf-2.0.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!handle) return;
    PixbufApi api = {
        reinterpret_cast<decltype(pixbuf_api.open_file)>(dlsym(handle, "gdk_pixbuf_new_from_file")),
        reinterpret_cast<decltype(pixbuf_api.read_pixels)>(dlsym(handle, "gdk_pixbuf_read_pixels")),
        reinterpret_cast<decltype(pixbuf_api.width)>(dlsym(handle, "gdk_pixbuf_get_width")),
        reinterpret_cast<decltype(pixbuf_api.height)>(dlsym(handle, "gdk_pixbuf_get_height")),
        reinterpret_cast<decltype(pixbuf_api.row_stride)>(dlsym(handle, "gdk_pixbuf_get_rowstride")),
        reinterpret_cast<decltype(pixbuf_api.channels)>(dlsym(handle, "gdk_pixbuf_get_n_channels")),
        reinterpret_cast<decltype(pixbuf_api.unref)>(dlsym(handle, "g_object_unref"))
    };
    if (!api.open_file || !api.read_pixels || !api.width || !api.height ||
        !api.row_stride || !api.channels || !api.unref) {
        dlclose(handle);
        return;
    }
    // Keep the library resident while the cached function pointers are in use.
    pixbuf_api = api;
}

static LinuxPixels decode_with_pixbuf(const char* path, int* width, int* height) {
    pthread_once(&pixbuf_api_once, load_pixbuf_api);
    if (!pixbuf_api.open_file) return {};
    auto* pixbuf = pixbuf_api.open_file(path, NULL);
    if (!pixbuf) return {};
    const int w = pixbuf_api.width(pixbuf);
    const int h = pixbuf_api.height(pixbuf);
    const int channels = pixbuf_api.channels(pixbuf);
    const int stride = pixbuf_api.row_stride(pixbuf);
    const auto* bytes = pixbuf_api.read_pixels(pixbuf);
    if (!bytes || w <= 0 || h <= 0 || stride <= 0 ||
        (channels != 3 && channels != 4) || w > stride / channels) {
        pixbuf_api.unref(pixbuf);
        return {};
    }
    *width = w;
    *height = h;
    return {NULL, pixbuf, bytes, (size_t)stride, channels};
}

static void free_linux_pixels(const LinuxPixels& pixels) {
    if (pixels.pixbuf) pixbuf_api.unref(pixels.pixbuf);
    else free(pixels.owned_rgba);
}

// ---------------------------------------------------------------------------
// JPEG decoding via libjpeg (dynamically loaded via dlopen for cross-distro compatibility)
// ---------------------------------------------------------------------------
#ifdef HAVE_LIBJPEG
#include <jpeglib.h>
#include <setjmp.h>
#include <dlfcn.h>

struct linux_jpeg_error_mgr {
    struct jpeg_error_mgr pub;
    jmp_buf setjmp_buffer;
};

static void linux_jpeg_error_exit(j_common_ptr cinfo) {
    struct linux_jpeg_error_mgr* myerr = (struct linux_jpeg_error_mgr*)cinfo->err;
    longjmp(myerr->setjmp_buffer, 1);
}

typedef struct jpeg_error_mgr* (*fn_jpeg_std_error)(struct jpeg_error_mgr*);
typedef void (*fn_jpeg_CreateDecompress)(j_decompress_ptr, int, size_t);
typedef void (*fn_jpeg_stdio_src)(j_decompress_ptr, FILE*);
typedef int (*fn_jpeg_read_header)(j_decompress_ptr, boolean);
typedef boolean (*fn_jpeg_start_decompress)(j_decompress_ptr);
typedef JDIMENSION (*fn_jpeg_read_scanlines)(j_decompress_ptr, JSAMPARRAY, JDIMENSION);
typedef boolean (*fn_jpeg_finish_decompress)(j_decompress_ptr);
typedef void (*fn_jpeg_destroy_decompress)(j_decompress_ptr);

static void* s_libjpeg_handle = NULL;
static int s_libjpeg_version = 0;
static fn_jpeg_std_error p_jpeg_std_error = NULL;
static fn_jpeg_CreateDecompress p_jpeg_CreateDecompress = NULL;
static fn_jpeg_stdio_src p_jpeg_stdio_src = NULL;
static fn_jpeg_read_header p_jpeg_read_header = NULL;
static fn_jpeg_start_decompress p_jpeg_start_decompress = NULL;
static fn_jpeg_read_scanlines p_jpeg_read_scanlines = NULL;
static fn_jpeg_finish_decompress p_jpeg_finish_decompress = NULL;
static fn_jpeg_destroy_decompress p_jpeg_destroy_decompress = NULL;

static bool load_libjpeg_symbols() {
    if (p_jpeg_CreateDecompress) return true;

    static const struct {
        const char* name;
        int version;
    } candidates[] = {
        { "libjpeg.so.62", 62 },  // Fedora, RHEL, CentOS, Arch, openSUSE
        { "libjpeg.so.8",  80 },  // Ubuntu, Debian
        { "libjpeg.so",    JPEG_LIB_VERSION },  // Generic symlink
        { NULL, 0 }
    };

    for (int i = 0; candidates[i].name != NULL; i++) {
        void* handle = dlopen(candidates[i].name, RTLD_LAZY | RTLD_LOCAL);
        if (handle) {
            s_libjpeg_handle = handle;
            s_libjpeg_version = candidates[i].version;
            break;
        }
    }

    if (!s_libjpeg_handle) return false;

    p_jpeg_std_error = (fn_jpeg_std_error)dlsym(s_libjpeg_handle, "jpeg_std_error");
    p_jpeg_CreateDecompress = (fn_jpeg_CreateDecompress)dlsym(s_libjpeg_handle, "jpeg_CreateDecompress");
    p_jpeg_stdio_src = (fn_jpeg_stdio_src)dlsym(s_libjpeg_handle, "jpeg_stdio_src");
    p_jpeg_read_header = (fn_jpeg_read_header)dlsym(s_libjpeg_handle, "jpeg_read_header");
    p_jpeg_start_decompress = (fn_jpeg_start_decompress)dlsym(s_libjpeg_handle, "jpeg_start_decompress");
    p_jpeg_read_scanlines = (fn_jpeg_read_scanlines)dlsym(s_libjpeg_handle, "jpeg_read_scanlines");
    p_jpeg_finish_decompress = (fn_jpeg_finish_decompress)dlsym(s_libjpeg_handle, "jpeg_finish_decompress");
    p_jpeg_destroy_decompress = (fn_jpeg_destroy_decompress)dlsym(s_libjpeg_handle, "jpeg_destroy_decompress");

    if (!p_jpeg_std_error || !p_jpeg_CreateDecompress || !p_jpeg_stdio_src ||
        !p_jpeg_read_header || !p_jpeg_start_decompress || !p_jpeg_read_scanlines ||
        !p_jpeg_finish_decompress || !p_jpeg_destroy_decompress) {
        dlclose(s_libjpeg_handle);
        s_libjpeg_handle = NULL;
        p_jpeg_CreateDecompress = NULL;
        return false;
    }

    return true;
}

static unsigned char* decode_jpeg_rgba(const char* file_path, int* out_w, int* out_h) {
    if (!load_libjpeg_symbols()) return NULL;

    FILE* f = fopen(file_path, "rb");
    if (!f) return NULL;

    struct jpeg_decompress_struct cinfo;
    struct linux_jpeg_error_mgr jerr;
    memset(&cinfo, 0, sizeof(cinfo));

    cinfo.err = p_jpeg_std_error(&jerr.pub);
    jerr.pub.error_exit = linux_jpeg_error_exit;

    if (setjmp(jerr.setjmp_buffer)) {
        p_jpeg_destroy_decompress(&cinfo);
        fclose(f);
        return NULL;
    }

    p_jpeg_CreateDecompress(&cinfo, s_libjpeg_version, sizeof(cinfo));
    p_jpeg_stdio_src(&cinfo, f);
    p_jpeg_read_header(&cinfo, TRUE);

    // Decode to plain RGB first (universally supported), then convert to RGBA.
    cinfo.out_color_space = JCS_RGB;
    p_jpeg_start_decompress(&cinfo);

    int w = (int)cinfo.output_width;
    int h = (int)cinfo.output_height;

    unsigned char* rgba = (unsigned char*)malloc((size_t)w * h * 4);
    if (!rgba) {
        p_jpeg_destroy_decompress(&cinfo);
        fclose(f);
        return NULL;
    }

    unsigned char* row_rgb = (unsigned char*)malloc((size_t)w * 3);
    if (!row_rgb) {
        free(rgba);
        p_jpeg_destroy_decompress(&cinfo);
        fclose(f);
        return NULL;
    }

    while (cinfo.output_scanline < cinfo.output_height) {
        unsigned char* ptr = row_rgb;
        p_jpeg_read_scanlines(&cinfo, &ptr, 1);
        int y = (int)(cinfo.output_scanline - 1);
        unsigned char* dst = rgba + (size_t)y * w * 4;
        for (int x = 0; x < w; x++) {
            dst[x * 4 + 0] = row_rgb[x * 3 + 0]; // R
            dst[x * 4 + 1] = row_rgb[x * 3 + 1]; // G
            dst[x * 4 + 2] = row_rgb[x * 3 + 2]; // B
            dst[x * 4 + 3] = 255;                  // A (fully opaque)
        }
    }

    free(row_rgb);
    p_jpeg_finish_decompress(&cinfo);
    p_jpeg_destroy_decompress(&cinfo);
    fclose(f);

    *out_w = w;
    *out_h = h;
    return rgba;
}
#endif // HAVE_LIBJPEG

// ---------------------------------------------------------------------------
// PNG decoding via libpng (dynamically loaded via dlopen for cross-distro compatibility)
// ---------------------------------------------------------------------------
#ifdef HAVE_LIBPNG
#include <png.h>
#include <dlfcn.h>

typedef int (*fn_png_sig_cmp)(png_const_bytep, size_t, size_t);
typedef png_structp (*fn_png_create_read_struct)(png_const_charp, png_voidp, png_error_ptr, png_error_ptr);
typedef png_infop (*fn_png_create_info_struct)(png_const_structrp);
typedef void (*fn_png_destroy_read_struct)(png_structpp, png_infopp, png_infopp);
typedef void (*fn_png_init_io)(png_structrp, png_FILE_p);
typedef void (*fn_png_set_sig_bytes)(png_structrp, int);
typedef void (*fn_png_read_info)(png_structrp, png_inforp);
typedef png_uint_32 (*fn_png_get_image_width)(png_const_structrp, png_const_inforp);
typedef png_uint_32 (*fn_png_get_image_height)(png_const_structrp, png_const_inforp);
typedef png_byte (*fn_png_get_color_type)(png_const_structrp, png_const_inforp);
typedef png_byte (*fn_png_get_bit_depth)(png_const_structrp, png_const_inforp);
typedef void (*fn_png_set_strip_16)(png_structrp);
typedef void (*fn_png_set_palette_to_rgb)(png_structrp);
typedef void (*fn_png_set_expand_gray_1_2_4_to_8)(png_structrp);
typedef png_uint_32 (*fn_png_get_valid)(png_const_structrp, png_const_inforp, png_uint_32);
typedef void (*fn_png_set_tRNS_to_alpha)(png_structrp);
typedef void (*fn_png_set_filler)(png_structrp, png_uint_32, int);
typedef void (*fn_png_set_gray_to_rgb)(png_structrp);
typedef void (*fn_png_read_update_info)(png_structrp, png_inforp);
typedef void (*fn_png_read_image)(png_structrp, png_bytepp);
typedef jmp_buf* (*fn_png_set_longjmp_fn)(png_structrp, png_longjmp_ptr, size_t);

static void* s_libpng_handle = NULL;
static fn_png_sig_cmp p_png_sig_cmp = NULL;
static fn_png_create_read_struct p_png_create_read_struct = NULL;
static fn_png_create_info_struct p_png_create_info_struct = NULL;
static fn_png_destroy_read_struct p_png_destroy_read_struct = NULL;
static fn_png_init_io p_png_init_io = NULL;
static fn_png_set_sig_bytes p_png_set_sig_bytes = NULL;
static fn_png_read_info p_png_read_info = NULL;
static fn_png_get_image_width p_png_get_image_width = NULL;
static fn_png_get_image_height p_png_get_image_height = NULL;
static fn_png_get_color_type p_png_get_color_type = NULL;
static fn_png_get_bit_depth p_png_get_bit_depth = NULL;
static fn_png_set_strip_16 p_png_set_strip_16 = NULL;
static fn_png_set_palette_to_rgb p_png_set_palette_to_rgb = NULL;
static fn_png_set_expand_gray_1_2_4_to_8 p_png_set_expand_gray_1_2_4_to_8 = NULL;
static fn_png_get_valid p_png_get_valid = NULL;
static fn_png_set_tRNS_to_alpha p_png_set_tRNS_to_alpha = NULL;
static fn_png_set_filler p_png_set_filler = NULL;
static fn_png_set_gray_to_rgb p_png_set_gray_to_rgb = NULL;
static fn_png_read_update_info p_png_read_update_info = NULL;
static fn_png_read_image p_png_read_image = NULL;
static fn_png_set_longjmp_fn p_png_set_longjmp_fn = NULL;

static bool load_libpng_symbols() {
    if (p_png_create_read_struct) return true;

    static const char* candidates[] = {
        "libpng16.so.16",
        "libpng16.so",
        "libpng.so",
        NULL
    };

    for (int i = 0; candidates[i] != NULL; i++) {
        void* handle = dlopen(candidates[i], RTLD_LAZY | RTLD_LOCAL);
        if (handle) {
            s_libpng_handle = handle;
            break;
        }
    }

    if (!s_libpng_handle) return false;

    p_png_sig_cmp = (fn_png_sig_cmp)dlsym(s_libpng_handle, "png_sig_cmp");
    p_png_create_read_struct = (fn_png_create_read_struct)dlsym(s_libpng_handle, "png_create_read_struct");
    p_png_create_info_struct = (fn_png_create_info_struct)dlsym(s_libpng_handle, "png_create_info_struct");
    p_png_destroy_read_struct = (fn_png_destroy_read_struct)dlsym(s_libpng_handle, "png_destroy_read_struct");
    p_png_init_io = (fn_png_init_io)dlsym(s_libpng_handle, "png_init_io");
    p_png_set_sig_bytes = (fn_png_set_sig_bytes)dlsym(s_libpng_handle, "png_set_sig_bytes");
    p_png_read_info = (fn_png_read_info)dlsym(s_libpng_handle, "png_read_info");
    p_png_get_image_width = (fn_png_get_image_width)dlsym(s_libpng_handle, "png_get_image_width");
    p_png_get_image_height = (fn_png_get_image_height)dlsym(s_libpng_handle, "png_get_image_height");
    p_png_get_color_type = (fn_png_get_color_type)dlsym(s_libpng_handle, "png_get_color_type");
    p_png_get_bit_depth = (fn_png_get_bit_depth)dlsym(s_libpng_handle, "png_get_bit_depth");
    p_png_set_strip_16 = (fn_png_set_strip_16)dlsym(s_libpng_handle, "png_set_strip_16");
    p_png_set_palette_to_rgb = (fn_png_set_palette_to_rgb)dlsym(s_libpng_handle, "png_set_palette_to_rgb");
    p_png_set_expand_gray_1_2_4_to_8 = (fn_png_set_expand_gray_1_2_4_to_8)dlsym(s_libpng_handle, "png_set_expand_gray_1_2_4_to_8");
    p_png_get_valid = (fn_png_get_valid)dlsym(s_libpng_handle, "png_get_valid");
    p_png_set_tRNS_to_alpha = (fn_png_set_tRNS_to_alpha)dlsym(s_libpng_handle, "png_set_tRNS_to_alpha");
    p_png_set_filler = (fn_png_set_filler)dlsym(s_libpng_handle, "png_set_filler");
    p_png_set_gray_to_rgb = (fn_png_set_gray_to_rgb)dlsym(s_libpng_handle, "png_set_gray_to_rgb");
    p_png_read_update_info = (fn_png_read_update_info)dlsym(s_libpng_handle, "png_read_update_info");
    p_png_read_image = (fn_png_read_image)dlsym(s_libpng_handle, "png_read_image");
    p_png_set_longjmp_fn = (fn_png_set_longjmp_fn)dlsym(s_libpng_handle, "png_set_longjmp_fn");

    if (!p_png_sig_cmp || !p_png_create_read_struct || !p_png_create_info_struct ||
        !p_png_destroy_read_struct || !p_png_init_io || !p_png_set_sig_bytes ||
        !p_png_read_info || !p_png_get_image_width || !p_png_get_image_height ||
        !p_png_get_color_type || !p_png_get_bit_depth || !p_png_set_strip_16 ||
        !p_png_set_palette_to_rgb || !p_png_set_expand_gray_1_2_4_to_8 ||
        !p_png_get_valid || !p_png_set_tRNS_to_alpha || !p_png_set_filler ||
        !p_png_set_gray_to_rgb || !p_png_read_update_info || !p_png_read_image ||
        !p_png_set_longjmp_fn) {
        dlclose(s_libpng_handle);
        s_libpng_handle = NULL;
        p_png_create_read_struct = NULL;
        return false;
    }

    return true;
}

static unsigned char* decode_png_rgba(const char* file_path, int* out_w, int* out_h) {
    if (!load_libpng_symbols()) return NULL;

    FILE* f = fopen(file_path, "rb");
    if (!f) return NULL;

    // Verify PNG signature
    unsigned char sig[8];
    if (fread(sig, 1, 8, f) != 8 || p_png_sig_cmp(sig, 0, 8)) {
        fclose(f);
        return NULL;
    }

    png_structp png = p_png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png) { fclose(f); return NULL; }

    png_infop info = p_png_create_info_struct(png);
    if (!info) { p_png_destroy_read_struct(&png, NULL, NULL); fclose(f); return NULL; }

    jmp_buf* jmpbuf_ptr = p_png_set_longjmp_fn(png, longjmp, sizeof(jmp_buf));
    if (!jmpbuf_ptr || setjmp(*jmpbuf_ptr)) {
        p_png_destroy_read_struct(&png, &info, NULL);
        fclose(f);
        return NULL;
    }

    p_png_init_io(png, f);
    p_png_set_sig_bytes(png, 8); // already consumed the signature
    p_png_read_info(png, info);

    int w = (int)p_png_get_image_width(png, info);
    int h = (int)p_png_get_image_height(png, info);
    png_byte color_type = p_png_get_color_type(png, info);
    png_byte bit_depth  = p_png_get_bit_depth(png, info);

    // Normalize all variants to 8-bit RGBA
    if (bit_depth == 16)   p_png_set_strip_16(png);
    if (color_type == PNG_COLOR_TYPE_PALETTE) p_png_set_palette_to_rgb(png);
    if (color_type == PNG_COLOR_TYPE_GRAY && bit_depth < 8) p_png_set_expand_gray_1_2_4_to_8(png);
    if (p_png_get_valid(png, info, PNG_INFO_tRNS)) p_png_set_tRNS_to_alpha(png);
    // Add alpha channel if not present
    if (color_type == PNG_COLOR_TYPE_RGB  ||
        color_type == PNG_COLOR_TYPE_GRAY ||
        color_type == PNG_COLOR_TYPE_PALETTE)
        p_png_set_filler(png, 0xFF, PNG_FILLER_AFTER);
    // Convert grayscale to RGB
    if (color_type == PNG_COLOR_TYPE_GRAY ||
        color_type == PNG_COLOR_TYPE_GRAY_ALPHA)
        p_png_set_gray_to_rgb(png);

    p_png_read_update_info(png, info);

    unsigned char* rgba = (unsigned char*)malloc((size_t)w * h * 4);
    if (!rgba) {
        p_png_destroy_read_struct(&png, &info, NULL);
        fclose(f);
        return NULL;
    }

    png_bytep* rows = (png_bytep*)malloc((size_t)h * sizeof(png_bytep));
    if (!rows) {
        free(rgba);
        p_png_destroy_read_struct(&png, &info, NULL);
        fclose(f);
        return NULL;
    }
    for (int i = 0; i < h; i++) {
        rows[i] = rgba + (size_t)i * w * 4;
    }

    p_png_read_image(png, rows);
    free(rows);

    p_png_destroy_read_struct(&png, &info, NULL);
    fclose(f);

    *out_w = w;
    *out_h = h;
    return rgba;
}
#endif // HAVE_LIBPNG

// ---------------------------------------------------------------------------
// AVIF decoding via libavif (dynamically loaded via dlopen for cross-distro compatibility)
// ---------------------------------------------------------------------------
#ifdef HAVE_LIBAVIF
#include <avif/avif.h>
#include <dlfcn.h>

typedef avifDecoder* (*fn_avifDecoderCreate)(void);
typedef void (*fn_avifDecoderDestroy)(avifDecoder*);
typedef avifResult (*fn_avifDecoderSetIOFile)(avifDecoder*, const char*);
typedef avifResult (*fn_avifDecoderParse)(avifDecoder*);
typedef avifResult (*fn_avifDecoderNextImage)(avifDecoder*);
typedef void (*fn_avifRGBImageSetDefaults)(avifRGBImage*, const avifImage*);
typedef avifResult (*fn_avifRGBImageAllocatePixels)(avifRGBImage*);
typedef void (*fn_avifRGBImageFreePixels)(avifRGBImage*);
typedef avifResult (*fn_avifImageYUVToRGB)(const avifImage*, avifRGBImage*);

static void* s_libavif_handle = NULL;
static fn_avifDecoderCreate p_avifDecoderCreate = NULL;
static fn_avifDecoderDestroy p_avifDecoderDestroy = NULL;
static fn_avifDecoderSetIOFile p_avifDecoderSetIOFile = NULL;
static fn_avifDecoderParse p_avifDecoderParse = NULL;
static fn_avifDecoderNextImage p_avifDecoderNextImage = NULL;
static fn_avifRGBImageSetDefaults p_avifRGBImageSetDefaults = NULL;
static fn_avifRGBImageAllocatePixels p_avifRGBImageAllocatePixels = NULL;
static fn_avifRGBImageFreePixels p_avifRGBImageFreePixels = NULL;
static fn_avifImageYUVToRGB p_avifImageYUVToRGB = NULL;

static bool load_libavif_symbols() {
    if (p_avifDecoderCreate) return true;

    static const char* candidates[] = {
        "libavif.so.16",
        "libavif.so.15",
        "libavif.so.14",
        "libavif.so",
        NULL
    };

    for (int i = 0; candidates[i] != NULL; i++) {
        void* handle = dlopen(candidates[i], RTLD_LAZY | RTLD_LOCAL);
        if (handle) {
            s_libavif_handle = handle;
            break;
        }
    }

    if (!s_libavif_handle) return false;

    p_avifDecoderCreate = (fn_avifDecoderCreate)dlsym(s_libavif_handle, "avifDecoderCreate");
    p_avifDecoderDestroy = (fn_avifDecoderDestroy)dlsym(s_libavif_handle, "avifDecoderDestroy");
    p_avifDecoderSetIOFile = (fn_avifDecoderSetIOFile)dlsym(s_libavif_handle, "avifDecoderSetIOFile");
    p_avifDecoderParse = (fn_avifDecoderParse)dlsym(s_libavif_handle, "avifDecoderParse");
    p_avifDecoderNextImage = (fn_avifDecoderNextImage)dlsym(s_libavif_handle, "avifDecoderNextImage");
    p_avifRGBImageSetDefaults = (fn_avifRGBImageSetDefaults)dlsym(s_libavif_handle, "avifRGBImageSetDefaults");
    p_avifRGBImageAllocatePixels = (fn_avifRGBImageAllocatePixels)dlsym(s_libavif_handle, "avifRGBImageAllocatePixels");
    p_avifRGBImageFreePixels = (fn_avifRGBImageFreePixels)dlsym(s_libavif_handle, "avifRGBImageFreePixels");
    p_avifImageYUVToRGB = (fn_avifImageYUVToRGB)dlsym(s_libavif_handle, "avifImageYUVToRGB");

    if (!p_avifDecoderCreate || !p_avifDecoderDestroy || !p_avifDecoderSetIOFile ||
        !p_avifDecoderParse || !p_avifDecoderNextImage || !p_avifRGBImageSetDefaults ||
        !p_avifRGBImageAllocatePixels || !p_avifRGBImageFreePixels || !p_avifImageYUVToRGB) {
        dlclose(s_libavif_handle);
        s_libavif_handle = NULL;
        p_avifDecoderCreate = NULL;
        return false;
    }

    return true;
}

static unsigned char* decode_avif_rgba(const char* file_path, int* out_w, int* out_h) {
    if (!load_libavif_symbols()) return NULL;

    avifDecoder* decoder = p_avifDecoderCreate();
    if (!decoder) return NULL;

    avifResult result = p_avifDecoderSetIOFile(decoder, file_path);
    if (result != AVIF_RESULT_OK) {
        p_avifDecoderDestroy(decoder);
        return NULL;
    }

    result = p_avifDecoderParse(decoder);
    if (result != AVIF_RESULT_OK) {
        p_avifDecoderDestroy(decoder);
        return NULL;
    }

    // Decode the first (or only) image in the AVIF file/sequence.
    result = p_avifDecoderNextImage(decoder);
    if (result != AVIF_RESULT_OK) {
        p_avifDecoderDestroy(decoder);
        return NULL;
    }

    int w = (int)decoder->image->width;
    int h = (int)decoder->image->height;

    avifRGBImage rgb;
    memset(&rgb, 0, sizeof(rgb));
    p_avifRGBImageSetDefaults(&rgb, decoder->image);
    rgb.format = AVIF_RGB_FORMAT_RGBA;
    rgb.depth = 8;

    if (p_avifRGBImageAllocatePixels(&rgb) != AVIF_RESULT_OK) {
        p_avifDecoderDestroy(decoder);
        return NULL;
    }

    if (p_avifImageYUVToRGB(decoder->image, &rgb) != AVIF_RESULT_OK) {
        p_avifRGBImageFreePixels(&rgb);
        p_avifDecoderDestroy(decoder);
        return NULL;
    }

    // Copy into a plain malloc'd buffer so it can be freed with free(), matching
    // the ownership convention of the JPEG/PNG decoders above.
    unsigned char* out = (unsigned char*)malloc((size_t)w * h * 4);
    if (!out) {
        p_avifRGBImageFreePixels(&rgb);
        p_avifDecoderDestroy(decoder);
        return NULL;
    }
    memcpy(out, rgb.pixels, (size_t)w * h * 4);

    p_avifRGBImageFreePixels(&rgb);
    p_avifDecoderDestroy(decoder);

    *out_w = w;
    *out_h = h;
    return out;
}
#endif // HAVE_LIBAVIF

// ---------------------------------------------------------------------------
// Format detection helpers
// ---------------------------------------------------------------------------
// These only inspect magic bytes and have no dependency on the optional
// decoding libraries, so they're compiled and used unconditionally. This lets
// init_decoder() give a specific "you're missing libX-dev" message rather
// than a generic one, no matter which combination of libjpeg/libpng/libavif
// was found at configure time.
struct LinuxImageSignatures {
    bool jpeg, png, avif;
};

static LinuxImageSignatures linux_image_signatures(const ImageHeaderProbe& probe) {
    const auto* header = probe.bytes;
    const auto n = probe.length;
    return {
        n >= 2 && header[0] == 0xFF && header[1] == 0xD8,
        n >= 8 && memcmp(header, "\x89PNG\r\n\x1a\n", 8) == 0,
        n >= 12 && memcmp(header + 4, "ftyp", 4) == 0 &&
            (memcmp(header + 8, "avif", 4) == 0 || memcmp(header + 8, "avis", 4) == 0),
    };
}

// ---------------------------------------------------------------------------
// Autocrop helper for the Linux RGBA buffer
// ---------------------------------------------------------------------------
static void perform_linux_autocrop(ImageDecoderContext* ctx) {
    int w = ctx->width;
    int h = ctx->height;

    // Downscale without adding pixels to narrow pages. The margin finder indexes
    // an RGBA thumbnail using int, so constrain the scratch image to that range.
    int thumb_w = w < 256 ? w : 256;
    int thumb_h = (int)((long long)h * thumb_w / w);
    if (thumb_h <= 0) thumb_h = 1;

    const auto& pixels = ctx->linux_ctx;
    const bool indexable = thumb_h <= INT_MAX / (thumb_w * 4);
    int left = 0, top = 0, right = thumb_w, bottom = thumb_h;
    if (indexable && w == thumb_w && pixels.channels == 4 &&
        pixels.row_stride == (size_t)w * 4) {
        // With identical dimensions and no row padding the thumbnail
        // would be byte-for-byte identical. Borrow its pixels only for
        // this synchronous, read-only scan.
        find_margins_rgba(pixels.bytes, w, h, &left, &top, &right, &bottom);
    } else {
        size_t columns[256];
        for (int dx = 0; dx < thumb_w; dx++) {
            columns[dx] = (size_t)((long long)dx * w / thumb_w) * pixels.channels;
        }

        // A virtual thumbnail stores only source row/column offsets, not
        // width * height RGBA pixels. Each sample still uses the original
        // nearest-neighbour coordinate and byte/alpha convention.
        // On very long strips, reverse column scans are measurably faster
        // in a compact sampled buffer than across widely separated rows.
        if (indexable && thumb_h <= 1536) {
            auto* rows = (size_t*)malloc((size_t)thumb_h * sizeof(size_t));
            if (rows) {
                for (int dy = 0; dy < thumb_h; dy++) {
                    rows[dy] = (size_t)((long long)dy * h / thumb_h) * pixels.row_stride;
                }
                if (pixels.channels == 4) {
                    find_margins([&](int x, int y) {
                        const auto* p = pixels.bytes + rows[y] + columns[x];
                        return MarginPixel{p[0], p[1], p[2], p[3]};
                    }, thumb_w, thumb_h, &left, &top, &right, &bottom);
                } else {
                    find_margins([&](int x, int y) {
                        const auto* p = pixels.bytes + rows[y] + columns[x];
                        return MarginPixel{p[0], p[1], p[2], 255};
                    }, thumb_w, thumb_h, &left, &top, &right, &bottom);
                }
                free(rows);
            }
        } else if (indexable) {
            auto* temp = (unsigned char*)malloc((size_t)thumb_w * thumb_h * 4);
            if (temp) {
                for (int dy = 0; dy < thumb_h; dy++) {
                    const auto* row = pixels.bytes +
                        (size_t)((long long)dy * h / thumb_h) * pixels.row_stride;
                    for (int dx = 0; dx < thumb_w; dx++) {
                        const auto* src = row + columns[dx];
                        auto* dst = temp + ((size_t)dy * thumb_w + dx) * 4;
                        dst[0] = src[0]; dst[1] = src[1]; dst[2] = src[2];
                        dst[3] = pixels.channels == 4 ? src[3] : 255;
                    }
                }
                find_margins_rgba(temp, thumb_w, thumb_h, &left, &top, &right, &bottom);
                free(temp);
            }
        }
        // If scratch allocation fails, the full thumbnail bounds above
        // project to the same full source, just as on the original path.
    }

    ctx->crop_left   = (int)((long long)left * w / thumb_w);
    ctx->crop_top    = (int)((long long)top * h / thumb_h);
    ctx->crop_width  = (int)((long long)(right - left) * w / thumb_w);
    ctx->crop_height = (int)((long long)(bottom - top) * h / thumb_h);
}

// ---------------------------------------------------------------------------
// Public API — init / decode_region / free
// ---------------------------------------------------------------------------
ImageDecoderContext* init_decoder(const char* file_path, bool crop_borders, int* out_width, int* out_height) {
    ImageHeaderProbe probe{};
    if (auto* bmp = try_bmp_decoder(file_path, crop_borders, out_width, out_height, &probe)) return bmp;

    // Try JPEG / PNG / AVIF via system libraries
    int w = 0, h = 0;
    unsigned char* rgba = NULL;

    // Use the bytes already read by the regional BMP probe. Short files
    // still provide their partial signature, but other formats don't need
    // a separate open just to identify the native codec.
    const auto format = linux_image_signatures(probe);

#ifdef HAVE_LIBJPEG
    if (!rgba && format.jpeg) {
        rgba = decode_jpeg_rgba(file_path, &w, &h);
    }
#endif

#ifdef HAVE_LIBPNG
    if (!rgba && format.png) {
        rgba = decode_png_rgba(file_path, &w, &h);
    }
#endif

#ifdef HAVE_LIBAVIF
    if (!rgba && format.avif) {
        rgba = decode_avif_rgba(file_path, &w, &h);
    }
#endif

    LinuxPixels pixels = {};
    if (rgba) {
        pixels = {rgba, NULL, rgba, (size_t)w * 4, 4};
    } else if (format.jpeg || format.png) {
        pixels = decode_with_pixbuf(file_path, &w, &h);
    }

    if (!pixels.bytes) {
        if (format.jpeg || format.png) {
            printf("ImageDecoder: Could not decode %s (invalid file or system codec unavailable): %s\n",
                   format.jpeg ? "JPEG" : "PNG", file_path);
        } else if (format.avif) {
#ifdef HAVE_LIBAVIF
            printf("ImageDecoder: Failed to decode AVIF file (it may be corrupt or use an unsupported profile): %s\n", file_path);
#else
            printf("ImageDecoder: AVIF file detected, but libavif support was not compiled in."
                   " Install libavif-dev, then rebuild the app to enable AVIF support.\n");
#endif
        } else {
            printf("ImageDecoder: Unsupported or unrecognized file format on Linux: %s\n", file_path);
        }
        return NULL;
    }

    ImageDecoderContext* ctx = (ImageDecoderContext*)malloc(sizeof(ImageDecoderContext));
    if (!ctx) {
        free_linux_pixels(pixels);
        return NULL;
    }
    ctx->type = TYPE_NATIVE;
    ctx->width  = w;
    ctx->height = h;
    ctx->linux_ctx = pixels;

    if (crop_borders) {
        perform_linux_autocrop(ctx);
    } else {
        ctx->crop_left = 0; ctx->crop_top = 0;
        ctx->crop_width = w; ctx->crop_height = h;
    }

    *out_width  = ctx->crop_width;
    *out_height = ctx->crop_height;
    return ctx;
}

bool decode_region(ImageDecoderContext* ctx, int left, int top, int right, int bottom,
                   int sample_size, unsigned char* out_rgba_buffer) {
    if (!ctx || !out_rgba_buffer || sample_size <= 0 ||
        left < 0 || top < 0 || right > ctx->crop_width || bottom > ctx->crop_height ||
        right <= left || bottom <= top) return false;

    // Translate coordinates from cropped space to original image space
    int raw_left   = left   + ctx->crop_left;
    int raw_top    = top    + ctx->crop_top;
    int raw_right  = right  + ctx->crop_left;
    int raw_bottom = bottom + ctx->crop_top;

    if (ctx->type == TYPE_BMP) {
        return decode_bmp_region(ctx->bmp_ctx, raw_left, raw_top, raw_right, raw_bottom,
                                  sample_size, out_rgba_buffer);
    }

    int dest_w = (raw_right  - raw_left) / sample_size;
    int dest_h = (raw_bottom - raw_top)  / sample_size;
    if (dest_w <= 0 || dest_h <= 0) return false;

    const auto& pixels = ctx->linux_ctx;

    if (sample_size == 1 && pixels.channels == 4) {
        const size_t row_bytes = (size_t)dest_w * 4;
        const unsigned char* src = pixels.bytes + (size_t)raw_top * pixels.row_stride + (size_t)raw_left * 4;
        if (!pixels.pixbuf && row_bytes == pixels.row_stride) {
            memcpy(out_rgba_buffer, src, row_bytes * (size_t)dest_h);
            return true;
        }
        for (int dy = 0; dy < dest_h; dy++) {
            const unsigned char* src_row = src + (size_t)dy * pixels.row_stride;
            unsigned char* dst = out_rgba_buffer + (size_t)dy * row_bytes;
            // Preserve owned codec bytes as-is. Borrowed Pixbuf bytes
            // still need the same straight-alpha conversion as before.
            if (!pixels.pixbuf) {
                memcpy(dst, src_row, row_bytes);
                continue;
            }
            for (size_t x = 0; x < row_bytes; x += 4) {
                const unsigned char alpha = src_row[x + 3];
                if (alpha == 255) {
                    memcpy(dst + x, src_row + x, 4);
                } else {
                    dst[x] = (unsigned char)((src_row[x] * alpha + 127) / 255);
                    dst[x + 1] = (unsigned char)((src_row[x + 1] * alpha + 127) / 255);
                    dst[x + 2] = (unsigned char)((src_row[x + 2] * alpha + 127) / 255);
                    dst[x + 3] = alpha;
                }
            }
        }
        return true;
    }

    if (sample_size == 1 && pixels.channels == 3) {
        const size_t dst_stride = (size_t)dest_w * 4;
        for (int dy = 0; dy < dest_h; ++dy) {
            const unsigned char* src = pixels.bytes +
                (size_t)(raw_top + dy) * pixels.row_stride + (size_t)raw_left * 3;
            unsigned char* dst = out_rgba_buffer + (size_t)dy * dst_stride;
            for (int dx = 0; dx < dest_w; ++dx, src += 3, dst += 4) {
                dst[0] = src[0];
                dst[1] = src[1];
                dst[2] = src[2];
                dst[3] = 255;
            }
        }
        return true;
    }

    for (int dy = 0; dy < dest_h; dy++) {
        int sy = raw_top + dy * sample_size;
        const unsigned char* src_row = pixels.bytes + (size_t)sy * pixels.row_stride;
        unsigned char* dst_row = out_rgba_buffer + (size_t)dy * dest_w * 4;
        for (int dx = 0; dx < dest_w; dx++) {
            int sx = raw_left + dx * sample_size;
            const unsigned char* src = src_row + (size_t)sx * pixels.channels;
            unsigned char* dst = dst_row + dx * 4;
            const unsigned char alpha = pixels.channels == 4 ? src[3] : 255;
            // Pixbuf uses straight alpha; Flutter's rgba8888 input is premultiplied.
            if (pixels.pixbuf && alpha != 255) {
                dst[0] = (unsigned char)((src[0] * alpha + 127) / 255);
                dst[1] = (unsigned char)((src[1] * alpha + 127) / 255);
                dst[2] = (unsigned char)((src[2] * alpha + 127) / 255);
            } else {
                dst[0] = src[0]; dst[1] = src[1]; dst[2] = src[2];
            }
            dst[3] = alpha;
        }
    }

    return true;
}

void free_decoder(ImageDecoderContext* ctx) {
    if (ctx) {
        if (ctx->type == TYPE_BMP) {
            free_bmp_decoder(ctx->bmp_ctx);
        } else {
            free_linux_pixels(ctx->linux_ctx);
        }
        free(ctx);
    }
}

#endif // Linux fallback

// Count only known retained buffers. Platform-internal allocations are
// opaque, and the unchanged context-count limit still applies everywhere.
size_t decoder_retained_buffer_bytes(const ImageDecoderContext* ctx) {
    if (!ctx || ctx->type == TYPE_BMP) return 0;
#if defined(__ANDROID__)
    if (ctx->android_mem.full_rgba) {
        return (size_t)ctx->width * (size_t)ctx->height * 4;
    }
    return ctx->android_mem.file_size;
#elif defined(__APPLE__)
    const auto image = ctx->apple_ctx.cached_image;
    return image ? CGImageGetBytesPerRow(image) * CGImageGetHeight(image) : 0;
#elif defined(_WIN32)
    return 0; // WIC does not expose a resident decoded buffer size.
#else
    return ctx->linux_ctx.bytes ? ctx->linux_ctx.row_stride * (size_t)ctx->height : 0;
#endif
}

#ifdef __cplusplus
}
#endif
