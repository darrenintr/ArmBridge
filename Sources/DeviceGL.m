// Offscreen EAGL contexts for iPhoneOS code in the Intel Catalyst host.
// Keep native GL dispatch and object sharing in the system CGL implementation.
#import "DeviceGL.h"
#import <CoreVideo/CoreVideo.h>
#import <Metal/Metal.h>
#import <OpenGL/CGLRenderers.h>
#import <dlfcn.h>
#import <objc/runtime.h>

void EAGLGetVersion(unsigned int *major, unsigned int *minor) {
    if (major) *major = 1;
    if (minor) *minor = 0;
}

NSString *const kEAGLDrawablePropertyColorFormat = @"EAGLDrawablePropertyColorFormat";
NSString *const kEAGLDrawablePropertyRetainedBacking = @"EAGLDrawablePropertyRetainedBacking";
NSString *const kEAGLColorFormatRGBA8 = @"RGBA8";
NSString *const kEAGLColorFormatRGB565 = @"RGB565";
NSString *const kEAGLColorFormatSRGBA8 = @"SRGBA8";

// The system Metal-backed CGL renderer requires packed swizzle support
// even for a clear. Without it that renderer raises an Objective-C exception
// or returns black frames. Select the system software GL implementation
// before creating the sharegroup, without modifying the Metal driver.
static BOOL needsSoftwareGL(void) {
    static dispatch_once_t once;
    static BOOL fallback;
    dispatch_once(&once, ^{
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                     width:4 height:4 mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        id<MTLTexture> texture = [MTLCreateSystemDefaultDevice() newTextureWithDescriptor:desc];
        fallback = texture && ![texture respondsToSelector:NSSelectorFromString(@"swizzleKey")];
    });
    return fallback;
}

@class ABPixelTexture;
@interface EAGLSharegroup : NSObject
@property(nonatomic, copy) NSString *debugLabel;
@property(nonatomic, readonly) CGLContextObj root;
@property(nonatomic, readonly) NSUInteger api;
@property(nonatomic, readonly) NSMapTable<NSNumber *, ABPixelTexture *> *textures;
@end

@implementation EAGLSharegroup
- (instancetype)initWithAPI:(NSUInteger)api {
    if (!(self = [super init])) return nil;
    _api = api;
    _textures = [NSMapTable strongToWeakObjectsMapTable];
    CGLPixelFormatAttribute attrs[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)(api >= 3 ? kCGLOGLPVersion_GL4_Core : kCGLOGLPVersion_Legacy),
        kCGLPFAAllowOfflineRenderers, needsSoftwareGL() ? kCGLPFARendererID : 0,
        (CGLPixelFormatAttribute)kCGLRendererGenericFloatID, 0
    };
    CGLPixelFormatObj format = NULL;
    GLint count = 0;
    if (CGLChoosePixelFormat(attrs, &format, &count) || !format) return nil;
    CGLError error = CGLCreateContext(format, NULL, &_root);
    CGLReleasePixelFormat(format);
    return error ? nil : self;
}
- (void)dealloc { if (_root) CGLReleaseContext(_root); }
@end

static void syncFramebuffer(GLuint next);
static char videoCacheKey;

@implementation EAGLContext
- (instancetype)initWithAPI:(NSUInteger)api sharegroup:(EAGLSharegroup *)group {
    if (!(self = [super init]) || api < 1 || api > 3) return nil;
    _API = api;
    _sharegroup = group ?: [[EAGLSharegroup alloc] initWithAPI:api];
    if (_sharegroup.api != api) return nil;
    CGLContextObj root = _sharegroup.root;
    if (!root || CGLCreateContext(CGLGetPixelFormat(root), root, &_cgl)) return nil;
    return self;
}
- (instancetype)initWithAPI:(NSUInteger)api { return [self initWithAPI:api sharegroup:nil]; }
- (void)dealloc { if (_cgl) CGLReleaseContext(_cgl); }

