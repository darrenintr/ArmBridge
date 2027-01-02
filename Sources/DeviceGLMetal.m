// Accelerate affine, full-surface texture passes on software CGL contexts.
// GL remains the source of truth for programs, buffers, texture contents
// and sampling state. No driver hooks, shader fingerprints or app profiles.
#import "DeviceGL.h"
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <simd/simd.h>

#define LIMIT_INPUTS 4
#define LIMIT_ARGS 64
typedef struct {
    GLint location;
    int columns;
    int index;
} ABUniform;

@interface ABTexturePass : NSObject {
@public
    GLint position, uv[LIMIT_INPUTS], samplers[LIMIT_INPUTS];
    ABUniform uniforms[LIMIT_ARGS];
    int uvCount, samplerCount, uniformCount;
    id<MTLTexture> planes[LIMIT_INPUTS];
    id<MTLBuffer> linearBuffers[LIMIT_INPUTS];
    GLint planeRowPixels[LIMIT_INPUTS];
    // Two filters and two address modes per axis. Sampler states are
    // immutable and belong to the same device as the compiled pipeline.
    id<MTLSamplerState> sampling[8];
    id<MTLBuffer> pixels, params;
    id<MTLComputePipelineState> pipeline;
    id<MTLCommandQueue> queue;
    BOOL verified, rejected;
    NSMutableData *scratch;
    int checkedWidth, checkedHeight;
}
@property(atomic) BOOL ready;
@end
@implementation ABTexturePass
@end

static NSArray<NSString *> *match(NSString *text, NSString *pattern) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *r = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!r) return nil;
    NSMutableArray *captures = [NSMutableArray array];
    for (NSUInteger i = 1; i < r.numberOfRanges; i++) {
        NSRange range = [r rangeAtIndex:i];
        [captures addObject:range.location == NSNotFound ? @"" : [text substringWithRange:range]];
    }
    return captures;
}

static NSString *strip(NSString *s, NSString *pattern) {
    return [s stringByReplacingOccurrencesOfString:pattern withString:@" "
                                         options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
}

// Parse declarations and a single straight-line main. Unused defines in
// generated sources are harmless. Anything requiring preprocessing falls back.
static NSArray *shaderBody(GLuint shader, NSMutableDictionary *inputs, NSMutableDictionary *outputs,
                           NSMutableDictionary *uniforms) {
    GLint size = 0;
    glGetShaderiv(shader, GL_SHADER_SOURCE_LENGTH, &size);
    if (size < 2 || size > 16384) return nil;
    char source[16384];
    GLsizei n = 0;
    glGetShaderSource(shader, size, &n, source);
    NSString *s = [[NSString alloc] initWithBytes:source length:n encoding:NSASCIIStringEncoding];
    if (!s || [s containsString:@"\\"]) return nil;
    s = strip(s, @"(?s:/\\*.*?\\*/)|//[^\\n]*");
    NSMutableArray *macros = [NSMutableArray array];
    NSMutableString *plain = [NSMutableString string];
    for (NSString *line in [s componentsSeparatedByString:@"\n"]) {
        if (match(line, @"^\\s*#version\\s+[0-9]+(?:\\s+core)?\\s*$")) continue;
        NSArray *def = match(line, @"^\\s*#define\\s+(\\w+).*");
        if (def) { [macros addObject:def[0]]; continue; }
        [plain appendFormat:@"%@ ", line];
    }
    if ([plain containsString:@"#"]) return nil;
    for (NSString *name in macros)
        if (match(plain, [NSString stringWithFormat:@"\\b%@\\b", name])) return nil;
    NSArray *parts = match(plain, @"^\\s*([^{}]*?)void\\s+main\\s*\\(\\s*(?:void)?\\s*\\)\\s*\\{([^{}]*)\\}\\s*$");
    if (!parts) return nil;
    for (NSString *declaration in [parts[0] componentsSeparatedByString:@";"]) {
        if (![[declaration stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] length]) continue;
        NSArray *d = match(declaration, @"^\\s*(in|out|uniform)\\s+(float|vec[234]|mat[234]|sampler2D)\\s+(\\w+)\\s*$");
        if (!d || inputs[d[2]] || outputs[d[2]] || uniforms[d[2]]) return nil;
        NSMutableDictionary *table = [d[0] isEqual:@"in"] ? inputs : [d[0] isEqual:@"out"] ? outputs : uniforms;
        table[d[2]] = d[1];
    }
    NSMutableArray *body = [NSMutableArray array];
    for (NSString *part in [parts[1] componentsSeparatedByString:@";"]) {
        NSString *statement = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (statement.length) [body addObject:statement];
    }
    return body.count <= 64 ? body : nil;
}

static NSString *metalType(NSString *type) {
    return @{@"float":@"float", @"vec2":@"float2", @"vec3":@"float3", @"vec4":@"float4",
             @"mat2":@"float2x2", @"mat3":@"float3x3", @"mat4":@"float4x4"}[type];
}

// No guest identifiers or directives are emitted. Only declared variables,
// numeric literals, constructors, component access and arithmetic are accepted.
static NSString *expression(NSString *s, NSDictionary *vars, NSDictionary *samples) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
        @"\\s*(?:texture\\s*\\(\\s*(\\w+)\\s*,\\s*(\\w+)\\s*\\)|([a-zA-Z_]\\w*)|(\\.[rgbaxyzw]{1,4})|((?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?)|([(),*/+\\-]))"
        options:0 error:nil];
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < s.length;) {
        NSTextCheckingResult *m = [re firstMatchInString:s options:NSMatchingAnchored range:NSMakeRange(i, s.length-i)];
        if (!m || !m.range.length) return nil;
        i = NSMaxRange(m.range);
        if ([m rangeAtIndex:1].location != NSNotFound) {
            NSNumber *slot = samples[[s substringWithRange:[m rangeAtIndex:1]]];
            NSString *coord = vars[[s substringWithRange:[m rangeAtIndex:2]]];
            if (!slot || !coord) return nil;
            [result appendFormat:@"t%@.sample(s%@, %@) ", slot, slot, coord];
        } else if ([m rangeAtIndex:3].location != NSNotFound) {
            NSString *name = [s substringWithRange:[m rangeAtIndex:3]];
            NSString *value = vars[name] ?: metalType(name);
            if (!value) return nil;
            [result appendFormat:@"%@ ", value];
        } else {
            for (int k = 4; k <= 6; ++k) if ([m rangeAtIndex:k].location != NSNotFound)
                [result appendFormat:@"%@ ", [s substringWithRange:[m rangeAtIndex:k]]];
        }
    }
    return result;
}

