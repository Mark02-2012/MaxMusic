#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "NativePrefetch.h"

// See NativePrefetch.h. Everything here goes through the app's own classes,
// looked up at runtime, so a missing class just makes the feature report
// "unavailable" instead of crashing.
//
// Behaviour of the app's classes (YouTube Music 9.44.2, from the binary):
//   -[YTPlayerPrefetchServiceImpl prefetchPlayerTransition:withPrefetchPlaybackContext:
//        viewportSizeProvider:mediaStickySettings:]
//     returns a YTPlayerPrefetchTask and sets it on the transition. The task's
//     state is 0 idle, 1 loading, 2 done, 3 failed (also used when an
//     argument is missing), 4 blocked by the app's remote config
//     (blockAllPlayerPrefetchRequests).
//   The task builds its request with YTPlaybackRequestFactoryImpl, which adds
//   all request metadata, and sends it with YTPlayerService
//   makePrefetchPlayerRequest:. On success the response is stored in the
//   task's _playerResponse ivar (a YTPlayerResponse) and the task's update
//   blocks are called with the task.
//   The task keeps only a weak reference to the transition, so the
//   transition is held here until the task finishes.

enum {
    YTMUTaskStateIdle = 0,
    YTMUTaskStateLoading = 1,
    YTMUTaskStateDone = 2,
    YTMUTaskStateFailed = 3,
    YTMUTaskStateBlocked = 4
};

@interface NSObject (YTMUNativePrefetchPrivate)
- (id)initWithNavigationEndpoint:(id)navigationEndpoint latencyLogger:(id)latencyLogger;
- (id)prefetchPlayerTransition:(id)transition withPrefetchPlaybackContext:(id)context viewportSizeProvider:(id)viewportSizeProvider mediaStickySettings:(id)mediaStickySettings;
- (void)addPrefetchTaskUpdateBlock:(void (^)(id task))block;
@end

@interface YTPlayerPrefetchServiceImpl : NSObject
@end

@interface YTAutoplayPrefetchController : NSObject
@end

// Captured from the app. Weak: the app owns these objects.
static __weak id gYTMUPrefetchService = nil;
static __weak id gYTMUAutoplayPrefetchController = nil;
static __weak id gYTMUAppViewportProvider = nil;
static __weak id gYTMUAppStickySettings = nil;
static NSString *gYTMUServiceSource = nil;   // how the service was found
// Set while this file calls the service (main thread), so its own call
// isn't mistaken for the app's.
static BOOL gYTMUOwnPrefetchCall = NO;

NSString *YTMUNativePrefetchStatusName(YTMUNativePrefetchStatus status) {
    switch (status) {
        case YTMUNativePrefetchStatusOK: return @"ok";
        case YTMUNativePrefetchStatusUnavailable: return @"unavailable";
        case YTMUNativePrefetchStatusBlocked: return @"blocked by app config";
        case YTMUNativePrefetchStatusRejected: return @"rejected by service";
        case YTMUNativePrefetchStatusFailed: return @"request failed";
        case YTMUNativePrefetchStatusTimedOut: return @"timed out";
        case YTMUNativePrefetchStatusCancelled: return @"cancelled";
    }
    return @"?";
}

static void ytmuCaptureService(id service, NSString *source) {
    if (!service) return;
    @synchronized ([YTMUNativePrefetcher class]) {
        if (gYTMUPrefetchService == service) return;
        gYTMUPrefetchService = service;
        gYTMUServiceSource = source;
    }
    NSLog(@"[YTMU] native prefetch: service captured via %@ (%@)", source, NSStringFromClass([service class]));
}

static id ytmuIvarObject(id obj, const char *name) {
    if (!obj) return nil;
    Ivar ivar = class_getInstanceVariable([obj class], name);
    if (!ivar) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') return nil;
    return object_getIvar(obj, ivar);
}

static id ytmuCurrentService(void) {
    id service = gYTMUPrefetchService;
    if (service) return service;
    // The autoplay prefetcher holds the same service.
    id controller = gYTMUAutoplayPrefetchController;
    service = ytmuIvarObject(controller, "_prefetchService");
    if (service) ytmuCaptureService(service, @"autoplay prefetch controller");
    return service;
}

%hook YTPlayerPrefetchServiceImpl
- (id)init {
    id service = %orig;
    ytmuCaptureService(service, @"init");
    return service;
}