static NSString *const currentKey = @"dev.local.ArmBridge.EAGLContext";
+ (BOOL)setCurrentContext:(EAGLContext *)context {
    if (CGLGetCurrentContext() != context.cgl) syncFramebuffer(0);
    if (CGLSetCurrentContext(context.cgl)) return NO;
    NSThread.currentThread.threadDictionary[currentKey] = context;
    return YES;
}
+ (EAGLContext *)currentContext {
    EAGLContext *current = NSThread.currentThread.threadDictionary[currentKey];
    return current.cgl == CGLGetCurrentContext() ? current : nil;
}
@end

// Apple desktop GL only accepts rectangle targets for CGLTexImageIOSurface2D.
// For the iOS GL_TEXTURE_2D contract, stage one pixel plane at a time and
// copy rendered pixels back at the guest's flush point. No global GL hooks.
@interface ABPixelTexture : NSObject
@property(nonatomic, strong) EAGLContext *context;
@property(nonatomic) CVPixelBufferRef buffer;
@property(nonatomic) GLuint name;
@property(nonatomic) GLenum layout;
@property(nonatomic) GLint storage;
@property(nonatomic) size_t plane, bytesPerPixel;
@end

@implementation ABPixelTexture
- (void)dealloc {
    if (_name) {
        EAGLSharegroup *group = _context.sharegroup;
        @synchronized (group) {
            CGLContextObj previous = CGLGetCurrentContext();
            if (previous) CGLRetainContext(previous);
            if (!CGLSetCurrentContext(group.root)) {
                glDeleteTextures(1, &_name);
                glFlush();
                CGLSetCurrentContext(previous);
            }
            if (previous) CGLReleaseContext(previous);
        }
    }
    if (_buffer) CVPixelBufferRelease(_buffer);
}

// Save pixel transfer state as callers can bind a PBO or use a non-default
// stride. Nothing may interpret a CPU address as a buffer offset.
- (CVReturn)transferToBuffer:(BOOL)readback {
    CVPixelBufferLockFlags flags = readback ? 0 : kCVPixelBufferLock_ReadOnly;
    CVReturn result = CVPixelBufferLockBaseAddress(_buffer, flags);
    if (result != kCVReturnSuccess) return result;
    BOOL planar = CVPixelBufferIsPlanar(_buffer);
    void *bytes = planar ? CVPixelBufferGetBaseAddressOfPlane(_buffer, _plane) : CVPixelBufferGetBaseAddress(_buffer);
    size_t stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(_buffer, _plane) : CVPixelBufferGetBytesPerRow(_buffer);
    size_t width = planar ? CVPixelBufferGetWidthOfPlane(_buffer, _plane) : CVPixelBufferGetWidth(_buffer);
    size_t height = planar ? CVPixelBufferGetHeightOfPlane(_buffer, _plane) : CVPixelBufferGetHeight(_buffer);
    if (!bytes || stride % _bytesPerPixel || stride / _bytesPerPixel < width || stride / _bytesPerPixel > INT_MAX) {
        CVPixelBufferUnlockBaseAddress(_buffer, flags);
        return kCVReturnInvalidPixelBufferAttributes;
    }
    GLenum pbo = readback ? GL_PIXEL_PACK_BUFFER : GL_PIXEL_UNPACK_BUFFER;
    GLenum length = readback ? GL_PACK_ROW_LENGTH : GL_UNPACK_ROW_LENGTH;
    GLenum rows = readback ? GL_PACK_SKIP_ROWS : GL_UNPACK_SKIP_ROWS;
    GLenum pixels = readback ? GL_PACK_SKIP_PIXELS : GL_UNPACK_SKIP_PIXELS;
    GLenum align = readback ? GL_PACK_ALIGNMENT : GL_UNPACK_ALIGNMENT;
    GLint bound, buffer, oldLength, oldRows, oldPixels, oldAlign;
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &bound);
    glGetIntegerv(readback ? GL_PIXEL_PACK_BUFFER_BINDING : GL_PIXEL_UNPACK_BUFFER_BINDING, &buffer);
    glGetIntegerv(length, &oldLength);
    glGetIntegerv(rows, &oldRows);
    glGetIntegerv(pixels, &oldPixels);
    glGetIntegerv(align, &oldAlign);
    glBindBuffer(pbo, 0);
    glBindTexture(GL_TEXTURE_2D, _name);
    glPixelStorei(length, (GLint)(stride / _bytesPerPixel));
    glPixelStorei(rows, 0);
    glPixelStorei(pixels, 0);
    glPixelStorei(align, 1);
    if (readback) {
        GLint w = 0, h = 0;
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, &w);
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_HEIGHT, &h);
        if ((size_t)w == width && (size_t)h == height) glGetTexImage(GL_TEXTURE_2D, 0, _layout, GL_UNSIGNED_BYTE, bytes);
        else result = kCVReturnInvalidSize;
    } else {
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexImage2D(GL_TEXTURE_2D, 0, _storage, (GLsizei)width, (GLsizei)height, 0, _layout, GL_UNSIGNED_BYTE, bytes);
        GLint allocated = 0;
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, &allocated);
        if ((size_t)allocated != width) result = kCVReturnAllocationFailed;
    }
    glPixelStorei(align, oldAlign);
    glPixelStorei(pixels, oldPixels);
    glPixelStorei(rows, oldRows);
    glPixelStorei(length, oldLength);
    glBindTexture(GL_TEXTURE_2D, bound);
    glBindBuffer(pbo, buffer);
    CVPixelBufferUnlockBaseAddress(_buffer, flags);
    return result;
}
@end