static ABTexturePass *compilePass(GLuint program, id<MTLDevice> device) {
    GLint count = 0, linked = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &linked);
    glGetProgramiv(program, GL_ATTACHED_SHADERS, &count);
    if (!linked || count != 2) return nil;
    GLuint shaders[2], vertex = 0, fragment = 0;
    glGetAttachedShaders(program, 2, NULL, shaders);
    for (int i = 0; i < 2; ++i) {
        GLint type = 0;
        glGetShaderiv(shaders[i], GL_SHADER_TYPE, &type);
        if (type == GL_VERTEX_SHADER) vertex = shaders[i];
        if (type == GL_FRAGMENT_SHADER) fragment = shaders[i];
    }
    if (!vertex || !fragment) return nil;
    NSMutableDictionary *vin = [NSMutableDictionary new], *vout = [NSMutableDictionary new];
    NSMutableDictionary *fin = [NSMutableDictionary new], *fout = [NSMutableDictionary new];
    NSMutableDictionary *decl = [NSMutableDictionary new];
    NSArray *vs = shaderBody(vertex, vin, vout, decl);
    if (!vs || decl.count) return nil;
    NSArray *fs = shaderBody(fragment, fin, fout, decl);
    if (!fs || fout.count != 1 || ![fout.allValues.firstObject isEqual:@"vec4"] ||
        ![fin isEqual:vout] || fin.count > LIMIT_INPUTS || !fin.count) return nil;
    ABTexturePass *pass = [ABTexturePass new];
    pass->position = -1;
    NSMutableDictionary *vars = [NSMutableDictionary new], *samples = [NSMutableDictionary new];
    NSMutableString *body = [NSMutableString stringWithString:@"float4 result;\n"];
    int index = 1;
    for (NSString *s in vs) {
        NSArray *pos = match(s, @"^gl_Position\\s*=\\s*vec4\\s*\\(\\s*(\\w+)\\s*,\\s*[01](?:\\.0*)?\\s*,\\s*1(?:\\.0*)?\\s*\\)$");
        if (pos) {
            if (pass->position != -1 || ![vin[pos[0]] isEqual:@"vec2"]) return nil;
            pass->position = glGetAttribLocation(program, [pos[0] UTF8String]);
            continue;
        }
        NSArray *a = match(s, @"^(\\w+)\\s*=\\s*(\\w+)$");
        if (!a || vars[a[0]] || ![fin[a[0]] isEqual:@"vec2"] || ![vin[a[1]] isEqual:@"vec2"]) return nil;
        GLint loc = glGetAttribLocation(program, [a[1] UTF8String]);
        if (loc < 0) return nil;
        pass->uv[pass->uvCount++] = loc;
        vars[a[0]] = [NSString stringWithFormat:@"uv%d",index];
        [body appendFormat:@"float2 uv%d = args[%d].xy + xy.x * args[%d].zw + xy.y * args[%d].xy;\n",
              index,index,index,index+1];
        index += 2;
    }
    if (pass->position < 0 || (NSUInteger)pass->uvCount != fin.count) return nil;
    for (NSString *name in decl) {
        GLint location = glGetUniformLocation(program, name.UTF8String);
        if (location < 0) continue;
        NSString *type = decl[name];
        if ([type isEqual:@"sampler2D"]) {
            if (pass->samplerCount >= LIMIT_INPUTS) return nil;
            samples[name] = @(pass->samplerCount);
            pass->samplers[pass->samplerCount++] = location;
            continue;
        }
        if (index > LIMIT_ARGS - 4) return nil;
        int dim = [type isEqual:@"float"] ? 1 : [[type substringFromIndex:3] intValue];
        int columns = [type hasPrefix:@"mat"] ? dim : 1;
        NSString *swizzle = [@"xyzw" substringToIndex:dim];
        NSString *var = [NSString stringWithFormat:@"u%d",index];
        vars[name] = var;
        [body appendFormat:@"%@ %@ = %@(",metalType(type),var,metalType(type)];
        for (int i=0;i<columns;++i) [body appendFormat:@"%sargs[%d].%@",i?", ":"",index+i,swizzle];
        [body appendString:@");\n"];
        pass->uniforms[pass->uniformCount++] = (ABUniform){location,columns,index};
        index += columns;
    }
    if (!pass->samplerCount) return nil;
    NSString *output = fout.allKeys.firstObject;
    if (glGetFragDataLocation(program,output.UTF8String) != 0) return nil;
    vars[output] = @"result";
    int locals = 0;
    BOOL written = NO;
    for (NSString *s in fs) {
        NSArray *a = match(s, @"^(?:(float|vec[234])\\s+)?(\\w+)(\\.[rgbaxyzw]{1,4})?\\s*([+*/-]?=)\\s*(.+)$");
        if (!a) return nil;
        NSString *rhs = expression(a[4],vars,samples);
        if (!rhs) return nil;
        if ([a[0] length]) {
            if (vars[a[1]] || samples[a[1]]) return nil;
            [body appendFormat:@"%@ ",metalType(a[0])];
            vars[a[1]] = [NSString stringWithFormat:@"v%d", ++locals];
        }
        if (!vars[a[1]]) return nil;
        if ([a[1] isEqual:output] && ![a[2] length] && [a[3] isEqual:@"="]) written = YES;
        [body appendFormat:@"%@%@ %@ %@;\n",vars[a[1]],a[2],a[3],rhs];
    }
    if (!written) return nil;
    NSMutableString *msl = [NSMutableString stringWithString:
        @"#include <metal_stdlib>\nusing namespace metal;\nkernel void composite(device uchar4 *dst [[buffer(0)]],"
         "constant float4 *args [[buffer(1)]], uint2 p [[thread_position_in_grid]]"];
    for (int i=0;i<pass->samplerCount;++i)
        [msl appendFormat:@",texture2d<float> t%d [[texture(%d)]],sampler s%d [[sampler(%d)]]",i,i,i,i];
    [msl appendString:@"){uint2 size=uint2(args[0].xy); if(any(p>=size)) return;"
                       "float2 xy=(float2(p)+0.5f)/args[0].xy;\n"];
    [msl appendString:body];
    [msl appendString:@"dst[p.y*size.x+p.x]=uchar4(round(saturate(result)*255.0f));}"];
    // Never stall the first draw on shader compilation. Publication of ready
    // is atomic. All GL state inspection stays on the owning context thread.
    if (!device) return nil;
    static dispatch_queue_t compiler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ compiler = dispatch_queue_create("dev.local.ArmBridge.metal", DISPATCH_QUEUE_SERIAL); });
    __weak ABTexturePass *weakPass = pass;
    dispatch_async(compiler, ^{ @autoreleasepool {
        ABTexturePass *target = weakPass;
        if (!target) return;
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:msl options:nil error:&error];
        id<MTLFunction> fn = [lib newFunctionWithName:@"composite"];
        if (!fn) return;
        target->pipeline = [device newComputePipelineStateWithFunction:fn error:&error];
        if (!target->pipeline || target->pipeline.maxTotalThreadsPerThreadgroup < 64) return;
        target->queue = [device newCommandQueue];
        target->params = [device newBufferWithLength:sizeof(simd_float4)*LIMIT_ARGS options:MTLResourceStorageModeShared];
        target->scratch = [NSMutableData data];
        target.ready = target->queue && target->params;
    }});
    return pass;
}

