#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <IOKit/IOKitLib.h>
#endif
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <objc/runtime.h>

enum { elementCount = 32, textureWidth = 8, textureHeight = 8, rowBytes = 256 };

static void require(BOOL passed, NSString *operation, NSError *error) {
    if (!passed) {
        fprintf(stderr, "FAIL: %s%s%s\n", operation.UTF8String,
                error ? ": " : "", error ? error.description.UTF8String : "");
        exit(EXIT_FAILURE);
    }
}

#if TARGET_OS_OSX
@protocol RedNaviOffscreenDevice <MTLDevice>
- (instancetype)initWithAcceleratorPort:(io_service_t)port;
@end

static id<MTLDevice> openDevice(BOOL offscreen) {
    if (!offscreen) {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device)
            device = MTLCopyAllDevices().firstObject;
        require(device != nil, @"no device from MTLCreateSystemDefaultDevice or MTLCopyAllDevices", nil);
        return device;
    }

    // MetalHost preloads the opt-in backend in its own native process.
    Class deviceClass = NSClassFromString(@"RedNaviMTLDevice");
    require(deviceClass != Nil, @"offscreen device class", nil);
    io_service_t accelerator = IOServiceGetMatchingService(kIOMainPortDefault,
                                                            IOServiceMatching("RedNaviAccel2"));
    require(accelerator != IO_OBJECT_NULL, @"RedNaviAccel2 IOService", nil);
    id<RedNaviOffscreenDevice> device = [deviceClass alloc];
    device = [device initWithAcceleratorPort:accelerator];
    IOObjectRelease(accelerator);
    require(device != nil, @"open offscreen device", nil);
    return device;
}
#else
static id<MTLDevice> openDevice(BOOL offscreen) {
    require(!offscreen, @"expected system Metal on iOS", nil);
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    require(device != nil, @"MTLCreateSystemDefaultDevice", nil);
    return device;
}
#endif

static void compute(id<MTLDevice> device, id<MTLCommandBuffer> commands,
                    id<MTLLibrary> library, id<MTLBuffer> output) {
    uint32_t values[elementCount];
    for (uint32_t index = 0; index < elementCount; ++index)
        values[index] = 3 * index;

    id<MTLBuffer> input = [device newBufferWithBytes:values length:sizeof(values)
                                          options:MTLResourceStorageModeShared];
    require(input != nil, @"compute input buffer", nil);
    id<MTLFunction> function = [library newFunctionWithName:@"transform"];
    require(function != nil, @"compute function", nil);
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function
                                                                                error:&error];
    require(pipeline != nil, @"compute pipeline", error);
    id<MTLComputeCommandEncoder> encoder = commands.computeCommandEncoder;
    require(encoder != nil, @"compute encoder", nil);
    [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:input offset:0 atIndex:0];
    [encoder setBuffer:output offset:0 atIndex:1];
    [encoder dispatchThreadgroups:MTLSizeMake(1, 1, 1)
            threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [encoder endEncoding];
}

static void render(id<MTLDevice> device, id<MTLCommandBuffer> commands,
                   id<MTLLibrary> library, id<MTLBuffer> readback) {
    MTLTextureDescriptor *textureDesc = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
        width:textureWidth height:textureHeight mipmapped:NO];
    textureDesc.storageMode = MTLStorageModePrivate;
    textureDesc.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> texture = [device newTextureWithDescriptor:textureDesc];
    require(texture != nil, @"render target", nil);

    MTLRenderPipelineDescriptor *pipelineDesc = [MTLRenderPipelineDescriptor new];
    pipelineDesc.vertexFunction = [library newFunctionWithName:@"fullscreen"];
    pipelineDesc.fragmentFunction = [library newFunctionWithName:@"color"];
    pipelineDesc.colorAttachments[0].pixelFormat = textureDesc.pixelFormat;
    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pipelineDesc
                                                                                error:&error];
    require(pipeline != nil, @"render pipeline", error);

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 1, 0, 1);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
    require(encoder != nil, @"render encoder", nil);
    [encoder setRenderPipelineState:pipeline];
    [encoder setViewport:(MTLViewport){0, 0, textureWidth, textureHeight, 0, 1}];
    [encoder setScissorRect:(MTLScissorRect){2, 2, 4, 4}];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];

    id<MTLBlitCommandEncoder> blit = commands.blitCommandEncoder;
    require(blit != nil, @"blit encoder", nil);
    [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(textureWidth, textureHeight, 1)
                 toBuffer:readback destinationOffset:0 destinationBytesPerRow:rowBytes
      destinationBytesPerImage:rowBytes * textureHeight];
    [blit endEncoding];
}

