#pragma once
#define GL_SILENCE_DEPRECATION 1
#import <Foundation/Foundation.h>
#import <OpenGL/OpenGL.h>
#import <OpenGL/gl3.h>

@class EAGLSharegroup;
@interface EAGLContext : NSObject
@property(nonatomic, readonly) CGLContextObj cgl;
@property(nonatomic, readonly) EAGLSharegroup *sharegroup;
@property(nonatomic, readonly) NSUInteger API;
@property(nonatomic, copy) NSString *debugLabel;
@property(nonatomic, getter=isMultiThreaded) BOOL multiThreaded;
+ (EAGLContext *)currentContext;
+ (BOOL)setCurrentContext:(EAGLContext *)context;
- (instancetype)initWithAPI:(NSUInteger)api;
@end

extern NSString *const kEAGLDrawablePropertyColorFormat;
extern NSString *const kEAGLDrawablePropertyRetainedBacking;
extern NSString *const kEAGLColorFormatRGBA8;
extern NSString *const kEAGLColorFormatRGB565;
extern NSString *const kEAGLColorFormatSRGBA8;

void ABMetalPrepare(EAGLContext *context, GLuint program);
BOOL ABMetalDraw(EAGLContext *context, GLuint dest, int width, int height, GLenum mode, GLint first, GLsizei count);
