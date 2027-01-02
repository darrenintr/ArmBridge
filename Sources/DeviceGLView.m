// The desktop GLKit image has the math API but no UIKit drawables.
#import "DeviceGL.h"
#import <UIKit/UIApplication.h>
#import <UIKit/UIImage.h>
#import <UIKit/UIViewController.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

@class GLKView;
@protocol GLKViewDelegate <NSObject>
- (void)glkView:(GLKView *)view drawInRect:(CGRect)rect;
@end

@interface GLKView : UIView
@property(nonatomic, weak) id<GLKViewDelegate> delegate;
@property(nonatomic, strong) EAGLContext *context;
@property(nonatomic, readonly) NSInteger drawableWidth, drawableHeight;
@property(nonatomic) GLint drawableColorFormat, drawableDepthFormat, drawableStencilFormat, drawableMultisample;
@property(nonatomic) BOOL enableSetNeedsDisplay;
- (void)display;
@end

// Read into owned memory. Guest pack state must never turn a CPU pointer
// into a buffer offset or let the driver write beyond the allocated rows.
static UIImage *readImage(GLsizei w, GLsizei h, CGFloat scale) {
    if (w <= 0 || h <= 0 || (size_t)w * h > SIZE_MAX / 4) return nil;
    size_t stride = (size_t)w * 4;
    NSMutableData *data = [NSMutableData dataWithLength:stride * h];
    NSMutableData *row = [NSMutableData dataWithLength:stride];
    if (!data || !row) return nil;
    GLint buffer, length, rows, pixels, alignment;
    glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &buffer);
    glGetIntegerv(GL_PACK_ROW_LENGTH, &length);
    glGetIntegerv(GL_PACK_SKIP_ROWS, &rows);
    glGetIntegerv(GL_PACK_SKIP_PIXELS, &pixels);
    glGetIntegerv(GL_PACK_ALIGNMENT, &alignment);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    glPixelStorei(GL_PACK_ROW_LENGTH, 0);
    glPixelStorei(GL_PACK_SKIP_ROWS, 0);
    glPixelStorei(GL_PACK_SKIP_PIXELS, 0);
    glPixelStorei(GL_PACK_ALIGNMENT, 4);
    uint8_t *base = data.mutableBytes;
    glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, base);
    glPixelStorei(GL_PACK_ALIGNMENT, alignment);
    glPixelStorei(GL_PACK_SKIP_PIXELS, pixels);
    glPixelStorei(GL_PACK_SKIP_ROWS, rows);
    glPixelStorei(GL_PACK_ROW_LENGTH, length);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, buffer);
    for (GLsizei y = 0; y < h / 2; y++) {
        uint8_t *a = base + y * stride, *b = base + (h - y - 1) * stride;
        memcpy(row.mutableBytes, a, stride);
        memcpy(a, b, stride);
        memcpy(b, row.bytes, stride);
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    if (!provider) return nil;
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    if (!rgb) { CGDataProviderRelease(provider); return nil; }
    CGImageRef image = CGImageCreate(w, h, 8, 32, stride, rgb, kCGImageAlphaLast | kCGBitmapByteOrder32Big,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    UIImage *result = image ? [UIImage imageWithCGImage:image scale:scale orientation:UIImageOrientationUp] : nil;
    if (image) CGImageRelease(image);
    CGColorSpaceRelease(rgb);
    CGDataProviderRelease(provider);
    return result;
}

// CAEAGLLayer is supplied by QuartzCore on this Catalyst target. Keep a
// weak mapping in each context, since renderbuffer names are GL objects.
@protocol EAGLDrawable
@property(nonatomic, copy) NSDictionary *drawableProperties;
@end

@interface EAGLContext (Drawable)
- (BOOL)renderbufferStorage:(NSUInteger)target fromDrawable:(CALayer<EAGLDrawable> *)layer;
- (BOOL)presentRenderbuffer:(NSUInteger)target;
@end

@implementation EAGLContext (Drawable)
- (NSMapTable<NSNumber *, CALayer *> *)ab_drawables {
    static char key;
    NSMapTable *table = objc_getAssociatedObject(self, &key);
    if (!table) {
        table = [NSMapTable strongToWeakObjectsMapTable];
        objc_setAssociatedObject(self, &key, table, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return table;
}
- (BOOL)renderbufferStorage:(NSUInteger)target fromDrawable:(CALayer<EAGLDrawable> *)layer {
    if (target != GL_RENDERBUFFER || EAGLContext.currentContext != self) return NO;
    GLint name = 0;
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &name);
    if (!name) return NO;
    NSMapTable *table = self.ab_drawables;
    [table removeObjectForKey:@(name)];
    if (!layer) {
        glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, 0, 0);
        return YES;
    }
    if (![layer isKindOfClass:CALayer.class] || ![layer respondsToSelector:@selector(drawableProperties)]) return NO;
    CGFloat w = round(layer.bounds.size.width * layer.contentsScale);
    CGFloat h = round(layer.bounds.size.height * layer.contentsScale);
    GLint max = 0;
    glGetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &max);
    if (!(w > 0 && h > 0 && w <= max && h <= max)) return NO;
    NSString *format = layer.drawableProperties[kEAGLDrawablePropertyColorFormat];
    GLenum storage = GL_RGBA8;
    if ([format isEqual:kEAGLColorFormatSRGBA8]) storage = GL_SRGB8_ALPHA8;
    else if ([format isEqual:kEAGLColorFormatRGB565]) storage = GL_RGB5;
    else if (format && ![format isEqual:kEAGLColorFormatRGBA8]) return NO;
    glRenderbufferStorage(GL_RENDERBUFFER, storage, (GLsizei)w, (GLsizei)h);
    GLint width = 0, height = 0;
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH, &width);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_HEIGHT, &height);
    if (width != w || height != h) return NO;
    [table setObject:layer forKey:@(name)];
    return YES;
}
- (BOOL)presentRenderbuffer:(NSUInteger)target {
    if (target != GL_RENDERBUFFER || EAGLContext.currentContext != self) return NO;
    GLint name = 0, w = 0, h = 0, old = 0;
    glGetIntegerv(GL_RENDERBUFFER_BINDING, &name);
    CALayer *layer = [self.ab_drawables objectForKey:@(name)];
    if (!layer || !name) return NO;
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_WIDTH, &w);
    glGetRenderbufferParameteriv(GL_RENDERBUFFER, GL_RENDERBUFFER_HEIGHT, &h);
    if (w <= 0 || h <= 0) return NO;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &old);
    GLuint fbo = 0;
    glGenFramebuffers(1, &fbo);
    if (!fbo) return NO;
    glBindFramebuffer(GL_READ_FRAMEBUFFER, fbo);
    glFramebufferRenderbuffer(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, name);
    UIImage *image = nil;
    if (glCheckFramebufferStatus(GL_READ_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE)
        image = readImage(w, h, layer.contentsScale);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, old);
    glDeleteFramebuffers(1, &fbo);
    if (!image) return NO;
    void (^present)(void) = ^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.contents = (__bridge id)image.CGImage;
        [CATransaction commit];
    };
    if (NSThread.isMainThread) present();
    else dispatch_async(dispatch_get_main_queue(), present);
    return YES;
}
@end

