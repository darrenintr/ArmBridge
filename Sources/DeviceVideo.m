// Synchronous, decode-order H.264 for hardware that would otherwise drain
// and replay its whole reorder queue on every WaitForAsynchronousFrames.
// Keep a genuine VT session for property queries and unsupported operations.
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/runtime.h>
#import "DeviceVCN.h"

@interface ABDecodeOrder : NSObject {
@public
    VTDecompressionOutputCallbackRecord output;
    ABVideoDecoder *decoder;
    CVPixelBufferPoolRef pool;
    CMVideoDimensions size;
    NSData *avcc;
    CMVideoFormatDescriptionRef description;
    NSDictionary *color;
    NSMutableArray *history;
    NSUInteger retained;
    BOOL disabled;
}
@end
@implementation ABDecodeOrder
- (void)dealloc {
    ABVideoClose(decoder);
    if (pool) CVPixelBufferPoolRelease(pool);
    if (description) CFRelease(description);
}
@end

static char orderKey;

static ABDecodeOrder *orderState(CMVideoFormatDescriptionRef format, NSDictionary *attrs,
                                 const VTDecompressionOutputCallbackRecord *callback) {
    if (!callback || !callback->decompressionOutputCallback ||
        CMFormatDescriptionGetMediaSubType(format)!=kCMVideoCodecType_H264) return nil;
    CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(format);
    if (size.width<16 || size.height<16 || size.width>4096 || size.height>4096 ||
        (size.width&1) || (size.height&1)) return nil;
    NSDictionary *ext=(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(format);
    NSData *avcc=ext[(__bridge id)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms][@"avcC"];
    if (![avcc isKindOfClass:NSData.class] || avcc.length<7 || avcc.length>65536 ||
        [ext[(__bridge id)kCMFormatDescriptionExtension_FullRangeVideo] boolValue]) return nil;
    unsigned profile=((const uint8_t *)avcc.bytes)[1];
    if (profile!=66 && profile!=77 && profile!=100) return nil;

    NSMutableDictionary *a=attrs.mutableCopy ?: [NSMutableDictionary new];
    NSNumber *nv12=@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    id requested=a[(__bridge id)kCVPixelBufferPixelFormatTypeKey];
    if (requested && ![requested isEqual:nv12] &&
        !([requested isKindOfClass:NSArray.class] && [requested containsObject:nv12])) return nil;
    id w=a[(__bridge id)kCVPixelBufferWidthKey], h=a[(__bridge id)kCVPixelBufferHeightKey];
    if ((w && [w intValue]!=size.width) || (h && [h intValue]!=size.height)) return nil;
    a[(__bridge id)kCVPixelBufferWidthKey]=@(size.width);
    a[(__bridge id)kCVPixelBufferHeightKey]=@(size.height);
    a[(__bridge id)kCVPixelBufferPixelFormatTypeKey]=nv12;
    ABDecodeOrder *s=[ABDecodeOrder new];
    if (CVPixelBufferPoolCreate(NULL,NULL,(__bridge CFDictionaryRef)a,&s->pool)) return nil;
    s->size=size;
    s->avcc=[avcc copy];
    s->description=(CMVideoFormatDescriptionRef)CFRetain(format);
    s->output=*callback;
    s->history=[NSMutableArray new];
    NSMutableDictionary *color=[NSMutableDictionary new];
    for (id key in @[(__bridge id)kCVImageBufferColorPrimariesKey,(__bridge id)kCVImageBufferTransferFunctionKey,
                     (__bridge id)kCVImageBufferYCbCrMatrixKey,(__bridge id)kCVImageBufferPixelAspectRatioKey,
                     (__bridge id)kCVImageBufferCleanApertureKey]) if (ext[key]) color[key]=ext[key];
    s->color=color;
    return s;
}

// Some decoders report a dropped-frame callback even with DoNotOutputFrame.
// Suppress only the private replay token, including delayed notifications.
static char replayFrame;
static void receiveFrame(void *context, void *ref, OSStatus status, VTDecodeInfoFlags flags,
                         CVImageBufferRef image, CMTime pts, CMTime duration) {
    if (ref==&replayFrame) return;
    ABDecodeOrder *state=(__bridge ABDecodeOrder *)context;
    VTDecompressionOutputCallbackRecord out=state->output;
    out.decompressionOutputCallback(out.decompressionOutputRefCon,ref,status,flags,image,pts,duration);
}

OSStatus hao_ipa_VTDecompressionSessionCreate(CFAllocatorRef allocator, CMVideoFormatDescriptionRef format,
             CFDictionaryRef spec, CFDictionaryRef attrs, const VTDecompressionOutputCallbackRecord *callback,
             VTDecompressionSessionRef *out) {
    NSDictionary *options=(__bridge NSDictionary *)spec;
    ABDecodeOrder *state=nil;
    if (format && out && [options[(__bridge id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder] boolValue])
        state=orderState(format,(__bridge NSDictionary *)attrs,callback);
    VTDecompressionOutputCallbackRecord proxy={receiveFrame,(__bridge void *)state};
    OSStatus status=VTDecompressionSessionCreate(allocator,format,spec,attrs,state ? &proxy : callback,out);
    if (!status && state && *out)
        objc_setAssociatedObject((__bridge id)*out,&orderKey,state,OBJC_ASSOCIATION_RETAIN);
    return status;
}

// Only complete length-prefixed pictures can start or reset the history.
static BOOL picture(const uint8_t *p, size_t length, unsigned prefix, BOOL *key) {
    BOOL seen=NO;
    while (length>=prefix) {
        uint32_t n=0;
        for (unsigned i=0;i<prefix;i++) n=(n<<8)|*p++;
        length-=prefix;
        if (!n || n>length) return NO;
        unsigned type=*p & 31;
        if (type==1 || type==5) {
            if (seen && *key!=(type==5)) return NO;
            *key=(type==5);
            seen=YES;
        }
        p+=n;
        length-=n;
    }
    return seen && !length;
}

// Preserve reference pictures if the caller changes mode mid-stream. The
// bounded history is submitted just once, without delivering duplicate images.
static OSStatus restoreSession(VTDecompressionSessionRef session, ABDecodeOrder *s) {
    s->disabled=YES;
    ABVideoClose(s->decoder);
    s->decoder=NULL;
    OSStatus result=noErr;
    for (NSData *packet in s->history) {
        // Callers can release compressed bytes immediately after a synchronous
        // decode. Reconstruct from our owned copy only if fallback is needed.
        size_t length=packet.length;
        CMBlockBufferRef data=NULL;
        CMSampleBufferRef sample=NULL;
        result=CMBlockBufferCreateWithMemoryBlock(NULL,NULL,length,NULL,NULL,0,length,0,&data);
        if (!result) result=CMBlockBufferReplaceDataBytes(packet.bytes,data,0,length);
        if (!result) result=CMSampleBufferCreateReady(NULL,data,s->description,1,0,NULL,1,&length,&sample);
        if (!result) result=VTDecompressionSessionDecodeFrame(session,sample,kVTDecodeFrame_DoNotOutputFrame,&replayFrame,NULL);
        if (sample) CFRelease(sample);
        if (data) CFRelease(data);
        if (result) break;
    }
    [s->history removeAllObjects];
    return result;
}

static BOOL decodePicture(ABDecodeOrder *s, CMSampleBufferRef sample, CVPixelBufferRef *result) {
    if (!sample || CMSampleBufferGetNumSamples(sample)!=1 ||
        CMTIME_IS_NUMERIC(CMSampleBufferGetPresentationTimeStamp(sample)) ||
        CMTIME_IS_NUMERIC(CMSampleBufferGetDecodeTimeStamp(sample))) return NO;
    CMBlockBufferRef block=CMSampleBufferGetDataBuffer(sample);
    size_t len=block ? CMBlockBufferGetDataLength(block) : 0;
    if (!len || len>16*1024*1024) return NO;
    CMFormatDescriptionRef desc=CMSampleBufferGetFormatDescription(sample);
    if (desc) {
        CMVideoDimensions size=CMVideoFormatDescriptionGetDimensions(desc);
        if (size.width!=s->size.width || size.height!=s->size.height) return NO;
        NSDictionary *ext=(__bridge NSDictionary *)CMFormatDescriptionGetExtensions(desc);
        if (![s->avcc isEqual:ext[(__bridge id)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms][@"avcC"]])
            return NO;
    }
    NSMutableData *packet=[NSMutableData dataWithLength:len];
    if (CMBlockBufferCopyDataBytes(block,0,len,packet.mutableBytes)) return NO;
    BOOL key=NO;
    unsigned prefix=1+(((const uint8_t *)s->avcc.bytes)[4]&3);
    if (!picture(packet.bytes,len,prefix,&key) || (!key && !s->decoder)) return NO;
    if (!key && (s->history.count>=600 || s->retained+len>64*1024*1024)) return NO;
    if (!s->decoder) s->decoder=ABVideoOpen(s->size.width,s->size.height,s->avcc.bytes,s->avcc.length);
    if (!s->decoder) return NO;
    CVPixelBufferRef buffer=NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(NULL,s->pool,&buffer)) return NO;
    if (ABVideoDecode(s->decoder,packet.bytes,len,key,buffer)) {
        CVPixelBufferRelease(buffer);
        return NO;
    }
    if (key) {
        [s->history removeAllObjects];
        s->retained=0;
    }
    [s->history addObject:packet];
    s->retained+=len;
    CVBufferSetAttachments(buffer,(__bridge CFDictionaryRef)s->color,kCVAttachmentMode_ShouldPropagate);
    *result=buffer;
    return YES;
}

OSStatus hao_ipa_VTDecompressionSessionDecodeFrame(VTDecompressionSessionRef session, CMSampleBufferRef sample,
                                        VTDecodeFrameFlags flags, void *ref, VTDecodeInfoFlags *info) {
    ABDecodeOrder *s=objc_getAssociatedObject((__bridge id)session,&orderKey);
    if (s) @synchronized (s) {
        if (!s->disabled) @autoreleasepool {
            CVPixelBufferRef buffer=NULL;
            if (!flags && decodePicture(s,sample,&buffer)) {
                if (info) *info=0;
                s->output.decompressionOutputCallback(s->output.decompressionOutputRefCon,ref,noErr,0,buffer,
                    CMSampleBufferGetPresentationTimeStamp(sample),CMSampleBufferGetDuration(sample));
                CVPixelBufferRelease(buffer);
                return noErr;
            }
            OSStatus err=restoreSession(session,s);
            if (err) return err;
        }
    }
    return VTDecompressionSessionDecodeFrame(session,sample,flags,ref,info);
}

void hao_ipa_VTDecompressionSessionInvalidate(VTDecompressionSessionRef session) {
    ABDecodeOrder *s=objc_getAssociatedObject((__bridge id)session,&orderKey);
    if (s) @synchronized (s) {
        s->disabled=YES;
        ABVideoClose(s->decoder);
        s->decoder=NULL;
        [s->history removeAllObjects];
    }
    VTDecompressionSessionInvalidate(session);
}

#ifdef AB_NATIVE_VIDEO_TEST
BOOL ABVideoTestIsActive(VTDecompressionSessionRef session) {
    ABDecodeOrder *state=objc_getAssociatedObject((__bridge id)session,&orderKey);
    return state && state->decoder && !state->disabled;
}
#endif
