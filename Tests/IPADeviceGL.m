// Compiled with the device SDK to exercise the real GL and CV calling conventions.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreVideo/CoreVideo.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES3/gl.h>
#import <GLKit/GLKView.h>
#import <GLKit/GLKViewController.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/CAEAGLLayer.h>

// ES2 extensions are also callable from an ES3 context.
extern void glGenVertexArraysOES(GLsizei, GLuint *);
extern void glBindVertexArrayOES(GLuint);
extern GLboolean glIsVertexArrayOES(GLuint);
extern void glDeleteVertexArraysOES(GLsizei, const GLuint *);

#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "graphics failed at %d: %s\n", __LINE__, #expr); exit(18); } } while (0)

@interface DrawProbe : NSObject <GLKViewDelegate>
@property(nonatomic) int count;
@end
@implementation DrawProbe
- (void)glkView:(GLKView *)view drawInRect:(CGRect)rect {
    CHECK(rect.size.width == view.bounds.size.width);
    ++_count;
    glClearColor(1, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glEnable(GL_SCISSOR_TEST);
    glScissor(0, 0, (GLsizei)view.drawableWidth, 1);
    glClearColor(0, 0, 1, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glDisable(GL_SCISSOR_TEST);
}
@end

@interface FrameProbe : GLKViewController
@property(nonatomic) int updates, draws;
@end
@implementation FrameProbe
- (void)update { ++_updates; }
- (void)glkView:(GLKView *)view drawInRect:(CGRect)rect {
    ++_draws;
    glClearColor(0.15, 0.5, 0.35, 1);
    glClear(GL_COLOR_BUFFER_BIT);
}
@end

UIViewController *ipaGraphicsController(void) {
    FrameProbe *controller = [FrameProbe new];
    GLKView *view = (GLKView *)controller.view;
    CHECK([view isKindOfClass:GLKView.class] && !view.enableSetNeedsDisplay);
    CHECK(controller.preferredFramesPerSecond == 30);
    controller.preferredFramesPerSecond = 10;
    view.context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    return controller;
}

void ipaVerifyFrames(UIViewController *controller) {
    FrameProbe *probe = (FrameProbe *)controller;
    CHECK(probe.updates && probe.draws && probe.framesDisplayed && probe.view.layer.contents);
    CHECK(probe.timeSinceFirstResume > 0);
    probe.paused = YES;
    CHECK(probe.isPaused && probe.framesPerSecond == 0);
}

extern void glResolveMultisampleFramebufferAPPLE(void);

static void resolveTest(void) {
    GLint max = 0;
    glGetIntegerv(GL_MAX_SAMPLES, &max);
    if (max < 2) return;
    GLuint fbo[2], buffers[2];
    glGenFramebuffers(2, fbo);
    glGenRenderbuffers(2, buffers);
    for (int i = 0; i < 2; i++) {
        glBindFramebuffer(GL_FRAMEBUFFER, fbo[i]);
        glBindRenderbuffer(GL_RENDERBUFFER, buffers[i]);
        if (!i) glRenderbufferStorageMultisample(GL_RENDERBUFFER, 2, GL_RGBA8, 11, 7);
        else glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 11, 7);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, buffers[i]);
        CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
        glClearColor(i, 1 - i, 0, 1);
        glClear(GL_COLOR_BUFFER_BIT);
    }
    glBindFramebuffer(GL_READ_FRAMEBUFFER, fbo[0]);
    glResolveMultisampleFramebufferAPPLE();
    GLint binding = 0;
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &binding);
    CHECK((GLuint)binding == buffers[1]);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, fbo[1]);
    uint8_t sample[4] = {0};
    glReadPixels(10, 6, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, sample);
    CHECK(sample[0] == 0 && sample[1] == 255 && sample[3] == 255);
    glDeleteFramebuffers(2, fbo);
    glDeleteRenderbuffers(2, buffers);
    CHECK(glGetError() == GL_NO_ERROR);
}