static GLuint attachBuffer(GLenum attachment, GLenum format, GLsizei w, GLsizei h, GLsizei samples) {
    GLuint buffer = 0;
    glGenRenderbuffers(1, &buffer);
    glBindRenderbuffer(GL_RENDERBUFFER, buffer);
    if (samples) glRenderbufferStorageMultisample(GL_RENDERBUFFER, samples, format, w, h);
    else glRenderbufferStorage(GL_RENDERBUFFER, format, w, h);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER, attachment, GL_RENDERBUFFER, buffer);
    return buffer;
}

@implementation GLKView {
    GLuint _fbo, _color, _depth, _resolve, _resolvedColor;
    GLsizei _width, _height;
    GLint _formats[4];
    BOOL _drawing;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) _enableSetNeedsDisplay = YES;
    return self;
}
- (instancetype)initWithFrame:(CGRect)frame context:(EAGLContext *)context {
    if ((self = [self initWithFrame:frame])) _context = context;
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)decoder {
    if ((self = [super initWithCoder:decoder])) _enableSetNeedsDisplay = YES;
    return self;
}
- (NSInteger)drawableWidth { return _width; }
- (NSInteger)drawableHeight { return _height; }
- (void)setContext:(EAGLContext *)context {
    if (_context == context) return;
    [self deleteDrawable];
    _context = context;
    [self setNeedsDisplay];
}
- (void)dealloc { [self deleteDrawable]; }
- (void)deleteDrawable {
    if (!_fbo) return;
    CGLContextObj old = CGLGetCurrentContext();
    if (CGLSetCurrentContext(_context.cgl)) return;
    GLuint buffers[] = {_color, _depth, _resolvedColor}, fbos[] = {_fbo, _resolve};
    glDeleteFramebuffers(2, fbos);
    glDeleteRenderbuffers(3, buffers);
    _width = _height = _fbo = _color = _depth = _resolve = _resolvedColor = 0;
    CGLSetCurrentContext(old);
}
- (void)bindDrawable {
    if (!_context || ![EAGLContext setCurrentContext:_context]) return;
    CGFloat width = round(self.bounds.size.width * self.contentScaleFactor);
    CGFloat height = round(self.bounds.size.height * self.contentScaleFactor);
    GLint limit = 0;
    glGetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &limit);
    if (!(width > 0 && height > 0 && width <= limit && height <= limit)) {
        [self deleteDrawable];
        return;
    }
    GLint formats[] = {_drawableColorFormat, _drawableDepthFormat, _drawableStencilFormat, _drawableMultisample};
    if (width != _width || height != _height || memcmp(_formats, formats, sizeof formats)) [self deleteDrawable];
    if (!_fbo) {
        memcpy(_formats, formats, sizeof formats);
        _width = width;
        _height = height;
        GLenum color = _drawableColorFormat == 2 ? GL_SRGB8_ALPHA8 : _drawableColorFormat == 1 ? GL_RGB5 : GL_RGBA8;
        GLsizei samples = _drawableMultisample ? 4 : 0;
        if (samples) {
            glGenFramebuffers(1, &_resolve);
            glBindFramebuffer(GL_FRAMEBUFFER, _resolve);
            _resolvedColor = attachBuffer(GL_COLOR_ATTACHMENT0, color, _width, _height, 0);
        }
        glGenFramebuffers(1, &_fbo);
        if (samples && (!_resolvedColor || glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)) {
            [self deleteDrawable];
            return;
        }
        glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
        _color = attachBuffer(GL_COLOR_ATTACHMENT0, color, _width, _height, samples);
        if (_drawableStencilFormat)
            _depth = attachBuffer(GL_DEPTH_STENCIL_ATTACHMENT, GL_DEPTH24_STENCIL8, _width, _height, samples);
        else if (_drawableDepthFormat)
            _depth = attachBuffer(GL_DEPTH_ATTACHMENT, _drawableDepthFormat == 1 ? GL_DEPTH_COMPONENT16 : GL_DEPTH_COMPONENT24,
                                  _width, _height, samples);
        if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
            [self deleteDrawable];
            return;
        }
    }
    glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
    glViewport(0, 0, _width, _height);
}
- (void)drawRect:(CGRect)rect { [_delegate glkView:self drawInRect:rect]; }
- (UIImage *)render {
    if (_drawing || !_context) return nil;
    [self bindDrawable];
    if (!_fbo || EAGLContext.currentContext != _context) return nil;
    _drawing = YES;
    @try { [self drawRect:self.bounds]; }
    @finally { _drawing = NO; }
    if (!_fbo || ![EAGLContext setCurrentContext:_context]) return nil;
    glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
    if (_resolve) {
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, _resolve);
        GLboolean scissor = glIsEnabled(GL_SCISSOR_TEST);
        glDisable(GL_SCISSOR_TEST);
        glBlitFramebuffer(0, 0, _width, _height, 0, 0, _width, _height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
        if (scissor) glEnable(GL_SCISSOR_TEST);
        glBindFramebuffer(GL_FRAMEBUFFER, _resolve);
    }
    UIImage *image = readImage(_width, _height, self.contentScaleFactor);
    if (_resolve) glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
    return image;
}
- (UIImage *)snapshot { return [self render]; }
- (void)display {
    UIImage *image = [self render];
    if (image) self.layer.contents = (__bridge id)image.CGImage;
}
- (void)displayLayer:(CALayer *)layer { if (_enableSetNeedsDisplay) [self display]; }
@end

