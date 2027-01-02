// Native integration test for the optional GL-to-Metal path. Exercise the
// actual compute pipeline, shader inputs, fallback and GL state restoration.
#import "../Sources/DeviceGL.h"
#import <Metal/Metal.h>
#include <assert.h>
#include <unistd.h>

static GLuint compileShader(GLenum type, const char *source) {
    GLuint shader=glCreateShader(type);
    glShaderSource(shader,1,&source,NULL);
    glCompileShader(shader);
    GLint ok=0;
    glGetShaderiv(shader,GL_COMPILE_STATUS,&ok);
    assert(ok);
    return shader;
}

int main(void) { @autoreleasepool {
    EAGLContext *context=[[EAGLContext alloc] initWithAPI:3];
    assert(context && [EAGLContext setCurrentContext:context]);
    GLuint program=glCreateProgram();
    glAttachShader(program,compileShader(GL_VERTEX_SHADER,
        "#version 410 core\nin vec2 xy; in vec2 st; out vec2 sampleAt;"
        "void main(){gl_Position=vec4(xy,0.0,1.0); sampleAt=st;}"));
    glAttachShader(program,compileShader(GL_FRAGMENT_SHADER,
        "#version 410 core\nin vec2 sampleAt; uniform sampler2D paint; uniform vec4 tint;"
        "out vec4 result; void main(){result=texture(paint,sampleAt)*tint;}"));
    glBindAttribLocation(program,0,"xy");
    glBindAttribLocation(program,1,"st");
    glLinkProgram(program);
    ABMetalPrepare(context,program);
    glUseProgram(program);
    glUniform1i(glGetUniformLocation(program,"paint"),0);
    GLint tint=glGetUniformLocation(program,"tint");
    glUniform4f(tint,1,1,1,1);

    GLuint vao,vbo,fb,tex[2];
    GLfloat quad[]={-1,-1,0,0, 1,-1,1,0, -1,1,0,1, 1,1,1,1};
    glGenVertexArrays(1,&vao);
    glBindVertexArray(vao);
    glGenBuffers(1,&vbo);
    glBindBuffer(GL_ARRAY_BUFFER,vbo);
    glBufferData(GL_ARRAY_BUFFER,sizeof quad,quad,GL_STATIC_DRAW);
    for (int i=0;i<2;i++) {
        glVertexAttribPointer(i,2,GL_FLOAT,0,16,(void *)(uintptr_t)(8*i));
        glEnableVertexAttribArray(i);
    }
    glGenTextures(2,tex);
    GLubyte colors[]={255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,255,255};
    glBindTexture(GL_TEXTURE_2D,tex[1]);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,64,32,0,GL_RGBA,GL_UNSIGNED_BYTE,NULL);
    glGenFramebuffers(1,&fb);
    glBindFramebuffer(GL_FRAMEBUFFER,fb);
    glFramebufferTexture2D(GL_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,GL_TEXTURE_2D,tex[1],0);
    glViewport(0,0,64,32);
    glBindTexture(GL_TEXTURE_2D,tex[0]);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,2,2,0,GL_RGBA,GL_UNSIGNED_BYTE,colors);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
    glPixelStorei(GL_PACK_ALIGNMENT,8);
    glActiveTexture(GL_TEXTURE2);
    glBindBuffer(GL_ARRAY_BUFFER,0);
    assert(glGetError()==GL_NO_ERROR);