// Every prefetch the app makes passes through here (the shorter variant
// calls this one). The app's own calls show which viewport provider and
// sticky settings it uses; ours are reused for consistency.
- (id)prefetchPlayerTransition:(id)transition withPrefetchPlaybackContext:(id)context expectedVisibility:(int)visibility viewportSizeProvider:(id)viewportSizeProvider mediaStickySettings:(id)mediaStickySettings {
    if (!gYTMUOwnPrefetchCall) {
        ytmuCaptureService(self, @"app prefetch");
        if (viewportSizeProvider) gYTMUAppViewportProvider = viewportSizeProvider;
        if (mediaStickySettings) gYTMUAppStickySettings = mediaStickySettings;
    }
    return %orig;
}
%end

%hook YTAutoplayPrefetchController
- (void)setAutoplayTransition:(id)transition {
    %orig;
    gYTMUAutoplayPrefetchController = self;
}
- (void)setMediaStickySettings:(id)settings {
    %orig;
    gYTMUAutoplayPrefetchController = self;
    if (settings) gYTMUAppStickySettings = settings;
}
%end

@implementation YTMUNativePrefetcher

+ (instancetype)shared {
    static YTMUNativePrefetcher *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [YTMUNativePrefetcher new]; });
    return shared;
}

static NSString *ytmuMissingClass(void) {
    for (NSString *name in @[@"YTICommand", @"YTIWatchEndpoint", @"YTPlayerTransition", @"YTIPrefetchPlaybackContext", @"YTPlayerPrefetchTask", @"MLFixedViewportSizeProvider"]) {
        if (!NSClassFromString(name)) return name;
    }
    return nil;
}

- (BOOL)isAvailable:(NSString **)why {
    NSString *missing = ytmuMissingClass();
    if (missing) {
        if (why) *why = [NSString stringWithFormat:@"class %@ not found in this app version", missing];
        return NO;
    }
    id service = ytmuCurrentService();
    if (!service) {
        if (why) *why = @"the app's prefetch service hasn't been created yet (play any song once, then try again)";
        return NO;
    }
    if (![service respondsToSelector:@selector(prefetchPlayerTransition:withPrefetchPlaybackContext:viewportSizeProvider:mediaStickySettings:)]) {
        if (why) *why = [NSString stringWithFormat:@"%@ has no prefetch method in this app version", NSStringFromClass([service class])];
        return NO;
    }
    return YES;
}

- (NSString *)diagnostics {
    id service = ytmuCurrentService();
    return [NSString stringWithFormat:@"service=%@%@ autoplayController=%@ appViewportProvider=%@ appStickySettings=%@ missingClass=%@",
        service ? NSStringFromClass([service class]) : @"none",
        service && gYTMUServiceSource ? [NSString stringWithFormat:@" (via %@)", gYTMUServiceSource] : @"",
        gYTMUAutoplayPrefetchController ? @"yes" : @"no",
        gYTMUAppViewportProvider ? NSStringFromClass([gYTMUAppViewportProvider class]) : @"none (using MLFixedViewportSizeProvider)",
        gYTMUAppStickySettings ? @"yes" : @"none",
        ytmuMissingClass() ?: @"none"];
}

static int ytmuTaskState(id task) {
    if (!task || ![task respondsToSelector:@selector(state)]) return -1;
    return ((int (*)(id, SEL))objc_msgSend)(task, @selector(state));
}

