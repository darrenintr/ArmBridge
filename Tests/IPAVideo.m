// Feed the same compressed access units as a synchronous VT client. Compare
// every pixel against AVAssetReader in presentation order, including B frames.
#import <AVFoundation/AVFoundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreVideo/CoreVideo.h>
#include <assert.h>

#ifdef AB_NATIVE_VIDEO_TEST
extern OSStatus hao_ipa_VTDecompressionSessionCreate(CFAllocatorRef,CMVideoFormatDescriptionRef,CFDictionaryRef,
        CFDictionaryRef,const VTDecompressionOutputCallbackRecord *,VTDecompressionSessionRef *);
extern OSStatus hao_ipa_VTDecompressionSessionDecodeFrame(VTDecompressionSessionRef,CMSampleBufferRef,
        VTDecodeFrameFlags,void *,VTDecodeInfoFlags *);
extern void hao_ipa_VTDecompressionSessionInvalidate(VTDecompressionSessionRef);
#define VTDecompressionSessionCreate hao_ipa_VTDecompressionSessionCreate
#define VTDecompressionSessionDecodeFrame hao_ipa_VTDecompressionSessionDecodeFrame
#define VTDecompressionSessionInvalidate hao_ipa_VTDecompressionSessionInvalidate
extern BOOL ABVideoTestIsActive(VTDecompressionSessionRef session);
#endif

typedef struct {
    void *tag;
    CVPixelBufferRef image;
    unsigned count;
} Result;
static void receive(void *ctx, void *tag, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image,
                    CMTime pts, CMTime duration) {
    Result *r=ctx;
    assert(!status && image && r->tag==tag && !r->image);
    r->image=CVPixelBufferRetain(image);
    r->count++;
}

static uint64_t signature(CVPixelBufferRef image) {
    assert(image && CVPixelBufferGetPixelFormatType(image)==kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    assert(!CVPixelBufferLockBaseAddress(image,kCVPixelBufferLock_ReadOnly));
    uint64_t sum=0;
    size_t w=CVPixelBufferGetWidth(image);
    for (int i=0;i<2;i++) {
        size_t h=CVPixelBufferGetHeightOfPlane(image,i);
        const uint8_t *pixels=CVPixelBufferGetBaseAddressOfPlane(image,i);
        size_t stride=CVPixelBufferGetBytesPerRowOfPlane(image,i);
        for (size_t y=0;y<h;y++) for (size_t x=0;x<w;x++) sum=sum*31+pixels[stride*y+x];
    }
    CVPixelBufferUnlockBaseAddress(image,kCVPixelBufferLock_ReadOnly);
    return sum;
}

#pragma clang diagnostic ignored "-Wdeprecated-declarations"
int main(int argc,char **argv) { @autoreleasepool {
    NSURL *url=argc>1 ? [NSURL fileURLWithPath:@(argv[1])] :
        [NSBundle.mainBundle URLForResource:@"Test" withExtension:@"mp4"];
    assert(url);
    assert(MTLCreateSystemDefaultDevice());
    AVAsset *asset=[AVURLAsset URLAssetWithURL:url options:nil];
    AVAssetTrack *track=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    assert(track);
    NSDictionary *nv12=@{(__bridge id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
    NSDictionary *spec=@{(__bridge id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder:@YES};
    VTDecompressionSessionRef session=NULL;
    Result r={0};
    VTDecompressionOutputCallbackRecord cb={receive,&r};
    NSMutableDictionary *frames=[NSMutableDictionary dictionary];
    double total=0, worst=0;
    int late=0, inversions=0;
    // Request asynchronous operation part way through the stream to
    // exercise native fallback with reference pictures already in flight.
    BOOL switchMode=argc>2 && !strcmp(argv[2],"--switch");
    CMTime previous=kCMTimeInvalid;
    for (int pass=0;pass<2;pass++) {
        AVAssetReader *reader=[AVAssetReader assetReaderWithAsset:asset error:nil];
        AVAssetReaderTrackOutput *out=[AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track
                                                                     outputSettings:pass ? nv12:nil];
        [reader addOutput:out];
        assert([reader startReading]);
        CMSampleBufferRef sample;
        NSUInteger index=0;
        NSArray *ordered=[frames.allKeys sortedArrayUsingSelector:@selector(compare:)];
        while ((sample=[out copyNextSampleBuffer])) @autoreleasepool {
            if (!CMSampleBufferGetNumSamples(sample)) { CFRelease(sample); continue; }
            if (pass) {
                assert(index<ordered.count && [frames[ordered[index]] unsignedLongLongValue]==signature(CMSampleBufferGetImageBuffer(sample)));
            } else {
                CMTime pts=CMSampleBufferGetPresentationTimeStamp(sample);
                if (CMTIME_IS_NUMERIC(previous) && CMTimeCompare(pts,previous)<0) inversions++;
                previous=pts;
                CMFormatDescriptionRef fmt=CMSampleBufferGetFormatDescription(sample);
                if (!session) {
                    CMVideoDimensions sz=CMVideoFormatDescriptionGetDimensions(fmt);
                    fprintf(stderr,"H264 %dx%d\n",sz.width,sz.height);
                    assert(!VTDecompressionSessionCreate(NULL,fmt,(__bridge CFDictionaryRef)spec,
                        (__bridge CFDictionaryRef)nv12,&cb,&session));
                }
                CMBlockBufferRef data=CMSampleBufferGetDataBuffer(sample);
                size_t len=CMBlockBufferGetDataLength(data);
                CMSampleBufferRef packet=NULL;
                assert(!CMSampleBufferCreateReady(NULL,data,fmt,1,0,NULL,1,&len,&packet));
                r.tag=(void *)(index+1);
                double then=CFAbsoluteTimeGetCurrent();
                BOOL native=switchMode && index>=12;
                VTDecodeFrameFlags flags=native ? kVTDecodeFrame_EnableAsynchronousDecompression : 0;
                assert(!VTDecompressionSessionDecodeFrame(session,packet,flags,r.tag,NULL));
                assert(!VTDecompressionSessionWaitForAsynchronousFrames(session));
                double dt=CFAbsoluteTimeGetCurrent()-then;
                total+=dt;
                if (dt>1.0/30) late++;
                worst=MAX(worst,dt);
                assert(r.image && r.count==index+1);
#ifdef AB_NATIVE_VIDEO_TEST
                assert(ABVideoTestIsActive(session)==!native);
#endif
                frames[@(CMTimeGetSeconds(pts))]=@(signature(r.image));
                CVPixelBufferRelease(r.image);
                r.image=NULL;
                CFRelease(packet);
            }
            index++;
            CFRelease(sample);
        }
        assert(reader.status==AVAssetReaderStatusCompleted && index && index==frames.count);
        if (session) {
            VTDecompressionSessionInvalidate(session);
            CFRelease(session);
            session=NULL;
        }
    }
    fprintf(stderr,"PASS: %u matched frames, %d PTS inversions, %.2f ms mean, %.2f ms peak, %d over 33 ms\n",
            r.count,inversions,total*1000/r.count,worst*1000,late);
    return 0;
}}