static BOOL attribute(GLint location, GLint first, int count, simd_float2 *out) {
    GLint enabled = 0, size = 0, type = 0, stride = 0, buffer = 0, divisor = 0;
    glGetVertexAttribiv(location, GL_VERTEX_ATTRIB_ARRAY_ENABLED, &enabled);
    glGetVertexAttribiv(location, GL_VERTEX_ATTRIB_ARRAY_SIZE, &size);
    glGetVertexAttribiv(location, GL_VERTEX_ATTRIB_ARRAY_TYPE, &type);
    glGetVertexAttribiv(location, GL_VERTEX_ATTRIB_ARRAY_STRIDE, &stride);
    glGetVertexAttribiv(location, GL_VERTEX_ATTRIB_ARRAY_BUFFER_BINDING, &buffer);
    glGetVertexAttribiv(location, GL_VERTEX_ATTRIB_ARRAY_DIVISOR, &divisor);
    if (!enabled || size != 2 || type != GL_FLOAT || !buffer || divisor || stride < 0 || stride > 256) return NO;
    if (!stride) stride = 8;
    void *offset = NULL;
    glGetVertexAttribPointerv(location,GL_VERTEX_ATTRIB_ARRAY_POINTER,&offset);
    GLint64 limit = 0;
    GLint mapped = 0;
    glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glGetBufferParameteri64v(GL_ARRAY_BUFFER, GL_BUFFER_SIZE, &limit);
    glGetBufferParameteriv(GL_ARRAY_BUFFER, GL_BUFFER_MAPPED, &mapped);
    size_t start = (size_t)first * stride, length = (count-1)*stride + 8;
    if (mapped || limit < 0 || (uintptr_t)offset > (uint64_t)limit ||
        start + length > (uint64_t)limit - (uintptr_t)offset) return NO;
    uint8_t data[6*256];
    glGetBufferSubData(GL_ARRAY_BUFFER, (uintptr_t)offset + start, length, data);
    for (int i = 0; i < count; i++) memcpy(&out[i], data+i*stride, 8);
    return YES;
}