int metalProbe(const char *libraryPath, BOOL offscreen, BOOL report) {
    @autoreleasepool {
        id<MTLDevice> device = openDevice(offscreen);
#if defined(__arm64__)
        // A native framework may use the driver. Guest dlopen still cannot
        // acquire a native handle, even after Metal has loaded the image.
        const char *image = class_getImageName(object_getClass(device));
        if (!offscreen && image && !strncmp(image, "/Library/GPUBundles/", strlen("/Library/GPUBundles/"))) {
            require(!dlopen(image, RTLD_LAZY | RTLD_NOLOAD), @"direct guest GPU dlopen was allowed", nil);
            (void)dlerror();
        }
#endif
        NSError *error = nil;
        NSURL *libraryURL = [NSURL fileURLWithPath:@(libraryPath)];
        id<MTLLibrary> library = [device newLibraryWithURL:libraryURL error:&error];
        require(library != nil, @"shader library", error);
        id<MTLCommandQueue> queue = device.newCommandQueue;
        id<MTLCommandBuffer> commands = queue.commandBuffer;
        require(commands != nil, @"compute command buffer", nil);
        id<MTLBuffer> output = [device newBufferWithLength:elementCount * sizeof(uint32_t)
                                                  options:MTLResourceStorageModeShared];
        id<MTLBuffer> readback = [device newBufferWithLength:rowBytes * textureHeight
                                                    options:MTLResourceStorageModeShared];
        require(output != nil && readback != nil, @"readback buffers", nil);

        compute(device, commands, library, output);
        [commands commit];
        [commands waitUntilCompleted];
        require(commands.status == MTLCommandBufferStatusCompleted, @"compute completion", commands.error);

        const uint32_t *values = output.contents;
        require(values != NULL, @"compute readback", nil);
        uint32_t sum = 0;
        for (uint32_t index = 0; index < elementCount; ++index) {
            uint32_t expected = 27 * index + 17;
            if (values[index] != expected) {
                fprintf(stderr, "FAIL: computed value at %u is %u, expected %u\n",
                        index, values[index], expected);
                return EXIT_FAILURE;
            }
            sum += values[index];
        }

        commands = queue.commandBuffer;
        require(commands != nil, @"render command buffer", nil);
        render(device, commands, library, readback);
        dispatch_semaphore_t completed = dispatch_semaphore_create(0);
        __block MTLCommandBufferStatus completionStatus = MTLCommandBufferStatusNotEnqueued;
        [commands addCompletedHandler:^(id<MTLCommandBuffer> commandBuffer) {
            completionStatus = commandBuffer.status;
            dispatch_semaphore_signal(completed);
        }];
        [commands commit];
        [commands waitUntilCompleted];
        require(commands.status == MTLCommandBufferStatusCompleted, @"render completion", commands.error);
        require(!dispatch_semaphore_wait(completed, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)),
                @"render completion handler timeout", nil);
        require(completionStatus == MTLCommandBufferStatusCompleted, @"render completion handler status", nil);

        const uint8_t *pixels = readback.contents;
        require(pixels != NULL, @"render readback", nil);
        unsigned drawn = 0;
        for (size_t y = 0; y < textureHeight; ++y) {
            for (size_t x = 0; x < textureWidth; ++x) {
                const uint8_t *pixel = pixels + y * rowBytes + x * 4;
                BOOL inside = x >= 2 && x < 6 && y >= 2 && y < 6;
                if (pixel[0] != (inside ? 255 : 0) ||
                    pixel[1] != (inside ? 0 : 255) ||
                    pixel[2] != (inside ? 255 : 0) || pixel[3] != 255) {
                    fprintf(stderr, "FAIL: pixel %zu,%zu is %u,%u,%u,%u, expected %s\n",
                            x, y, pixel[0], pixel[1], pixel[2], pixel[3], inside ? "magenta" : "green");
                    return EXIT_FAILURE;
                }
                drawn += inside;
            }
        }
        if (report)
            printf("PASS: Metal device=%s compute=%u checksum=%u rendered=%u clear=%u completion=1\n",
                   device.name.UTF8String, elementCount, sum, drawn, textureWidth * textureHeight - drawn);
    }
    return EXIT_SUCCESS;
}

#if TARGET_OS_IOS
int main(void) {
    @autoreleasepool {
        NSString *path = [NSBundle.mainBundle pathForResource:@"Shaders" ofType:@"metallib"];
        require(path != nil, @"bundled iOS shader library", nil);
        return metalProbe(path.fileSystemRepresentation, NO, YES);
    }
}
#elif !defined(METAL_HOST)
int main(int argc, char **argv) {
    if (argc == 2)
        return metalProbe(argv[1], NO, YES);
    if (argc == 4 && !strcmp(argv[2], "--rednavi-offscreen"))
        return metalProbe(argv[1], YES, YES);
    fputs("Usage: Metal <shaders.metallib>\n", stderr);
    return 64;
}
#endif