CVReturn CVOpenGLESTextureCacheCreate(CFAllocatorRef allocator, CFDictionaryRef attributes,
                                     EAGLContext *context, CFDictionaryRef textureAttributes, CFTypeRef *out) {
    (void)allocator; (void)attributes; (void)textureAttributes;
    if (!out) return kCVReturnInvalidArgument;
    *out = NULL;
    if (![context isKindOfClass:EAGLContext.class] || !context.cgl) return kCVReturnInvalidArgument;
    objc_setAssociatedObject(context, &videoCacheKey, @YES, OBJC_ASSOCIATION_RETAIN);
    *out = CFBridgingRetain(context);
    return kCVReturnSuccess;
}

CVReturn CVOpenGLESTextureCacheCreateTextureFromImage(CFAllocatorRef allocator, CFTypeRef cache,
        CVImageBufferRef image, CFDictionaryRef attributes, GLenum target, GLint internal,
        GLsizei width, GLsizei height, GLenum format, GLenum type, size_t plane, CFTypeRef *out) {
    (void)allocator; (void)attributes;
    if (!out) return kCVReturnInvalidArgument;
    *out = NULL;
    EAGLContext *context = (__bridge EAGLContext *)cache;
    if (![context isKindOfClass:EAGLContext.class] || !image ||
        CFGetTypeID(image) != CVPixelBufferGetTypeID()) return kCVReturnInvalidArgument;
    BOOL planar = CVPixelBufferIsPlanar(image);
    if (plane >= (planar ? CVPixelBufferGetPlaneCount(image) : 1)) return kCVReturnInvalidArgument;
    size_t w = planar ? CVPixelBufferGetWidthOfPlane(image, plane) : CVPixelBufferGetWidth(image);
    size_t h = planar ? CVPixelBufferGetHeightOfPlane(image, plane) : CVPixelBufferGetHeight(image);
    if (width <= 0 || height <= 0 || (size_t)width != w || (size_t)height != h) return kCVReturnInvalidSize;
    if (target != GL_TEXTURE_2D || type != GL_UNSIGNED_BYTE) return kCVReturnInvalidPixelFormat;
    OSType pixel = CVPixelBufferGetPixelFormatType(image);
    ABPixelTexture *texture = [ABPixelTexture new];
    if (pixel == kCVPixelFormatType_32BGRA || pixel == kCVPixelFormatType_32RGBA) {
        if ((internal != GL_RGBA && internal != GL_RGBA8) || (format != GL_RGBA && format != GL_BGRA))
            return kCVReturnInvalidPixelFormat;
        texture.layout = pixel == kCVPixelFormatType_32BGRA ? GL_BGRA : GL_RGBA;
        texture.storage = GL_RGBA8;
        texture.bytesPerPixel = 4;
    } else {
        BOOL nv12 = pixel == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                    pixel == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        if (!nv12 && pixel != kCVPixelFormatType_OneComponent8 && pixel != kCVPixelFormatType_TwoComponent8)
            return kCVReturnInvalidPixelFormat;
        BOOL pair = nv12 ? plane == 1 : pixel == kCVPixelFormatType_TwoComponent8;
        texture.layout = pair ? GL_RG : GL_RED;
        texture.storage = pair ? GL_RG8 : GL_R8;
        texture.bytesPerPixel = pair ? 2 : 1;
        if (format != texture.layout || (internal != (GLint)texture.layout && internal != texture.storage))
            return kCVReturnInvalidPixelFormat;
    }
    texture.plane = plane;
    texture.context = context;
    texture.buffer = CVPixelBufferRetain(image);
    // A worker may have no current context, or a different sharegroup.
    // Use the group's private CGL root, never take the render context
    // away from another thread. Publish writes before returning the name.
    EAGLSharegroup *group = context.sharegroup;
    @synchronized (group) {
        CGLContextObj previous = CGLGetCurrentContext();
        BOOL switchContext = EAGLContext.currentContext.sharegroup != group;
        if (switchContext && previous) CGLRetainContext(previous);
        @try {
            if (switchContext && CGLSetCurrentContext(group.root)) return kCVReturnError;
            GLuint name = 0;
            glGenTextures(1, &name);
            if (!name) return kCVReturnAllocationFailed;
            texture.name = name;
            CVReturn result = [texture transferToBuffer:NO];
            if (result) return result;
            if (switchContext) glFlush();
            [group.textures setObject:texture forKey:@(name)];
        } @finally {
            if (switchContext) {
                CGLSetCurrentContext(previous);
                if (previous) CGLReleaseContext(previous);
            }
        }
    }
    *out = CFBridgingRetain(texture);
    return kCVReturnSuccess;
}