@class GLKViewController;
@protocol GLKViewControllerDelegate <NSObject>
- (void)glkViewControllerUpdate:(GLKViewController *)controller;
@optional
- (void)glkViewController:(GLKViewController *)controller willPause:(BOOL)pause;
@end

@interface GLKViewController : UIViewController <GLKViewDelegate>
@property(nonatomic, weak) id<GLKViewControllerDelegate> delegate;
@property(nonatomic) NSInteger preferredFramesPerSecond;
@property(nonatomic, readonly) NSInteger framesPerSecond, framesDisplayed;
@property(nonatomic, getter=isPaused) BOOL paused;
@property(nonatomic) BOOL pauseOnWillResignActive, resumeOnDidBecomeActive;
- (void)tick:(CADisplayLink *)link;
@end

// CADisplayLink retains its target, and the run loop retains the link.
@interface ABGLTick : NSObject
@property(nonatomic, weak) GLKViewController *owner;
@end
@implementation ABGLTick
- (void)frame:(CADisplayLink *)link { [self.owner tick:link]; }
@end

@implementation GLKViewController {
    CADisplayLink *_link;
    BOOL _visible, _inactive;
    CFTimeInterval _first, _resume, _updateTime, _drawTime;
}
- (void)setupDisplay {
    _preferredFramesPerSecond = 30;
    _pauseOnWillResignActive = _resumeOnDidBecomeActive = YES;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(resign:) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(activate:) name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (instancetype)initWithNibName:(NSString *)name bundle:(NSBundle *)bundle {
    if ((self = [super initWithNibName:name bundle:bundle])) [self setupDisplay];
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) [self setupDisplay];
    return self;
}
- (void)dealloc {
    [_link invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)loadView {
    if (self.nibName) [super loadView];
    else self.view = [[GLKView alloc] initWithFrame:CGRectZero];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self.view isKindOfClass:GLKView.class]) {
        GLKView *view = (GLKView *)self.view;
        if (!view.delegate) view.delegate = self;
        view.enableSetNeedsDisplay = NO;
    }
}
- (void)refreshLink {
    if (!_visible || _paused) {
        [_link invalidate];
        _link = nil;
        _framesPerSecond = 0;
    } else if (!_link) {
        ABGLTick *target = [ABGLTick new];
        target.owner = self;
        _link = [CADisplayLink displayLinkWithTarget:target selector:@selector(frame:)];
        _link.preferredFramesPerSecond = _preferredFramesPerSecond;
        _resume = CACurrentMediaTime();
        if (!_first) _first = _resume;
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _visible = YES;
    [self refreshLink];
}
- (void)viewWillDisappear:(BOOL)animated {
    _visible = NO;
    [self refreshLink];
    [super viewWillDisappear:animated];
}
- (void)setPreferredFramesPerSecond:(NSInteger)fps {
    if (fps <= 0) return;
    _preferredFramesPerSecond = fps;
    _link.preferredFramesPerSecond = fps;
}
- (void)setPaused:(BOOL)paused {
    if (_paused == paused) return;
    if ([_delegate respondsToSelector:@selector(glkViewController:willPause:)])
        [_delegate glkViewController:self willPause:paused];
    _paused = paused;
    [self refreshLink];
}
- (void)resign:(NSNotification *)note {
    if (_pauseOnWillResignActive && !_paused) {
        _inactive = YES;
        self.paused = YES;
    }
}
- (void)activate:(NSNotification *)note {
    if (_inactive && _resumeOnDidBecomeActive) self.paused = NO;
    _inactive = NO;
}
- (NSTimeInterval)timeSinceFirstResume { return _first ? CACurrentMediaTime() - _first : 0; }
- (NSTimeInterval)timeSinceLastResume { return _resume ? CACurrentMediaTime() - _resume : 0; }
- (NSTimeInterval)timeSinceLastUpdate { return _updateTime ? CACurrentMediaTime() - _updateTime : 0; }
- (NSTimeInterval)timeSinceLastDraw { return _drawTime ? CACurrentMediaTime() - _drawTime : 0; }
- (void)update {}
- (void)glkView:(GLKView *)view drawInRect:(CGRect)rect {}
- (void)tick:(CADisplayLink *)link {
    if (_paused || link != _link || ![self.view isKindOfClass:GLKView.class]) return;
    GLKView *view = (GLKView *)self.view;
    if (!view.context || ![EAGLContext setCurrentContext:view.context]) return;
    [_delegate glkViewControllerUpdate:self];
    [self update];
    _updateTime = CACurrentMediaTime();
    if (_paused || link != _link) return;
    [view display];
    if (view.drawableWidth && view.drawableHeight) {
        CFTimeInterval now = CACurrentMediaTime();
        if (_drawTime >= _resume && now > _drawTime) _framesPerSecond = lround(1 / (now - _drawTime));
        _drawTime = now;
        ++_framesDisplayed;
    }
}
@end