static void drawableTest(EAGLContext *context) {
    CAEAGLLayer *layer = [CAEAGLLayer layer];
    layer.bounds = CGRectMake(0, 0, 12, 8);
    layer.contentsScale = 2;
    layer.drawableProperties = @{kEAGLDrawablePropertyColorFormat: kEAGLColorFormatRGBA8,
                                 kEAGLDrawablePropertyRetainedBacking: @YES};
    GLuint buffer = 0, fbo = 0;
    glGenRenderbuffers(1, &buffer);
    glBindRenderbuffer(GL_RENDERBUFFER, buffer);
    CHECK(![context presentRenderbuffer:GL_RENDERBUFFER]);
    CHECK([context renderbufferStorage:GL_RENDERBUFFER fromDrawable:layer]);
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, buffer);
    CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    glClearColor(0, 1, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    CHECK([context presentRenderbuffer:GL_RENDERBUFFER]);
    GLint current = 0;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &current);
    CHECK((GLuint)current == fbo);
    CGImageRef image = (__bridge CGImageRef)layer.contents;
    CHECK(image && CGImageGetWidth(image) == 24 && CGImageGetHeight(image) == 16);
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
    CHECK(CFDataGetBytePtr(data)[1] == 255);
    CFRelease(data);
    CHECK([context renderbufferStorage:GL_RENDERBUFFER fromDrawable:nil]);
    CHECK(![context presentRenderbuffer:GL_RENDERBUFFER]);
    glDeleteRenderbuffers(1, &buffer);
    glDeleteFramebuffers(1, &fbo);
    CHECK(glGetError() == GL_NO_ERROR);
}

static void viewTest(EAGLContext *context) {
    DrawProbe *probe = [DrawProbe new];
    GLKView *view = [[GLKView alloc] initWithFrame:CGRectMake(0, 0, 13, 7) context:context];
    view.contentScaleFactor = 2;
    view.delegate = probe;
    view.drawableDepthFormat = GLKViewDrawableDepthFormat24;
    view.drawableStencilFormat = GLKViewDrawableStencilFormat8;
    [view bindDrawable];
    CHECK(view.drawableWidth == 26 && view.drawableHeight == 14);
    CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    glPixelStorei(GL_PACK_ALIGNMENT, 8);
    UIImage *image = view.snapshot;
    CHECK(probe.count == 1 && CGImageGetWidth(image.CGImage) == 26 && image.size.height == 7);
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image.CGImage));
    const UInt8 *bytes = CFDataGetBytePtr(data);
    CHECK(bytes[0] == 255 && bytes[2] == 0 && bytes[13 * CGImageGetBytesPerRow(image.CGImage) + 2] == 255);
    CFRelease(data);
    GLint pack = 0;
    glGetIntegerv(GL_PACK_ALIGNMENT, &pack);
    CHECK(pack == 8);
    glPixelStorei(GL_PACK_ALIGNMENT, 4);
    view.bounds = CGRectMake(0, 0, 9, 6);
    [view display];
    CHECK(probe.count == 2 && view.drawableWidth == 18 && view.drawableHeight == 12);
    GLint samples = 0;
    glGetIntegerv(GL_MAX_SAMPLES, &samples);
    if (samples >= 4) {
        view.drawableMultisample = GLKViewDrawableMultisample4X;
        UIImage *resolved = view.snapshot;
        CHECK(resolved && probe.count == 3 && CGImageGetWidth(resolved.CGImage) == 18);
        glGetIntegerv(GL_SAMPLES, &samples);
        CHECK(samples == 4);
    }
    [view deleteDrawable];
    CHECK(!view.drawableWidth && !view.drawableHeight && glGetError() == GL_NO_ERROR);
}