- (id)playerResponseForVideoId:(NSString *)videoId
                       timeout:(NSTimeInterval)timeout
                     cancelled:(BOOL (^)(void))cancelled
                        status:(YTMUNativePrefetchStatus *)outStatus
                        detail:(NSString **)outDetail {
    YTMUNativePrefetchStatus status = YTMUNativePrefetchStatusUnavailable;
    NSString *detail = nil;
    id response = nil;

    if ([NSThread isMainThread]) {
        detail = @"called on the main thread";
    } else if (videoId.length == 0) {
        status = YTMUNativePrefetchStatusRejected;
        detail = @"no video ID";
    } else if (![self isAvailable:&detail]) {
        status = YTMUNativePrefetchStatusUnavailable;
    } else {
        NSDate *started = [NSDate date];
        dispatch_semaphore_t changed = dispatch_semaphore_create(0);
        // Held until this method returns: the task only keeps a weak
        // reference to its transition.
        __block id transition = nil, task = nil, viewportProvider = nil, context = nil;
        __block NSString *setupError = nil;
        __block int initialState = -1;

        dispatch_sync(dispatch_get_main_queue(), ^{
            id service = ytmuCurrentService();
            if (!service) { setupError = @"prefetch service went away"; return; }
            @try {
                // The same kind of command the app uses to start a song.
                id watchEndpoint = [NSClassFromString(@"YTIWatchEndpoint") new];
                id command = [NSClassFromString(@"YTICommand") new];
                if (![watchEndpoint respondsToSelector:@selector(setVideoId:)] || ![command respondsToSelector:@selector(setWatchEndpoint:)]) {
                    setupError = @"YTIWatchEndpoint/YTICommand setters not found";
                    return;
                }
                ((void (*)(id, SEL, id))objc_msgSend)(watchEndpoint, @selector(setVideoId:), videoId);
                ((void (*)(id, SEL, id))objc_msgSend)(command, @selector(setWatchEndpoint:), watchEndpoint);

                transition = [[NSClassFromString(@"YTPlayerTransition") alloc] initWithNavigationEndpoint:command latencyLogger:nil];

                // Like the app's autoplay prefetcher: only the expected
                // start time is set.
                context = [NSClassFromString(@"YTIPrefetchPlaybackContext") new];
                if ([context respondsToSelector:@selector(setPlaybackBeginsInSeconds:)]) {
                    ((void (*)(id, SEL, uint32_t))objc_msgSend)(context, @selector(setPlaybackBeginsInSeconds:), 10);
                }

                viewportProvider = gYTMUAppViewportProvider ?: [[NSClassFromString(@"MLFixedViewportSizeProvider") alloc] init];

                gYTMUOwnPrefetchCall = YES;
                task = [service prefetchPlayerTransition:transition withPrefetchPlaybackContext:context viewportSizeProvider:viewportProvider mediaStickySettings:gYTMUAppStickySettings];
                gYTMUOwnPrefetchCall = NO;

                initialState = ytmuTaskState(task);
                if (task && (initialState == YTMUTaskStateIdle || initialState == YTMUTaskStateLoading) && [task respondsToSelector:@selector(addPrefetchTaskUpdateBlock:)]) {
                    // Copied explicitly: the task just adds it to an array.
                    void (^onUpdate)(id) = [^(id updatedTask) {
                        dispatch_semaphore_signal(changed);
                    } copy];
                    [task addPrefetchTaskUpdateBlock:onUpdate];
                }
            } @catch (NSException *e) {
                gYTMUOwnPrefetchCall = NO;
                setupError = [NSString stringWithFormat:@"exception: %@", e.reason ?: e.name];
            }
        });

        if (setupError) {
            status = YTMUNativePrefetchStatusUnavailable;
            detail = setupError;
        } else if (!task) {
            status = YTMUNativePrefetchStatusRejected;
            detail = @"the service returned no task";
        } else if (initialState == YTMUTaskStateBlocked) {
            status = YTMUNativePrefetchStatusBlocked;
            detail = @"blockAllPlayerPrefetchRequests is on in the app's config";
        } else if (initialState == YTMUTaskStateFailed) {
            status = YTMUNativePrefetchStatusRejected;
            detail = @"the service refused the request (state 3 before sending)";
        } else {
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
            int state = initialState;
            while (YES) {
                state = ytmuTaskState(task);
                if (state == YTMUTaskStateDone || state == YTMUTaskStateFailed || state == YTMUTaskStateBlocked) break;
                if (cancelled && cancelled()) { status = YTMUNativePrefetchStatusCancelled; detail = @"cancelled"; break; }
                if ([deadline timeIntervalSinceNow] <= 0) {
                    status = YTMUNativePrefetchStatusTimedOut;
                    detail = [NSString stringWithFormat:@"no answer after %.0fs (task state %d)", timeout, state];
                    break;
                }
                dispatch_semaphore_wait(changed, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)));
            }

            NSTimeInterval elapsed = -[started timeIntervalSinceNow];
            if (state == YTMUTaskStateDone) {
                __block id found = nil;
                dispatch_sync(dispatch_get_main_queue(), ^{ found = ytmuIvarObject(task, "_playerResponse"); });
                if (found) {
                    response = found;
                    status = YTMUNativePrefetchStatusOK;
                    detail = [NSString stringWithFormat:@"response in %.2fs", elapsed];
                } else {
                    status = YTMUNativePrefetchStatusFailed;
                    detail = [NSString stringWithFormat:@"task finished without a response (%.2fs)", elapsed];
                }
            } else if (state == YTMUTaskStateFailed) {
                status = YTMUNativePrefetchStatusFailed;
                detail = [NSString stringWithFormat:@"the app's request failed after %.2fs", elapsed];
            } else if (state == YTMUTaskStateBlocked) {
                status = YTMUNativePrefetchStatusBlocked;
                detail = @"blocked by the app's config";
            }
        }

        // Released on the main thread, where the app's objects live.
        dispatch_async(dispatch_get_main_queue(), ^{
            transition = nil; task = nil; viewportProvider = nil; context = nil;
        });
    }

    if (outStatus) *outStatus = status;
    if (outDetail) *outDetail = detail;
    return response;
}

@end

