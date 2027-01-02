#import <Foundation/Foundation.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES1/gl.h>
#import <OpenGLES/ES1/glext.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "ES1 failed at %d: %s\n", __LINE__, #expr); exit(21); } } while (0)
static void drawTextureTest(void) {
    GLuint fbo, color, tex;
    glGenFramebuffersOES(1,&fbo);
    glBindFramebufferOES(GL_FRAMEBUFFER_OES,fbo);
    glGenTextures(1,&color);
    glBindTexture(GL_TEXTURE_2D,color);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,4,2,0,GL_RGBA,GL_UNSIGNED_BYTE,NULL);
    glFramebufferTexture2DOES(GL_FRAMEBUFFER_OES,GL_COLOR_ATTACHMENT0_OES,GL_TEXTURE_2D,color,0);
    CHECK(glCheckFramebufferStatusOES(GL_FRAMEBUFFER_OES)==GL_FRAMEBUFFER_COMPLETE_OES);
    glViewport(0,0,4,2);
    glGenTextures(1,&tex);
    glBindTexture(GL_TEXTURE_2D,tex);
    const GLubyte input[]={255,0,0,255,0,255,0,255};
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA,2,1,0,GL_RGBA,GL_UNSIGNED_BYTE,input);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
    glEnable(GL_TEXTURE_2D);
    GLint crop[]={2,0,-2,1}, actual[4]={0};
    glTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_CROP_RECT_OES,crop);
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_CROP_RECT_OES,actual);
    CHECK(!memcmp(crop,actual,sizeof crop));
    glMatrixMode(GL_TEXTURE);
    glScalef(0,0,0);
    const GLfixed box[]={0,0,0,4<<16,2<<16};
    GLshort shortBox[]={0,0,0,4,2};
    GLint intBox[]={0,0,0,4,2};
    GLfloat floatBox[]={0,0,0,4,2};
    glDrawTexsOES(0,0,0,4,2);
    glDrawTexsvOES(shortBox);
    glDrawTexiOES(0,0,0,4,2);
    glDrawTexivOES(intBox);
    glDrawTexfOES(0,0,0,4,2);
    glDrawTexfvOES(floatBox);
    glDrawTexxOES(0,0,0,4<<16,2<<16);
    glDrawTexxvOES(box);
    GLubyte result[16]={0};
    glReadPixels(0,0,4,1,GL_RGBA,GL_UNSIGNED_BYTE,result);
    CHECK(result[0]==0 && result[1]==255 && result[12]==255 && result[13]==0);
    GLint matrix=0;
    glGetIntegerv(GL_MATRIX_MODE,&matrix);
    CHECK(matrix==GL_TEXTURE && glGetError()==GL_NO_ERROR);
    glLoadIdentity();
    glMatrixMode(GL_MODELVIEW);
    glDrawTexiOES(0,0,0,0,2);
    CHECK(glGetError()==GL_INVALID_VALUE);
    glDisable(GL_TEXTURE_2D);
    glBindFramebufferOES(GL_FRAMEBUFFER_OES,0);
    glDeleteFramebuffersOES(1,&fbo);
    glDeleteTextures(1,&tex);
    glDeleteTextures(1,&color);
}

void ipaFixedGraphics(void) {
    EAGLContext *previous = EAGLContext.currentContext;
    EAGLContext *context = [[EAGLContext alloc] initWithAPI:kEAGLRenderingAPIOpenGLES1];
    CHECK(context && [EAGLContext setCurrentContext:context]);
    GLfixed m[16] = {0};
    m[0] = m[5] = m[10] = m[15] = 65536;
    glMatrixMode(GL_MODELVIEW);
    glLoadMatrixx(m);
    glTranslatex(32768, -65536, 0);
    glScalex(131072, 65536, 32768);
    GLfloat matrix[16];
    glGetFloatv(GL_MODELVIEW_MATRIX, matrix);
    CHECK(matrix[0] == 2 && matrix[10] == .5 && matrix[12] == .5 && matrix[13] == -1);
    GLfixed queried[17] = {0};
    queried[16] = 777;
    glGetFixedv(GL_MODELVIEW_MATRIX, queried);
    CHECK(queried[0] == 131072 && queried[12] == 32768 && queried[13] == -65536 && queried[16] == 777);
    glGetFixedv(GL_MATRIX_MODE, queried);
    CHECK(queried[0] == GL_MODELVIEW);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();
    glOrthof(-1, 1, -2, 2, -4, 4);
    glGetFloatv(GL_PROJECTION_MATRIX, matrix);
    CHECK(matrix[0] == 1 && matrix[5] == .5 && matrix[10] == -.25);
    glClearColorx(16384, 32768, 0, 65536);
    GLfloat color[4];
    glGetFloatv(GL_COLOR_CLEAR_VALUE, color);
    CHECK(color[0] == .25 && color[1] == .5 && color[3] == 1);
    GLfixed four[4] = {16384, 32768, 0, 65536}, values[5] = {0, 0, 0, 0, -7};
    glLightModelx(GL_LIGHT_MODEL_TWO_SIDE, GL_TRUE);
    glLightModelxv(GL_LIGHT_MODEL_AMBIENT, four);
    glLightx(GL_LIGHT0, GL_SPOT_EXPONENT, 2 * 65536);
    glGetLightxv(GL_LIGHT0, GL_SPOT_EXPONENT, values);
    CHECK(values[0] == 131072 && values[1] == 0);
    glLightxv(GL_LIGHT0, GL_DIFFUSE, four);
    glGetLightxv(GL_LIGHT0, GL_DIFFUSE, values);
    CHECK(!memcmp(four, values, sizeof four) && values[4] == -7);
    glMaterialx(GL_FRONT_AND_BACK, GL_SHININESS, 65536);
    glMaterialxv(GL_FRONT_AND_BACK, GL_AMBIENT, four);
    glGetMaterialxv(GL_FRONT, GL_AMBIENT, values);
    CHECK(!memcmp(four, values, sizeof four) && values[4] == -7);
    glTexEnvx(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_REPLACE);
    glGetTexEnvxv(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, values);
    CHECK(values[0] == GL_REPLACE);
    glTexEnvxv(GL_TEXTURE_ENV, GL_TEXTURE_ENV_COLOR, four);
    glGetTexEnvxv(GL_TEXTURE_ENV, GL_TEXTURE_ENV_COLOR, values);
    CHECK(!memcmp(four, values, sizeof four) && values[4] == -7);
    glTexParameterx(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glGetTexParameterxv(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, values);
    CHECK(values[0] == GL_LINEAR);
    GLfixed filter = GL_NEAREST;
    glTexParameterxv(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, &filter);
    glGetTexParameterxv(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, values);
    CHECK(values[0] == GL_NEAREST);
    glPointParameterx(GL_POINT_SIZE_MIN, 32768);
    GLfixed attenuation[] = {65536, 0, 0};
    glPointParameterxv(GL_POINT_DISTANCE_ATTENUATION, attenuation);
    glFogx(GL_FOG_MODE, GL_LINEAR);
    glFogxv(GL_FOG_COLOR, four);
    glGetFloatv(GL_FOG_COLOR, color);
    CHECK(color[0] == .25 && color[1] == .5 && color[3] == 1);
    CHECK(glGetError() == GL_NO_ERROR);
    drawTextureTest();
    CHECK([EAGLContext setCurrentContext:previous]);
}
