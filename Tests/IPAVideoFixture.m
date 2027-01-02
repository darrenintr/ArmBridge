// Generate a silent, moving, synthetic 1080p30 H.264 reference. Use the
// software encoder so the decode test can exercise reordered pictures.
#import <VideoToolbox/VideoToolbox.h>
#import <AVFoundation/AVFoundation.h>

static void paint(CVPixelBufferRef buffer, int frame) {
    CVPixelBufferLockBaseAddress(buffer,0);
    int width=(int)CVPixelBufferGetWidth(buffer);
    for (int plane=0;plane<2;plane++) {
        size_t stride=CVPixelBufferGetBytesPerRowOfPlane(buffer,plane);
        size_t height=CVPixelBufferGetHeightOfPlane(buffer,plane);
        uint8_t *base=CVPixelBufferGetBaseAddressOfPlane(buffer,plane);
        for (int row=0;row<(int)height;row++) for (int x=0;x<width;x++) {
            int luma=abs(x-((frame*13)%width))<64 ? 225 : 16+((x/4+row/4+frame*2)%170);
            int chroma=88+((row+x/64+(x%2)*47+frame)%81);
            base[stride*row+x]=plane ? chroma : luma;
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer,0);
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc!=2) return 64;
    NSURL *url=[NSURL fileURLWithPath:@(argv[1])];
    NSError *error=nil;
    AVAssetWriter *writer=[AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:&error];
    if (!writer) { NSLog(@"%@",error); return 1; }
    NSDictionary *props=@{AVVideoMaxKeyFrameIntervalKey:@150, AVVideoAllowFrameReorderingKey:@YES,
                          AVVideoAverageBitRateKey:@4000000, AVVideoProfileLevelKey:AVVideoProfileLevelH264HighAutoLevel};
    NSDictionary *encoder=@{(__bridge id)kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder:@NO};
    NSDictionary *settings=@{AVVideoEncoderSpecificationKey:encoder,AVVideoWidthKey:@1920,AVVideoHeightKey:@1080,
                             AVVideoCodecKey:AVVideoCodecTypeH264,AVVideoCompressionPropertiesKey:props};
    AVAssetWriterInput *input=[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:settings];
    NSDictionary *attrs=@{(__bridge id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                          (__bridge id)kCVPixelBufferWidthKey:@1920,(__bridge id)kCVPixelBufferHeightKey:@1080};
    AVAssetWriterInputPixelBufferAdaptor *adaptor=[AVAssetWriterInputPixelBufferAdaptor
        assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:attrs];
    [writer addInput:input];
    if (![writer startWriting]) { NSLog(@"%@",writer.error); return 2; }
    [writer startSessionAtSourceTime:kCMTimeZero];
    for (int i=0;i<900;i++) @autoreleasepool {
        while (!input.readyForMoreMediaData && writer.status==AVAssetWriterStatusWriting)
            [NSThread sleepForTimeInterval:0.005];
        CVPixelBufferRef buffer=NULL;
        if (writer.status!=AVAssetWriterStatusWriting ||
            CVPixelBufferPoolCreatePixelBuffer(NULL,adaptor.pixelBufferPool,&buffer)) return 3;
        paint(buffer,i);
        BOOL ok=[adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMake(i,30)];
        CVPixelBufferRelease(buffer);
        if (!ok) { NSLog(@"%@",writer.error); return 4; }
    }
    [input markAsFinished];
    dispatch_semaphore_t sem=dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(sem); }];
    dispatch_semaphore_wait(sem,DISPATCH_TIME_FOREVER);
    if (writer.error) NSLog(@"%@",writer.error);
    return writer.status==AVAssetWriterStatusCompleted ? 0 : 5;
}}