static void planeTest(CVOpenGLESTextureCacheRef cache, OSType pixel) {
    CVPixelBufferRef buffer = NULL;
    CHECK(CVPixelBufferCreate(NULL, 18, 10, pixel, NULL, &buffer) == 0);
    CHECK(CVPixelBufferGetPlaneCount(buffer) == 2);
    CHECK(CVPixelBufferLockBaseAddress(buffer, 0) == 0);
    for (size_t i = 0; i < 2; ++i) {
        uint8_t *bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
        bytes[0] = i ? 71 : 52;
        bytes[1] = 83;
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    CVOpenGLESTextureRef texture = NULL;
    CHECK(CVOpenGLESTextureCacheCreateTextureFromImage(NULL, cache, buffer, NULL, GL_TEXTURE_2D,
          GL_RG, 9, 5, GL_RG, GL_UNSIGNED_BYTE, 2, &texture) != 0 && !texture);
    CHECK(CVOpenGLESTextureCacheCreateTextureFromImage(NULL, cache, buffer, NULL, GL_TEXTURE_2D,
          GL_RG, 18, 10, GL_RG, GL_UNSIGNED_BYTE, 1, &texture) != 0 && !texture);
    for (size_t i = 0; i < 2; ++i) {
        GLenum format = i ? GL_RG : GL_RED;
        GLsizei w = (GLsizei)CVPixelBufferGetWidthOfPlane(buffer, i);
        GLsizei h = (GLsizei)CVPixelBufferGetHeightOfPlane(buffer, i);
        CHECK(CVOpenGLESTextureCacheCreateTextureFromImage(NULL, cache, buffer, NULL, GL_TEXTURE_2D,
              format, w, h, format, GL_UNSIGNED_BYTE, i, &texture) == 0);
        GLuint fbo = 0;
        glGenFramebuffers(1, &fbo);
        glBindFramebuffer(GL_FRAMEBUFFER, fbo);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, CVOpenGLESTextureGetName(texture), 0);
        CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
        uint8_t color[4] = {0};
        glReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, color);
        CHECK(color[0] == (i ? 71 : 52) && color[1] == (i ? 83 : 0));
        glClearColor(1, 0, 0, 1);
        glClear(GL_COLOR_BUFFER_BIT);
        glFinish();
        CHECK(glGetError() == GL_NO_ERROR);
        CHECK(CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) == 0);
        uint8_t *bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
        size_t offset = CVPixelBufferGetBytesPerRowOfPlane(buffer, i) * (h - 1) + (w - 1) * (i + 1);
        CHECK(bytes[offset] == 255 && (!i || bytes[offset + 1] == 0));
        if (!i) CHECK(((uint8_t *)CVPixelBufferGetBaseAddressOfPlane(buffer, 1))[0] == 71);
        CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
        glDeleteFramebuffers(1, &fbo);
        CFRelease(texture);
    }
    CVPixelBufferRelease(buffer);
}

// A cache may be used on a worker while the rendering context is current
// elsewhere. Both an empty thread and an unrelated context must survive.
static CVOpenGLESTextureRef workerTexture(CVOpenGLESTextureCacheRef cache, CVPixelBufferRef pixels) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block CVOpenGLESTextureRef result = NULL;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            EAGLContext *previous = EAGLContext.currentContext;
            EAGLContext *other = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
            CHECK(other);
            for (int i = 0; i < 2; ++i) {
                EAGLContext *expected = i ? other : nil;
                CHECK([EAGLContext setCurrentContext:expected]);
                CHECK(!CVOpenGLESTextureCacheCreateTextureFromImage(NULL, cache, pixels, NULL, GL_TEXTURE_2D,
                      GL_RGBA, 17, 9, GL_RGBA, GL_UNSIGNED_BYTE, 0, &result));
                CHECK(result && EAGLContext.currentContext == expected);
                if (!i) { CFRelease(result); result = NULL; }
            }
            CHECK([EAGLContext setCurrentContext:previous]);
        }
        dispatch_semaphore_signal(done);
    });
    CHECK(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
    return result;
}

