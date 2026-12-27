#import <Foundation/Foundation.h>

// Native player-response prefetch for playlist downloads.
//
// Uses the app's own YTPlayerPrefetchService (the same service YouTube Music
// uses to load the next song in the queue ahead of time). The app builds the
// /player request itself, including all request and integrity metadata; this
// code never sees or handles any token. Nothing is played and the player's
// queue is not touched.
//
// Only the playlist downloader uses this. Single-track downloads don't.

typedef NS_ENUM(NSInteger, YTMUNativePrefetchStatus) {
    YTMUNativePrefetchStatusOK,
    YTMUNativePrefetchStatusUnavailable,   // service not found yet, or classes missing in this app version
    YTMUNativePrefetchStatusBlocked,       // the app's remote config has prefetching switched off
    YTMUNativePrefetchStatusRejected,      // the service refused the request before sending it
    YTMUNativePrefetchStatusFailed,        // the request was sent and failed
    YTMUNativePrefetchStatusTimedOut,
    YTMUNativePrefetchStatusCancelled
};

@interface YTMUNativePrefetcher : NSObject
+ (instancetype)shared;

// Whether the app's prefetch service has been found. Any thread.
- (BOOL)isAvailable:(NSString **)why;

// One line describing what has been captured from the app (for the log).
- (NSString *)diagnostics;

// Asks the app to prefetch the player response for one song and waits for
// it. Blocking: call from a background thread, never the main thread.
// Returns the app's own YTPlayerResponse, or nil with a status and detail.
// `cancelled` is polled while waiting.
- (id)playerResponseForVideoId:(NSString *)videoId
                       timeout:(NSTimeInterval)timeout
                     cancelled:(BOOL (^)(void))cancelled
                        status:(YTMUNativePrefetchStatus *)status
                        detail:(NSString **)detail;
@end

NSString *YTMUNativePrefetchStatusName(YTMUNativePrefetchStatus status);