GLuint CVOpenGLESTextureGetName(ABPixelTexture *texture) { return texture.name; }
GLenum CVOpenGLESTextureGetTarget(ABPixelTexture *texture) { return texture ? GL_TEXTURE_2D : 0; }
// The upload preserves the source row order in GL storage.
Boolean CVOpenGLESTextureIsFlipped(ABPixelTexture *texture) { return texture.buffer && CVImageBufferIsFlipped(texture.buffer); }
void CVOpenGLESTextureGetCleanTexCoords(ABPixelTexture *texture, GLfloat ll[2], GLfloat lr[2],
                                       GLfloat ur[2], GLfloat ul[2]) {
    CVPixelBufferRef image = texture.buffer;
    if (!image || !ll || !lr || !ur || !ul) return;
    CGRect rect = CVImageBufferGetCleanRect(image);
    CGFloat w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image);
    ll[0] = ul[0] = CGRectGetMinX(rect) / w;
    lr[0] = ur[0] = CGRectGetMaxX(rect) / w;
    BOOL flipped = CVImageBufferIsFlipped(image);
    ll[1] = lr[1] = flipped ? 1 - CGRectGetMinY(rect) / h : CGRectGetMinY(rect) / h;
    ul[1] = ur[1] = flipped ? 1 - CGRectGetMaxY(rect) / h : CGRectGetMaxY(rect) / h;
}

// Clients often restore the previous FBO (or release the context) before
// flushing. Publish the outgoing attachment while it is still identifiable.
static ABPixelTexture *colorTexture(GLuint next) {
    EAGLContext *context = EAGLContext.currentContext;
    if (!context) return nil;
    GLint fbo = 0, kind = 0, name = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
    if (!fbo || (GLuint)fbo == next) return nil;
    glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                                          GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE, &kind);
    if (kind != GL_TEXTURE) return nil;
    glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                                          GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME, &name);
    ABPixelTexture *texture;
    @synchronized (context.sharegroup) { texture = [context.sharegroup.textures objectForKey:@((GLuint)name)]; }
    return texture;
}

static void syncFramebuffer(GLuint next) {
    ABPixelTexture *texture = colorTexture(next);
    [texture transferToBuffer:YES];
}

void hao_ipa_glLinkProgram(GLuint program) {
    glLinkProgram(program);
    EAGLContext *context = EAGLContext.currentContext;
    if (context.API >= 3 && needsSoftwareGL() && objc_getAssociatedObject(context, &videoCacheKey)) {
        @autoreleasepool {
            ABMetalPrepare(context, program);
        }
    }
}