void ipaDeviceGraphics(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (device && [device newCommandQueue])
        CHECK([device supportsFeatureSet:MTLFeatureSet_iOS_GPUFamily1_v3]);
    EAGLContext *context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES3];
    CHECK(context && [EAGLContext setCurrentContext:context]);
    CHECK([EAGLContext currentContext] == context);
    unsigned int major = 0, minor = 42;
    EAGLGetVersion(&major, &minor);
    CHECK(major == EAGL_MAJOR_VERSION && minor == EAGL_MINOR_VERSION);
    CFBundleRef gl = CFBundleGetBundleWithIdentifier(CFSTR("com.apple.opengles"));
    CHECK(gl && CFBundleGetBundleWithIdentifier(CFSTR("com.apple.CoreFoundation")));
    void (*clearColor)(GLfloat, GLfloat, GLfloat, GLfloat) =
        CFBundleGetFunctionPointerForName(gl, CFSTR("glClearColor"));
    CHECK(clearColor);
    clearColor(.5f, .25f, 0, 1);
    GLfloat rgba[4];
    glGetFloatv(GL_COLOR_CLEAR_VALUE, rgba);
    CHECK(rgba[0] == .5f && rgba[1] == .25f && rgba[2] == 0 && rgba[3] == 1);
    CFArrayRef names = (__bridge CFArrayRef)@[@"glGenVertexArraysOES", @"glFinish", @"glNoSuchFunction"];
    void *functions[3] = {NULL, NULL, (void *)1};
    CFBundleGetFunctionPointersForNames(gl, names, functions);
    CHECK(functions[0] && functions[1] && !functions[2]);
    CFBundleRef absent = CFBundleGetBundleWithIdentifier(CFSTR("dev.local.ArmBridge.MissingFramework"));
    CHECK(!absent && !CFBundleGetFunctionPointerForName(absent, CFSTR("glClearColor")));
    CFBundleGetFunctionPointersForNames(absent, names, functions);
    CHECK(!functions[0] && !functions[1] && !functions[2]);
    GLuint array = 0;
    glGenVertexArraysOES(1, &array);
    glBindVertexArrayOES(array);
    CHECK(array && glIsVertexArrayOES(array));
    glDeleteVertexArraysOES(1, &array);
    CHECK(!glIsVertexArrayOES(array));
    CVOpenGLESTextureCacheRef cache = NULL;
    CHECK(CVOpenGLESTextureCacheCreate(NULL, NULL, context, NULL, &cache) == kCVReturnSuccess);
    CVPixelBufferRef pixels = NULL;
    CHECK(CVPixelBufferCreate(NULL, 17, 9, kCVPixelFormatType_32BGRA, NULL, &pixels) == 0);
    CHECK(CVPixelBufferLockBaseAddress(pixels, 0) == 0);
    uint8_t *base = CVPixelBufferGetBaseAddress(pixels);
    base[0] = 255; base[1] = 0; base[2] = 0; base[3] = 255;
    CVPixelBufferUnlockBaseAddress(pixels, 0);
    CVOpenGLESTextureRef texture = NULL;
    CHECK(CVOpenGLESTextureCacheCreateTextureFromImage(NULL, cache, pixels, NULL, GL_TEXTURE_2D,
          GL_RGBA, 16, 9, GL_RGBA, GL_UNSIGNED_BYTE, 0, &texture) != 0 && !texture);
    texture = workerTexture(cache, pixels);
    CHECK(EAGLContext.currentContext == context);
    CHECK(CVOpenGLESTextureGetTarget(texture) == GL_TEXTURE_2D);
    GLfloat ll[2], lr[2], ur[2], ul[2];
    CVOpenGLESTextureGetCleanTexCoords(texture, ll, lr, ur, ul);
    CHECK(CVOpenGLESTextureIsFlipped(texture) == CVImageBufferIsFlipped(pixels));
    CHECK(ll[0] == 0 && lr[0] == 1 && ur[0] == 1 && ul[0] == 0);
    CHECK(ll[1] == lr[1] && ul[1] == ur[1] && ll[1] != ul[1]);
    GLuint framebuffer = 0;
    glGenFramebuffers(1, &framebuffer);
    glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, CVOpenGLESTextureGetName(texture), 0);
    CHECK(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE);
    uint8_t color[4] = {0};
    glReadPixels(0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, color);
    CHECK(color[0] == 0 && color[2] == 255);
    glClearColor(1, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glFlush();
    CHECK(glGetError() == GL_NO_ERROR);
    CHECK(CVPixelBufferLockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly) == 0);
    base = CVPixelBufferGetBaseAddress(pixels);
    uint8_t *last = base + CVPixelBufferGetBytesPerRow(pixels) * 8 + 16 * 4;
    CHECK(last[0] == 0 && last[2] == 255 && last[3] == 255);
    CVPixelBufferUnlockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly);
    glDeleteFramebuffers(1, &framebuffer);
    CFRelease(texture);
    CVPixelBufferRelease(pixels);
    CVOpenGLESTextureCacheFlush(cache, 0);
    planeTest(cache, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
    planeTest(cache, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    CFRelease(cache);
    resolveTest();
    drawableTest(context);
    viewTest(context);
    CHECK([EAGLContext setCurrentContext:nil] && ![EAGLContext currentContext]);
}
