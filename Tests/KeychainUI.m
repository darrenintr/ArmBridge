#import <Security/Security.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdio.h>

#ifndef __arm64__
#error ARM fixture only
#endif

static int checkInteraction(const char *context) {
    Boolean allowed = true;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    OSStatus status = SecKeychainGetUserInteractionAllowed(&allowed);
#pragma clang diagnostic pop
    if (status != errSecSuccess) {
        fprintf(stderr, "FAIL: %s could not query Keychain interaction (status %d)\n",
                context, (int)status);
        return 1;
    }
    if (allowed) {
        fprintf(stderr, "FAIL: Keychain interaction enabled on %s\n", context);
        return 1;
    }
    return 0;
}

int main(void) {
    int mainResult = checkInteraction("main thread");
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block int workerResult = 1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (pthread_main_np()) {
            fputs("FAIL: dispatch worker ran on the main thread\n", stderr);
        } else {
            workerResult = checkInteraction("dispatch worker");
        }
        dispatch_semaphore_signal(done);
    });
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC))) {
        fputs("FAIL: timed out waiting for dispatch worker\n", stderr);
        return 1;
    }
    if (mainResult || workerResult) return 1;

    puts("PASS: Keychain interaction disabled on main thread and dispatch worker");
    return 0;
}