// Verify two nonoverlapping triangles covering all four clip-space corners.
// The varying at the fourth corner must agree with affine interpolation.
static BOOL coordinates(ABTexturePass *pass, GLenum mode, GLint first, GLsizei count, simd_float4 *args) {
    simd_float2 values[6];
    if (!attribute(pass->position,first,count,values)) return NO;
    int corner[6], mask[2] = {0};
    for (int i = 0; i < count; ++i) {
        if (fabsf(values[i].x) != 1 || fabsf(values[i].y) != 1) return NO;
        corner[i] = (values[i].x > 0) | ((values[i].y > 0) << 1);
    }
    for (int i = 0; i < 3; ++i) {
        mask[0] |= 1 << corner[i];
        mask[1] |= 1 << corner[mode == GL_TRIANGLE_STRIP ? i+1 : i+3];
    }
    int common = mask[0] & mask[1];
    if ((mask[0] | mask[1]) != 15 || (common != 6 && common != 9)) return NO;
    for (int i=0;i<pass->uvCount;i++) {
        if (!attribute(pass->uv[i],first,count,values)) return NO;
        simd_float2 v[4] = {0};
        int seen = 0;
        for (int j=0;j<count;j++) {
            int k = corner[j];
            if (!isfinite(values[j].x) || !isfinite(values[j].y) ||
                ((seen & (1<<k)) && !simd_equal(values[j],v[k]))) return NO;
            v[k] = values[j]; seen |= 1<<k;
        }
        if (simd_length(v[1]+v[2]-v[0]-v[3]) > 1e-6f) return NO;
        args[1+2*i] = simd_make_float4(v[0],v[1]-v[0]);
        args[2+2*i] = simd_make_float4(v[2]-v[0],0,0);
    }
    return YES;
}