#define DRAW() ABMetalDraw(context,tex[1],64,32,GL_TRIANGLE_STRIP,0,4)
    double deadline=CFAbsoluteTimeGetCurrent()+8;
    while(!DRAW()) {
        assert(CFAbsoluteTimeGetCurrent()<deadline && glGetError()==GL_NO_ERROR);
        usleep(10000);
    }
    glUniform4f(tint,.5f,1,1,1);
    colors[8]=255;
    glActiveTexture(GL_TEXTURE0);
    glTexSubImage2D(GL_TEXTURE_2D,0,0,0,2,2,GL_RGBA,GL_UNSIGNED_BYTE,colors);
    glActiveTexture(GL_TEXTURE2);
    assert(DRAW());
    GLint v;
    glGetIntegerv(GL_ACTIVE_TEXTURE,&v); assert(v==GL_TEXTURE2);
    glGetIntegerv(GL_TEXTURE_BINDING_2D,&v); assert(v==0);
    glGetIntegerv(GL_ARRAY_BUFFER_BINDING,&v); assert(v==0);
    glGetIntegerv(GL_PACK_ALIGNMENT,&v); assert(v==8);
    GLubyte out[32][64][4];
    glReadPixels(0,0,64,32,GL_RGBA,GL_UNSIGNED_BYTE,out);
    for (int y=0;y<32;y++) for(int x=0;x<64;x++) {
        int idx=4*((y/16)*2+x/32);
        for(int c=0;c<4;c++) {
            int expected=colors[idx+c];
            if (c==0 && expected) expected=128;
            assert(abs(out[y][x][c]-expected)<=1);
        }
    }
    // Reuse the same pipeline while changing the sampler, then switch
    // back. The left edge wraps to the far side only in repeat mode.
    for (int step=0; step<3; step++) {
        glActiveTexture(GL_TEXTURE0);
        GLenum filter=step==2 ? GL_NEAREST : GL_LINEAR;
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,filter);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,filter);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,step==1 ? GL_CLAMP_TO_EDGE : GL_REPEAT);
        glActiveTexture(GL_TEXTURE2);
        assert(DRAW());
        glReadPixels(0,0,64,32,GL_RGBA,GL_UNSIGNED_BYTE,out);
        assert(abs(out[8][0][1]-(step==0 ? 124 : 0))<=2);
        assert(abs(out[8][31][1]-(step==2 ? 0 : 124))<=2);
    }
    // Video planes often need row padding for a linear Metal texture.
    // Change the source format without changing the destination, refresh
    // the lower row, and verify both data and caller-owned transfer state.
    glUniform4f(tint,1,1,1,1);
    for (int channels=1; channels<=2; ++channels) {
        GLenum format = channels == 1 ? GL_RED : GL_RG;
        GLubyte data[] = {31,47,79,113,137,149,223,241};
        glActiveTexture(GL_TEXTURE0);
        glPixelStorei(GL_UNPACK_ALIGNMENT,1);
        glTexImage2D(GL_TEXTURE_2D,0,channels==1 ? GL_R8 : GL_RG8,2,2,0,format,GL_UNSIGNED_BYTE,data);
        glActiveTexture(GL_TEXTURE2);
        for (int update=0; update<2; ++update) {
            if (update) {
                data[2*channels]=191;
                glActiveTexture(GL_TEXTURE0);
                glTexSubImage2D(GL_TEXTURE_2D,0,0,1,2,1,format,GL_UNSIGNED_BYTE,data+2*channels);
                glActiveTexture(GL_TEXTURE2);
            }
            glPixelStorei(GL_PACK_ROW_LENGTH,83);
            assert(DRAW());
            glGetIntegerv(GL_PACK_ROW_LENGTH,&v); assert(v==83);
            glPixelStorei(GL_PACK_ROW_LENGTH,0);
            glReadPixels(0,0,64,32,GL_RGBA,GL_UNSIGNED_BYTE,out);
            for (int y=0;y<32;y++) for(int x=0;x<64;x++) {
                int index = (y/16*2+x/32)*channels;
                assert(out[y][x][0] == data[index]);
                assert(out[y][x][1] == (channels==2 ? data[index+1] : 0));
                assert(out[y][x][2] == 0 && out[y][x][3] == 255);
            }
        }
    }
    glEnable(GL_BLEND);
    assert(!DRAW());
    glDisable(GL_BLEND);
    glBindTexture(GL_TEXTURE_2D,tex[1]);
    glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,128,64,0,GL_RGBA,GL_UNSIGNED_BYTE,NULL);
    assert(!DRAW());
    assert(glGetError()==GL_NO_ERROR);
    printf("PASS: Metal composite, input refresh, state and fallback on %s\n",
           MTLCreateSystemDefaultDevice().name.UTF8String);
    return 0;
}}
