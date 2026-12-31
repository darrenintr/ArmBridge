// A translated client must receive the reply block from another process.
#import <Foundation/Foundation.h>
#import <unistd.h>
#import <stdlib.h>
@protocol Calculator
- (void)square:(NSInteger)number reply:(void (^)(NSInteger, int, BOOL))reply;
@end
#ifdef SERVICE
@interface CalculatorService : NSObject <Calculator, NSXPCListenerDelegate>
@end
@implementation CalculatorService
- (void)square:(NSInteger)n reply:(void (^)(NSInteger, int, BOOL))reply {
    NSString *home = NSHomeDirectory();
    BOOL contained = [home containsString:@"/Library/Containers/dev.local.ArmBridge.TestCalculator/Data"];
    reply(n*n, getpid(), contained);
}
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(Calculator)];
    connection.exportedObject = self;
    [connection resume];
    return YES;
}
@end
int main(void) {
    @autoreleasepool {
        NSXPCListener *listener = NSXPCListener.serviceListener;
        CalculatorService *service = [CalculatorService new];
        listener.delegate = service;
        [listener resume];
        dispatch_main();
    }
}
#else
int main(int argc, char **argv) {
    BOOL expectSandbox = argc == 1;
    @autoreleasepool {
        NSXPCConnection *connection = [[NSXPCConnection alloc] initWithServiceName:@"dev.local.ArmBridge.TestCalculator"];
        connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(Calculator)];
        [connection resume];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block int status = 1;
        id<Calculator> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            fprintf(stderr, "XPC: %s\n", error.localizedDescription.UTF8String);
            dispatch_semaphore_signal(done);
        }];
        [proxy square:19 reply:^(NSInteger value, int pid, BOOL contained) {
            printf("XPC client=%d service=%d value=%ld contained=%d\n",getpid(),pid,(long)value,contained);
            if (value == 361 && pid > 0 && pid != getpid() && contained == expectSandbox) status = 0;
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC))) return 2;
        [connection invalidate];
        return status;
    }
}
#endif