// Back a read-only plane with a shared buffer when the device supports a
// linear texture of this format. The draw waits for completion before the
// next upload, so GL can write directly into the buffer without a staging
// allocation or a second CPU copy. Keep ordinary textures as a fallback.
static id<MTLTexture> linearPlane(id<MTLDevice> device, MTLTextureDescriptor *td, size_t channels,
                                  id<MTLBuffer> __strong *storage, GLint *rowPixels) {
    if (![device respondsToSelector:@selector(minimumLinearTextureAlignmentForPixelFormat:)]) return nil;
    NSUInteger alignment = [device minimumLinearTextureAlignmentForPixelFormat:td.pixelFormat];
    if (!alignment || alignment > 65536) return nil;
    size_t row = ((td.width * channels + alignment - 1) / alignment) * alignment;
    if (row % channels || ![device respondsToSelector:@selector(maxBufferLength)] ||
        row * td.height > device.maxBufferLength) return nil;
    id<MTLBuffer> buffer = [device newBufferWithLength:row*td.height options:MTLResourceStorageModeShared];
    if (!buffer.contents || ![buffer respondsToSelector:@selector(newTextureWithDescriptor:offset:bytesPerRow:)])
        return nil;
    MTLTextureDescriptor *linear = [td copy];
    linear.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [buffer newTextureWithDescriptor:linear offset:0 bytesPerRow:row];
    if (![texture respondsToSelector:@selector(buffer)] || ![texture respondsToSelector:@selector(bufferOffset)] ||
        ![texture respondsToSelector:@selector(bufferBytesPerRow)] ||
        texture.buffer != buffer || texture.bufferOffset != 0 || texture.bufferBytesPerRow != row)
        return nil;
    *rowPixels = (GLint)(row / channels);
    *storage = buffer;
    return texture;
}

static BOOL inputTexture(ABTexturePass *pass, GLuint program, GLuint dest, int i,
                         id<MTLSamplerState> __strong *sampler, NSMutableData *scratch) {
    GLint unit = 0, name = 0, override = 0, width = 0, height = 0, internal = 0;
    glGetUniformiv(program,pass->samplers[i],&unit);
    if (unit < 0 || unit >= 16) return NO;
    glActiveTexture(GL_TEXTURE0+unit);
    glGetIntegerv(GL_TEXTURE_BINDING_2D,&name);
    glGetIntegerv(GL_SAMPLER_BINDING,&override);
    if (!name || (GLuint)name == dest || override) return NO;
    glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_WIDTH,&width);
    glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_HEIGHT,&height);
    glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_INTERNAL_FORMAT,&internal);
    if (width<=0 || height<=0 || width>8192 || height>8192) return NO;
    GLenum format;
    MTLPixelFormat pixel;
    int channels;
    switch (internal) {
        case GL_R8: format = GL_RED; channels=1; pixel=MTLPixelFormatR8Unorm; break;
        case GL_RG8: format = GL_RG; channels=2; pixel=MTLPixelFormatRG8Unorm; break;
        case GL_RGBA8: format = GL_RGBA; channels=4; pixel=MTLPixelFormatRGBA8Unorm; break;
        default: return NO;
    }
    GLint min,mag,wrapS,wrapT,base,swizzle[4];
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,&min);
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,&mag);
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,&wrapS);
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,&wrapT);
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_BASE_LEVEL,&base);
    glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_SWIZZLE_RGBA,swizzle);
    if (min!=mag || (min!=GL_LINEAR && min!=GL_NEAREST) || base ||
        (wrapS!=GL_CLAMP_TO_EDGE && wrapS!=GL_REPEAT) || (wrapT!=GL_CLAMP_TO_EDGE && wrapT!=GL_REPEAT) ||
        swizzle[0]!=GL_RED || swizzle[1]!=GL_GREEN || swizzle[2]!=GL_BLUE || swizzle[3]!=GL_ALPHA) return NO;
    id<MTLDevice> device = pass->queue.device;
    unsigned key = (min==GL_LINEAR) | ((wrapS==GL_REPEAT)<<1) | ((wrapT==GL_REPEAT)<<2);
    if (!pass->sampling[key]) {
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = min==GL_LINEAR ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
        sd.sAddressMode = wrapS==GL_REPEAT ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
        sd.tAddressMode = wrapT==GL_REPEAT ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
        pass->sampling[key] = [device newSamplerStateWithDescriptor:sd];
    }
    *sampler = pass->sampling[key];
    if (!*sampler) return NO;
    id<MTLTexture> tex = pass->planes[i];
    if (!tex || tex.width!=(NSUInteger)width || tex.height!=(NSUInteger)height || tex.pixelFormat!=pixel) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixel
                                       width:width height:height mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        // The output dimensions may stay fixed when a stream changes its
        // plane format or pitch. Validate the new layout against GL too.
        pass->verified = NO;
        pass->linearBuffers[i] = nil;
        tex = linearPlane(device,td,channels,&pass->linearBuffers[i],&pass->planeRowPixels[i]);
        pass->planes[i] = tex = tex ?: [device newTextureWithDescriptor:td];
        if (!tex) return NO;
    }
    if (pass->linearBuffers[i]) {
        glPixelStorei(GL_PACK_ROW_LENGTH,pass->planeRowPixels[i]);
        glGetTexImage(GL_TEXTURE_2D,0,format,GL_UNSIGNED_BYTE,pass->linearBuffers[i].contents);
        glPixelStorei(GL_PACK_ROW_LENGTH,0);
        return YES;
    }
    size_t row = width * channels;
    if (scratch.length < height*row) scratch.length = height*row;
    glGetTexImage(GL_TEXTURE_2D,0,format,GL_UNSIGNED_BYTE,scratch.mutableBytes);
    [tex replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0 withBytes:scratch.bytes bytesPerRow:row];
    return YES;
}

