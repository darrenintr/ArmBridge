// Device ES 1.x uses signed 16.16 values. Keep the legacy desktop GL
// declarations separate from GL3, which does not have a matrix stack.
#define GL_SILENCE_DEPRECATION 1
#include <OpenGL/gl.h>
#include <stdint.h>
#include <math.h>

#define AB_CROP_RECT 0x8B9D
extern void hao_ipa_glTexParameterfv(GLenum, GLenum, const GLfloat *);
extern void hao_ipa_glGetTexParameterfv(GLenum, GLenum, GLfloat *);
extern void hao_ipa_glGetTexParameteriv(GLenum, GLenum, GLint *);
typedef int32_t Fixed;
static GLfloat real(Fixed x) { return x / 65536.0f; }
static Fixed fixed(GLdouble x) {
    if (isnan(x)) return 0;
    return (Fixed)fmin(INT32_MAX, fmax(INT32_MIN, round(x * 65536.0)));
}

void glAlphaFuncx(GLenum func, Fixed ref) { glAlphaFunc(func, real(ref)); }
void glClearColorx(Fixed r, Fixed g, Fixed b, Fixed a) { glClearColor(real(r), real(g), real(b), real(a)); }
void glClearDepthx(Fixed depth) { glClearDepth(real(depth)); }
void glColor4x(Fixed r, Fixed g, Fixed b, Fixed a) { glColor4f(real(r), real(g), real(b), real(a)); }
void glDepthRangex(Fixed near, Fixed far) { glDepthRange(real(near), real(far)); }
void glLineWidthx(Fixed width) { glLineWidth(real(width)); }
void glMultiTexCoord4x(GLenum unit, Fixed s, Fixed t, Fixed r, Fixed q) {
    glMultiTexCoord4f(unit, real(s), real(t), real(r), real(q));
}
void glNormal3x(Fixed x, Fixed y, Fixed z) { glNormal3f(real(x), real(y), real(z)); }
void glPointSizex(Fixed size) { glPointSize(real(size)); }
void glPolygonOffsetx(Fixed factor, Fixed units) { glPolygonOffset(real(factor), real(units)); }
void glRotatex(Fixed angle, Fixed x, Fixed y, Fixed z) { glRotatef(real(angle), real(x), real(y), real(z)); }
void glSampleCoveragex(Fixed value, GLboolean invert) { glSampleCoverage(real(value), invert); }
void glScalex(Fixed x, Fixed y, Fixed z) { glScalef(real(x), real(y), real(z)); }
void glTranslatex(Fixed x, Fixed y, Fixed z) { glTranslatef(real(x), real(y), real(z)); }

void glLoadMatrixx(const Fixed *m) {
    GLfloat values[16];
    for (int i = 0; i < 16; ++i) values[i] = real(m[i]);
    glLoadMatrixf(values);
}
void glMultMatrixx(const Fixed *m) {
    GLfloat values[16];
    for (int i = 0; i < 16; ++i) values[i] = real(m[i]);
    glMultMatrixf(values);
}

void glFrustumf(GLfloat l, GLfloat r, GLfloat b, GLfloat t, GLfloat n, GLfloat f) { glFrustum(l, r, b, t, n, f); }
void glOrthof(GLfloat l, GLfloat r, GLfloat b, GLfloat t, GLfloat n, GLfloat f) { glOrtho(l, r, b, t, n, f); }
void glFrustumx(Fixed l, Fixed r, Fixed b, Fixed t, Fixed n, Fixed f) {
    glFrustum(real(l), real(r), real(b), real(t), real(n), real(f));
}
void glOrthox(Fixed l, Fixed r, Fixed b, Fixed t, Fixed n, Fixed f) {
    glOrtho(real(l), real(r), real(b), real(t), real(n), real(f));
}
void glClipPlanef(GLenum plane, const GLfloat *eq) {
    const GLdouble values[] = {eq[0], eq[1], eq[2], eq[3]};
    glClipPlane(plane, values);
}
void glClipPlanex(GLenum plane, const Fixed *eq) {
    const GLdouble values[] = {real(eq[0]), real(eq[1]), real(eq[2]), real(eq[3])};
    glClipPlane(plane, values);
}
void glGetClipPlanef(GLenum plane, GLfloat *eq) {
    GLdouble values[4] = {0};
    glGetClipPlane(plane, values);
    for (int i = 0; i < 4; ++i) eq[i] = values[i];
}
void glGetClipPlanex(GLenum plane, Fixed *eq) {
    GLdouble values[4] = {0};
    glGetClipPlane(plane, values);
    for (int i = 0; i < 4; ++i) eq[i] = fixed(values[i]);
}

