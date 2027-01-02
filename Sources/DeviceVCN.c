// Optional build with the RedNavi Vulkan Video sources (BSD-3-Clause).
// This is a separate, private decoder instance. Compile against the matching
// implementation for the AVCodecContext access, never cast an installed
// driver's opaque session or modify the system's VideoToolbox registration.
#include "DeviceVCN.h"
#define RN_HAVE_FFMPEG_HEADERS 1
#include <dlfcn.h>
// Reuse only driver dependencies already mapped by Metal/VideoToolbox.
// The native standalone test also creates the Metal device and VT session.
static void *loadedDependency(const char *path, int flags) {
    (void)flags;
    return dlopen(path, RTLD_NOLOAD | RTLD_NOW | RTLD_LOCAL);
}
#define dlopen loadedDependency
#include <rn_vk_video.c>
#undef dlopen

struct ABVideoDecoder {
    rn_vk_video_ctx_t *ctx;
    rn_vk_video_session_t *session;
    AVFrame *surface;
    int (*allocate)(AVCodecContext *, AVFrame *, int);
    int (*ref)(AVFrame *, const AVFrame *);
    int count;
};

// A synchronous, non-temporal client needs the picture for the submitted
// access unit. Retain its Vulkan surface across the normal reorder queue.
// Never read the surface until send_packet and receive_frame have completed.
static int captureSurface(AVCodecContext *av, AVFrame *frame, int flags) {
    ABVideoDecoder *d = av->opaque;
    int rc = d->allocate(av, frame, flags);
    if (rc >= 0 && ++d->count == 1 && frame->format == AV_PIX_FMT_VULKAN)
        rc = d->ref(d->surface, frame);
    return rc;
}

static int releaseReordered(void *ctx, void *tag, rn_vk_video_picture_t *picture,
                            uint32_t w, uint32_t h, uint32_t depth) {
    // The owner of the access unit receives this picture in decode order.
    // Consume the display-order reference without downloading it twice.
    return 0;
}

void ABVideoClose(ABVideoDecoder *d) {
    if (!d) return;
    if (d->surface) d->ctx->ff.av_frame_free(&d->surface);
    if (d->session) rn_vk_video_session_destroy(d->session);
    if (d->ctx) rn_vk_video_close(d->ctx);
    free(d);
}

ABVideoDecoder *ABVideoOpen(int width, int height, const uint8_t *avcc, size_t length) {
    if (!avcc || length < 7 || avcc[0] != 1 || length > 65536) return NULL;
    ABVideoDecoder *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    rn_vk_video_caps_t caps = {0};
    const char *dir = "/Library/GPUBundles/RedNaviMTLDriver.bundle/Contents/Resources/vk";
    d->ctx = rn_vk_video_open(dir, &caps);
    if (!d->ctx || !caps.has_video_queue || !caps.nv12_supported[RN_VDEC_H264]) goto fail;
    rn_vk_video_config_t cfg = {.codec=RN_VDEC_H264, .width=width, .height=height, .bit_depth=8,
        .nal_length_size=(avcc[4]&3)+1, .extradata=avcc, .extradata_size=length};
    if (rn_vk_video_session_create(d->ctx, &cfg, &d->session)) goto fail;
    d->surface = d->ctx->ff.av_frame_alloc();
    d->ref = dlsym(d->ctx->ff.lavu, "av_frame_ref");
    AVCodecContext *av = d->session->avctx;
    if (!d->surface || !d->ref || av->opaque || av->thread_count != 1 || !av->get_buffer2) goto fail;
    d->allocate = av->get_buffer2;
    av->opaque = d;
    av->get_buffer2 = captureSurface;
    rn_vk_video_set_picture_output(d->session, releaseReordered, NULL);
    return d;
fail:
    ABVideoClose(d);
    return NULL;
}

static void keepBuffer(void *ptr) { CVPixelBufferRetain(ptr); }
static void dropBuffer(void *ptr) { CVPixelBufferRelease(ptr); }

int ABVideoDecode(ABVideoDecoder *d, const uint8_t *data, size_t length, bool key, CVPixelBufferRef buffer) {
    if (!d || !length || !data || !buffer || CVPixelBufferGetPlaneCount(buffer)!=2 ||
        CVPixelBufferGetPixelFormatType(buffer)!=kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) return -EINVAL;
    d->count = 0;
    int rc = rn_vk_video_decode_submit(d->session, data, length, key, INT64_MIN, NULL, NULL, NULL, NULL);
    AVFrame *frame = d->surface;
    if (!rc) {
        rc = -EINVAL;
        if (d->count == 1 && frame->hw_frames_ctx && frame->format == AV_PIX_FMT_VULKAN &&
            ((AVHWFramesContext *)frame->hw_frames_ctx->data)->sw_format == AV_PIX_FMT_NV12 &&
            !frame->crop_top && !frame->crop_left && !(frame->flags & AV_FRAME_FLAG_INTERLACED) &&
            CVPixelBufferLockBaseAddress(buffer,0)==kCVReturnSuccess) {
            rn_vk_video_picture_t picture = {d->session, AV_PIX_FMT_NV12, frame, false};
            rn_vk_video_frame_out_t planes = {
                (uint32_t)CVPixelBufferGetWidth(buffer), (uint32_t)CVPixelBufferGetHeight(buffer), 8,
                CVPixelBufferGetBaseAddressOfPlane(buffer,0), CVPixelBufferGetBytesPerRowOfPlane(buffer,0),
                CVPixelBufferGetBaseAddressOfPlane(buffer,1), CVPixelBufferGetBytesPerRowOfPlane(buffer,1)};
            rc = rn_vk_video_transfer_picture(&picture, &planes, NULL, 0, buffer, keepBuffer, dropBuffer);
            CVPixelBufferUnlockBaseAddress(buffer,0);
        }
    }
    d->ctx->ff.av_frame_unref(frame);
    return rc;
}