static id<MTLCommandBuffer> submit(ABTexturePass *pass, GLuint program, GLuint dest, int width, int height,
                   GLenum mode, GLint first, GLsizei count, NSMutableData *scratch) {
    simd_float4 *args = pass->params.contents;
    if (!args || !coordinates(pass,mode,first,count,args)) return nil;
    args[0] = simd_make_float4(width,height,0,0);
    for (int i=0;i<pass->uniformCount;++i) {
        ABUniform u = pass->uniforms[i];
        GLfloat value[16] = {0};
        glGetUniformfv(program,u.location,value);
        for (int col=0;col<u.columns;++col)
            memcpy(&args[u.index+col],&value[col*u.columns],sizeof(float)*(u.columns == 1 ? 4 : u.columns));
    }
    id<MTLSamplerState> samplers[LIMIT_INPUTS] = {nil};
    for (int i=0;i<pass->samplerCount;++i)
        if (!inputTexture(pass,program,dest,i,&samplers[i],scratch)) return nil;
    size_t bytes = (size_t)width*height*4;
    if (pass->pixels.length != bytes)
        pass->pixels = [pass->queue.device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    if (!pass->pixels.contents) return nil;
    id<MTLCommandBuffer> command = [pass->queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [command computeCommandEncoder];
    if (!encoder) return nil;
    [encoder setComputePipelineState:pass->pipeline];
    [encoder setBuffer:pass->pixels offset:0 atIndex:0];
    [encoder setBuffer:pass->params offset:0 atIndex:1];
    for (int i=0;i<pass->samplerCount;++i) {
        [encoder setTexture:pass->planes[i] atIndex:i];
        [encoder setSamplerState:samplers[i] atIndex:i];
    }
    [encoder dispatchThreadgroups:MTLSizeMake((width+7)/8,(height+7)/8,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [encoder endEncoding];
    [command commit];
    return command;
}

static BOOL eligible(int width,int height) {
    GLint viewport[4], scissor[4], mode[2], draw = 0;
    GLboolean mask[4] = {0};
    glGetIntegerv(GL_VIEWPORT,viewport);
    glGetIntegerv(GL_POLYGON_MODE,mode);
    glGetIntegerv(GL_DRAW_BUFFER0,&draw);
    glGetBooleanv(GL_COLOR_WRITEMASK,mask);
    if (viewport[0] || viewport[1] || viewport[2]!=width || viewport[3]!=height ||
        mode[0]!=GL_FILL || mode[1]!=GL_FILL || draw!=GL_COLOR_ATTACHMENT0 ||
        !(mask[0] && mask[1] && mask[2] && mask[3])) return NO;
    if (glIsEnabled(GL_SCISSOR_TEST)) {
        glGetIntegerv(GL_SCISSOR_BOX,scissor);
        if (memcmp(viewport,scissor,sizeof viewport)) return NO;
    }
    GLint active=0, level=0;
    glGetFramebufferAttachmentParameteriv(GL_DRAW_FRAMEBUFFER,GL_COLOR_ATTACHMENT0,
                                          GL_FRAMEBUFFER_ATTACHMENT_TEXTURE_LEVEL,&level);
    if (level || glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER)!=GL_FRAMEBUFFER_COMPLETE) return NO;
    glGetIntegerv(GL_TRANSFORM_FEEDBACK_BUFFER_ACTIVE,&active);
    if (active) return NO;
    const GLenum queries[]={GL_SAMPLES_PASSED,GL_ANY_SAMPLES_PASSED,GL_PRIMITIVES_GENERATED};
    for (int i=0;i<3;i++) {
        glGetQueryiv(queries[i],GL_CURRENT_QUERY,&active);
        if (active) return NO;
    }
    const GLenum excluded[] = {GL_DEPTH_TEST,GL_STENCIL_TEST,GL_BLEND,GL_COLOR_LOGIC_OP,GL_CULL_FACE,
        GL_RASTERIZER_DISCARD,GL_SAMPLE_ALPHA_TO_COVERAGE,GL_SAMPLE_COVERAGE,GL_FRAMEBUFFER_SRGB};
    for (unsigned i=0;i<sizeof excluded/sizeof excluded[0];i++) if (glIsEnabled(excluded[i])) return NO;
    return YES;
}

static char passKey;
static ABTexturePass *activePass(EAGLContext *context, GLuint program) {
    // Keep copies of the attached sources in the key. Program and shader
    // names are reusable and link status alone cannot identify the code.
    GLint count = 0;
    glGetProgramiv(program, GL_ATTACHED_SHADERS, &count);
    if (count != 2) return nil;
    GLuint names[2];
    glGetAttachedShaders(program,2,NULL,names);
    NSMutableArray *key = [NSMutableArray arrayWithObject:@(program)];
    for (int i=0;i<2;i++) {
        GLint length = 0;
        glGetShaderiv(names[i],GL_SHADER_SOURCE_LENGTH,&length);
        if (length < 2 || length > 16384) return nil;
        NSMutableData *data = [NSMutableData dataWithLength:length];
        glGetShaderSource(names[i],length,NULL,data.mutableBytes);
        [key addObject:data];
    }
    NSCache *cache = objc_getAssociatedObject(context,&passKey);
    if (!cache) {
        cache = [NSCache new];
        cache.countLimit = 4;
        objc_setAssociatedObject(context,&passKey,cache,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray *entry = [cache objectForKey:@(program)];
    id value = entry.lastObject;
    if (![entry.firstObject isEqual:key]) {
        value = compilePass(program,MTLCreateSystemDefaultDevice()) ?: NSNull.null;
        [cache setObject:@[[key copy], value] forKey:@(program)];
    }
    return value == NSNull.null ? nil : value;
}

// Start compilation at link time when Core Video is already active. The
// draw path remains lazy for programs linked before cache creation. A
// relink may assign new locations even with byte-identical shader sources.
void ABMetalPrepare(EAGLContext *context, GLuint program) {
    if (!context || !glIsProgram(program)) return;
    NSCache *cache = objc_getAssociatedObject(context,&passKey);
    [cache removeObjectForKey:@(program)];
    GLint linked = 0;
    glGetProgramiv(program,GL_LINK_STATUS,&linked);
    if (linked) activePass(context,program);
}

BOOL ABMetalDraw(EAGLContext *context, GLuint dest, int width, int height, GLenum mode, GLint first, GLsizei count) {
    if (!context || !dest || first<0 ||
        !((mode==GL_TRIANGLES && count==6) || (mode==GL_TRIANGLE_STRIP && count==4))) return NO;
    if (width<1 || height<1 || width>8192 || height>8192 || !eligible(width,height)) return NO;
    GLint program=0;
    glGetIntegerv(GL_CURRENT_PROGRAM,&program);
    if (!program) return NO;
    ABTexturePass *pass = activePass(context,program);
    if (!pass.ready || pass->rejected) return NO;
    // Save transfer and binding state. Never treat a host pointer as a PBO offset.
    GLint unit, array, texture, pack, unpack;
    glGetIntegerv(GL_ACTIVE_TEXTURE,&unit);
    glGetIntegerv(GL_ARRAY_BUFFER_BINDING,&array);
    glGetIntegerv(GL_TEXTURE_BINDING_2D,&texture);
    glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING,&pack);
    glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING,&unpack);
    const GLenum keys[]={GL_PACK_ALIGNMENT,GL_UNPACK_ALIGNMENT,GL_PACK_SKIP_ROWS,GL_UNPACK_SKIP_ROWS,
        GL_PACK_SKIP_PIXELS,GL_UNPACK_SKIP_PIXELS,GL_PACK_ROW_LENGTH,GL_UNPACK_ROW_LENGTH};
    GLint old[8];
    for (int i=0;i<8;i++) {
        glGetIntegerv(keys[i],&old[i]);
        glPixelStorei(keys[i],i<2 ? 1 : 0);
    }
    glBindBuffer(GL_PIXEL_PACK_BUFFER,0);
    glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);
    @try {
        // A client can redefine a CoreVideo texture after cache creation.
        // Never size the GL readback using stale CV dimensions.
        GLint w=0,h=0,format=0;
        glBindTexture(GL_TEXTURE_2D,dest);
        glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_WIDTH,&w);
        glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_HEIGHT,&h);
        glGetTexLevelParameteriv(GL_TEXTURE_2D,0,GL_TEXTURE_INTERNAL_FORMAT,&format);
        glBindTexture(GL_TEXTURE_2D,texture);
        if (w!=width || h!=height || format!=GL_RGBA8) return NO;
        NSMutableData *scratch = pass->scratch;
        id<MTLCommandBuffer> command = submit(pass,program,dest,width,height,mode,first,count,scratch);
        if (!command) return NO;
        glActiveTexture(unit);
        glBindBuffer(GL_ARRAY_BUFFER,array);
        if (!pass->verified || width!=pass->checkedWidth || height!=pass->checkedHeight) {
            // Overlap the reference draw and readback with the first Metal
            // dispatch. The source planes were copied before submission.
            // Leave the GL result intact even if the command fails.
            // Linear filtering of high-contrast edges can differ in subtexel
            // precision across drivers. Bound both individual outliers and
            // whole-frame RMS (0.5 of one 8-bit step).
            glDrawArrays(mode,first,count);
            glBindTexture(GL_TEXTURE_2D,dest);
            scratch.length = (size_t)width * height * 4;
            glGetTexImage(GL_TEXTURE_2D,0,GL_RGBA,GL_UNSIGNED_BYTE,scratch.mutableBytes);
            [command waitUntilCompleted];
            if (command.status!=MTLCommandBufferStatusCompleted) return YES;
            const uint8_t *a = scratch.bytes, *b = pass->pixels.contents;
            uint64_t squaredError=0;
            for (size_t i=0; i<scratch.length; i++) {
                int diff=(int)a[i]-b[i];
                if (abs(diff)>16) { pass->rejected=YES; break; }
                squaredError+=diff*diff;
            }
            if (4*squaredError>scratch.length) pass->rejected=YES;
            pass->checkedWidth=width;
            pass->checkedHeight=height;
            pass->verified = !pass->rejected;
        } else {
            [command waitUntilCompleted];
            if (command.status!=MTLCommandBufferStatusCompleted) return NO;
            glBindTexture(GL_TEXTURE_2D,dest);
            glTexSubImage2D(GL_TEXTURE_2D,0,0,0,width,height,GL_RGBA,GL_UNSIGNED_BYTE,pass->pixels.contents);
        }
        return YES;
    } @finally {
        glActiveTexture(unit);
        glBindTexture(GL_TEXTURE_2D,texture);
        glBindBuffer(GL_ARRAY_BUFFER,array);
        glBindBuffer(GL_PIXEL_PACK_BUFFER,pack);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,unpack);
        for (int i=0;i<8;i++) glPixelStorei(keys[i],old[i]);
    }
}