// Only numeric parameters use 16.16. Enum and boolean parameters retain
// their integer token (e.g. GL_LINEAR, GL_MODULATE, GL_EXP or GL_TRUE).
static int components(GLenum pname) {
    switch (pname) {
    case GL_AMBIENT: case GL_DIFFUSE: case GL_AMBIENT_AND_DIFFUSE:
    case GL_SPECULAR: case GL_EMISSION: case GL_POSITION:
    case GL_LIGHT_MODEL_AMBIENT: case GL_FOG_COLOR: case GL_TEXTURE_ENV_COLOR:
    case AB_CROP_RECT: case GL_TEXTURE_BORDER_COLOR:
        return 4;
    case GL_SPOT_DIRECTION: case GL_POINT_DISTANCE_ATTENUATION:
        return 3;
    default: return 1;
    }
}

static int token(GLenum pname) {
    switch (pname) {
    case GL_FOG_MODE: case GL_LIGHT_MODEL_TWO_SIDE: case GL_TEXTURE_ENV_MODE:
    case GL_TEXTURE_MAG_FILTER: case GL_TEXTURE_MIN_FILTER:
    case GL_TEXTURE_WRAP_S: case GL_TEXTURE_WRAP_T: case GL_GENERATE_MIPMAP:
    case GL_COMBINE_RGB: case GL_COMBINE_ALPHA: case GL_COORD_REPLACE:
    case GL_SRC0_RGB: case GL_SRC1_RGB: case GL_SRC2_RGB:
    case GL_SRC0_ALPHA: case GL_SRC1_ALPHA: case GL_SRC2_ALPHA:
    case GL_OPERAND0_RGB: case GL_OPERAND1_RGB: case GL_OPERAND2_RGB:
    case GL_OPERAND0_ALPHA: case GL_OPERAND1_ALPHA: case GL_OPERAND2_ALPHA:
        return 1;
    default: return 0;
    }
}

static GLfloat parameter(GLenum pname, Fixed value) {
    return token(pname) ? (GLfloat)value : real(value);
}

#define PARAMETER(name) \
    void name##x(GLenum pname, Fixed value) { name##f(pname, parameter(pname, value)); } \
    void name##xv(GLenum pname, const Fixed *values) { \
        GLfloat v[4] = {0}; \
        for (int i = 0; i < components(pname); ++i) v[i] = parameter(pname, values[i]); \
        name##fv(pname, v); \
    }
PARAMETER(glFog)
PARAMETER(glLightModel)
PARAMETER(glPointParameter)
#undef PARAMETER

#define OBJECT_PARAMETER(name) \
    void gl##name##x(GLenum object, GLenum pname, Fixed value) { \
        gl##name##f(object, pname, parameter(pname, value)); \
    } \
    void gl##name##xv(GLenum object, GLenum pname, const Fixed *values) { \
        GLfloat v[4] = {0}; \
        for (int i = 0; i < components(pname); ++i) v[i] = parameter(pname, values[i]); \
        gl##name##fv(object, pname, v); \
    } \
    void glGet##name##xv(GLenum object, GLenum pname, Fixed *values) { \
        GLfloat v[4] = {0}; \
        glGet##name##fv(object, pname, v); \
        for (int i = 0; i < components(pname); ++i) values[i] = token(pname) ? (Fixed)v[i] : fixed(v[i]); \
    }
OBJECT_PARAMETER(Light)
OBJECT_PARAMETER(Material)
OBJECT_PARAMETER(TexEnv)
#define glTexParameterfv hao_ipa_glTexParameterfv
#define glGetTexParameterfv hao_ipa_glGetTexParameterfv
OBJECT_PARAMETER(TexParameter)
#undef glTexParameterfv
#undef glGetTexParameterfv
#undef OBJECT_PARAMETER

// glGetFixedv accepts both continuous quantities and integer state. Keep
// identifiers, bit masks and variable-length format lists on the integer
// path, and size each floating-point query before converting its result.
void glGetFixedv(GLenum pname, Fixed *out) {
    int size;
    switch (pname) {
    case GL_MODELVIEW_MATRIX: case GL_PROJECTION_MATRIX: case GL_TEXTURE_MATRIX:
        size = 16; break;
    case GL_COLOR_CLEAR_VALUE: case GL_CURRENT_COLOR: case GL_CURRENT_TEXTURE_COORDS:
    case GL_FOG_COLOR: case GL_LIGHT_MODEL_AMBIENT:
        size = 4; break;
    case GL_CURRENT_NORMAL: case GL_POINT_DISTANCE_ATTENUATION:
        size = 3; break;
    case GL_ALIASED_LINE_WIDTH_RANGE: case GL_ALIASED_POINT_SIZE_RANGE:
    case GL_SMOOTH_LINE_WIDTH_RANGE: case GL_SMOOTH_POINT_SIZE_RANGE: case GL_DEPTH_RANGE:
        size = 2; break;
    case GL_ALPHA_TEST_REF: case GL_DEPTH_CLEAR_VALUE:
    case GL_FOG_DENSITY: case GL_FOG_START: case GL_FOG_END:
    case GL_LINE_WIDTH: case GL_POINT_SIZE: case GL_POINT_SIZE_MIN:
    case GL_POINT_SIZE_MAX: case GL_POINT_FADE_THRESHOLD_SIZE:
    case GL_POLYGON_OFFSET_FACTOR: case GL_POLYGON_OFFSET_UNITS:
    case GL_SAMPLE_COVERAGE_VALUE:
        size = 1; break;
    default:
        glGetIntegerv(pname, out);
        return;
    }
    GLfloat values[16] = {0};
    glGetFloatv(pname, values);
    for (int i = 0; i < size; ++i) out[i] = fixed(values[i]);
}