void hao_ipa_glDrawArrays(GLenum mode, GLint first, GLsizei count) {
    if (first>=0 && ((mode==GL_TRIANGLES && count==6) || (mode==GL_TRIANGLE_STRIP && count==4)) &&
        EAGLContext.currentContext.API>=3 && needsSoftwareGL()) {
        @autoreleasepool {
            ABPixelTexture *tex = colorTexture(0);
            if (tex && tex.storage==GL_RGBA8 && ABMetalDraw(EAGLContext.currentContext,tex.name,
                (int)CVPixelBufferGetWidth(tex.buffer),(int)CVPixelBufferGetHeight(tex.buffer),mode,first,count))
                return;
        }
    }
    glDrawArrays(mode,first,count);
}

void hao_ipa_glBindFramebuffer(GLenum target, GLuint framebuffer) {
    if (target == GL_FRAMEBUFFER || target == GL_DRAW_FRAMEBUFFER) syncFramebuffer(framebuffer);
    glBindFramebuffer(target, framebuffer);
}

void hao_ipa_glFlush(void) { syncFramebuffer(0); glFlush(); }
void hao_ipa_glFinish(void) { syncFramebuffer(0); glFinish(); }

// A device renderer can request its entry points through CFBundle instead
// of dyld. Resolve the system bundle first, and keep the OpenGL fallback
// scoped to guest requests for the OpenGLES framework.
static CFBundleRef desktopGL(void) {
    static CFBundleRef bundle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bundle = CFBundleGetBundleWithIdentifier(CFSTR("com.apple.opengl"));
        if (bundle) CFRetain(bundle);
    });
    return bundle;
}

CFBundleRef hao_ipa_bundle_by_id(CFStringRef identifier) {
    if (!identifier) return NULL;
    CFBundleRef result = CFBundleGetBundleWithIdentifier(identifier);
    if (!result && CFEqual(identifier, CFSTR("com.apple.opengles"))) return desktopGL();
    return result;
}