// OES_draw_texture takes window coordinates. Use the legacy GL pipeline so
// the current color, texture environment, alpha/depth tests, blending and
// scissor all participate. Texture matrices and lighting do not.
void glDrawTexfOES(GLfloat x, GLfloat y, GLfloat z, GLfloat w, GLfloat h) {
    if (!(w > 0 && h > 0)) {
        glViewport(0,0,-1,0); // INVALID_VALUE without modifying the viewport
        return;
    }
    GLint vp[4], units, planes;
    glGetIntegerv(GL_VIEWPORT,vp);
    glGetIntegerv(GL_MAX_TEXTURE_UNITS,&units);
    glGetIntegerv(GL_MAX_CLIP_PLANES,&planes);
    if (!vp[2] || !vp[3]) return;
    if (units > 32) units=32;
    struct { GLfloat s,t,ds,dt; GLboolean on; } coords[32]={0};
    glPushAttrib(GL_CURRENT_BIT | GL_ENABLE_BIT | GL_TRANSFORM_BIT | GL_TEXTURE_BIT | GL_FOG_BIT);
    glDisable(GL_CULL_FACE);
    glDisable(GL_LIGHTING);
    for (GLint i=0;i<planes;i++) glDisable(GL_CLIP_PLANE0+i);
    glFogi(GL_FOG_COORD_SRC, GL_FOG_COORD);
    glFogCoordf(0);
    glMatrixMode(GL_PROJECTION);
    glPushMatrix();
    glLoadIdentity();
    glOrtho(vp[0],(double)vp[0]+vp[2],vp[1],(double)vp[1]+vp[3],-1,1);
    glMatrixMode(GL_MODELVIEW);
    glPushMatrix();
    glLoadIdentity();
    glMatrixMode(GL_TEXTURE);
    for (GLint i=0;i<units;i++) {
        glActiveTexture(GL_TEXTURE0+i);
        if (!glIsEnabled(GL_TEXTURE_2D)) continue;
        GLint width=0,height=0,crop[4]={0};
        glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_WIDTH,&width);
        glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_HEIGHT,&height);
        if (!width || !height) continue;
        hao_ipa_glGetTexParameteriv(GL_TEXTURE_2D,AB_CROP_RECT,crop);
        coords[i].s=(GLfloat)crop[0]/width;
        coords[i].t=(GLfloat)crop[1]/height;
        coords[i].ds=(GLfloat)crop[2]/width;
        coords[i].dt=(GLfloat)crop[3]/height;
        coords[i].on=GL_TRUE;
        glPushMatrix();
        glLoadIdentity();
    }
    z=1-2*fmaxf(0,fminf(1,z));
    glBegin(GL_TRIANGLE_STRIP);
    for (int k=0;k<4;k++) {
        int u=k&1,v=k>>1;
        for (GLint i=0;i<units;i++) if (coords[i].on)
            glMultiTexCoord2f(GL_TEXTURE0+i,coords[i].s+coords[i].ds*u,coords[i].t+coords[i].dt*v);
        glVertex3f(x+w*u,y+h*v,z);
    }
    glEnd();
    for (GLint i=0;i<units;i++) if (coords[i].on) {
        glActiveTexture(GL_TEXTURE0+i);
        glPopMatrix();
    }
    glMatrixMode(GL_MODELVIEW);
    glPopMatrix();
    glMatrixMode(GL_PROJECTION);
    glPopMatrix();
    glPopAttrib();
}

#define DRAW_TEX(suffix,T,convert) \
    void glDrawTex##suffix##OES(T x,T y,T z,T w,T h) { \
        glDrawTexfOES(convert(x),convert(y),convert(z),convert(w),convert(h)); \
    } \
    void glDrawTex##suffix##vOES(const T *v) { \
        glDrawTex##suffix##OES(v[0],v[1],v[2],v[3],v[4]); \
    }
DRAW_TEX(s,GLshort,(GLfloat))
DRAW_TEX(i,GLint,(GLfloat))
DRAW_TEX(x,Fixed,real)
#undef DRAW_TEX
void glDrawTexfvOES(const GLfloat *v) { glDrawTexfOES(v[0],v[1],v[2],v[3],v[4]); }