// OES_draw_texture stores a signed, integer crop per texture object. GL
// shares names between contexts in the same sharegroup, including deletion.
#define AB_CROP_RECT 0x8B9D
static NSMutableDictionary *cropRects(EAGLSharegroup *group) {
    static char key;
    NSMutableDictionary *crops = objc_getAssociatedObject(group, &key);
    if (!crops && group.api == 1) {
        crops = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(group, &key, crops, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return crops;
}

BOOL ABCropRect(GLenum target, GLenum pname, GLint *rect, BOOL write) {
    if (target != GL_TEXTURE_2D || pname != AB_CROP_RECT) return NO;
    EAGLSharegroup *group = EAGLContext.currentContext.sharegroup;
    if (group.api != 1) return NO;
    GLint name = 0;
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &name);
    @synchronized (group) {
        NSMutableDictionary *crops = cropRects(group);
        if (write) crops[@(name)] = [NSData dataWithBytes:rect length:4*sizeof(GLint)];
        else {
            memset(rect, 0, 4*sizeof(GLint));
            [crops[@(name)] getBytes:rect length:4*sizeof(GLint)];
        }
    }
    return YES;
}

void hao_ipa_glDeleteTextures(GLsizei n, const GLuint *textures) {
    EAGLSharegroup *group = EAGLContext.currentContext.sharegroup;
    if (group.api == 1 && n > 0) {
        @synchronized (group) {
            NSMutableDictionary *crops = cropRects(group);
            for (int i = 0; i < n; i++) if (textures[i]) [crops removeObjectForKey:@(textures[i])];
            glDeleteTextures(n,textures);
        }
    } else glDeleteTextures(n,textures);
}
void hao_ipa_glTexParameteriv(GLenum t, GLenum p, const GLint *v) {
    if (!ABCropRect(t,p,(GLint *)v,YES)) glTexParameteriv(t,p,v);
}
void hao_ipa_glGetTexParameteriv(GLenum t, GLenum p, GLint *v) {
    if (!ABCropRect(t,p,v,NO)) glGetTexParameteriv(t,p,v);
}
void hao_ipa_glTexParameterfv(GLenum t, GLenum p, const GLfloat *v) {
    if (p == AB_CROP_RECT && t == GL_TEXTURE_2D && EAGLContext.currentContext.API == 1) {
        GLint rect[4];
        for (int i=0;i<4;i++) rect[i]=(GLint)fmax(INT_MIN,fmin(INT_MAX,round(v[i])));
        ABCropRect(t,p,rect,YES);
    } else glTexParameterfv(t,p,v);
}
void hao_ipa_glGetTexParameterfv(GLenum t, GLenum p, GLfloat *v) {
    GLint rect[4];
    if (ABCropRect(t,p,rect,NO)) {
        for (int i=0;i<4;i++) v[i]=rect[i];
    } else glGetTexParameterfv(t,p,v);
}

static void *glFunction(CFBundleRef bundle, CFStringRef name) {
    if (!bundle || !name) return NULL;
    if (CFEqual(name, CFSTR("glBindFramebuffer")) || CFEqual(name, CFSTR("glBindFramebufferOES")))
        return hao_ipa_glBindFramebuffer;
    if (CFEqual(name, CFSTR("glDeleteTextures"))) return hao_ipa_glDeleteTextures;
    if (CFEqual(name, CFSTR("glTexParameteriv"))) return hao_ipa_glTexParameteriv;
    if (CFEqual(name, CFSTR("glTexParameterfv"))) return hao_ipa_glTexParameterfv;
    if (CFEqual(name, CFSTR("glGetTexParameteriv"))) return hao_ipa_glGetTexParameteriv;
    if (CFEqual(name, CFSTR("glGetTexParameterfv"))) return hao_ipa_glGetTexParameterfv;
    if (CFEqual(name, CFSTR("glDrawArrays"))) return hao_ipa_glDrawArrays;
    if (CFEqual(name, CFSTR("glLinkProgram"))) return hao_ipa_glLinkProgram;
    if (CFEqual(name, CFSTR("glFlush"))) return hao_ipa_glFlush;
    if (CFEqual(name, CFSTR("glFinish"))) return hao_ipa_glFinish;
    void *fn = CFBundleGetFunctionPointerForName(bundle, name);
    if (fn) return fn;
    // Only function aliases and ES 1.x adapters in the IPA executable.
    char symbol[128];
    if (!CFStringGetCString(name, symbol, sizeof symbol, kCFStringEncodingASCII) ||
        (strncmp(symbol, "gl", 2) && strcmp(symbol, "EAGLGetVersion"))) return NULL;
    return dlsym(RTLD_MAIN_ONLY, symbol);
}

bool hao_ipa_bundle_functions(CFBundleRef bundle, CFTypeRef names, void **out, bool many) {
    if (bundle && bundle != desktopGL()) return false;
    if (!out) return true;
    if (!many) *out = glFunction(bundle, names);
    else if (names) {
        CFIndex count = CFArrayGetCount(names);
        for (CFIndex i = 0; i < count; i++)
            out[i] = glFunction(bundle, CFArrayGetValueAtIndex(names, i));
    }
    return true;
}

void CVOpenGLESTextureCacheFlush(CFTypeRef cache, CVOptionFlags options) {
    (void)options;
    if (cache && (__bridge EAGLContext *)cache == EAGLContext.currentContext) hao_ipa_glFlush();
}

// APPLE_framebuffer_multisample resolves the entire multisampled color
// renderbuffer into the independently bound draw framebuffer. The viewport
// does not determine the extent of the resolve.
void glResolveMultisampleFramebufferAPPLE(void) {
    GLint kind = 0, source = 0, saved = 0, width = 0, height = 0;
    glGetFramebufferAttachmentParameteriv(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                                          GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE, &kind);
    if (kind != GL_RENDERBUFFER) return;
    glGetFramebufferAttachmentParameteriv(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                                          GL_FRAMEBUFFER_ATTACHMENT_OBJECT_NAME, &source);
    if (!source) return;
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &saved);
    glBindRenderbuffer(GL_RENDERBUFFER, (GLuint)source);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH, &width);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_HEIGHT, &height);
    glBindRenderbuffer(GL_RENDERBUFFER, (GLuint)saved);
    glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
}
