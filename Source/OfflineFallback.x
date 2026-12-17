#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Network/Network.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "OfflineFallback.h"
#import "Player/YTMOfflinePlayerManager.h"
#import "Utils/YTMDownloadMetadata.h"

// See OfflineFallback.h.
//
// How the app's queue behaves (YouTube Music 9.44.2, from the binary):
//   Every song change goes through
//     -[YTQueueController playItemAtIndex:autoplaySource:isPlaybackControllerInternalTransition:atStartTime:]
//   (queue taps, the play button, next/previous, autoplay at the end of a
//   song). Afterwards the player reports, on the same queue controller:
//     playbackControllerDidLoadPlayerWithPlaybackData:   the song loaded
//     playbackControllerDidFailWithError:                 it failed
//     contentVideoMediaTimeDidChangeToTime:totalMediaTime: it's playing (time ticks)
//   When a song fails, the app may skip ahead by itself through
//   handleAutoplayForUnplayableVideoID: / advanceToNextWithAutoplay:...
//
// Once the app has a song's player response, NativePlayerIntegration.x
// already makes the online player use the downloaded file. This module
// covers the case where the response never arrives.

static const double kStallSeconds = 3.0;          // "takes more than 3s to load"
static const double kOfflineStallSeconds = 0.4;   // when the phone is known to be offline
static const double kNetworkStableSeconds = 3.0;  // connection must be back this long before going online
static const NSUInteger kMaxLocalSongs = 100;

BOOL gYTMUPlayThroughActive = NO;

#pragma mark - Log

static void ytmuFallbackLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void ytmuFallbackLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[YTMU fallback] %@", message);

    static dispatch_queue_t logQueue;
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        logQueue = dispatch_queue_create("ytmu.fallback.log", DISPATCH_QUEUE_SERIAL);
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    });
    NSString *line = [NSString stringWithFormat:@"%@  %@\n", [formatter stringFromDate:[NSDate date]], message];
    dispatch_async(logQueue, ^{
        NSURL *documents = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
        NSURL *folder = [documents URLByAppendingPathComponent:@"YTMusicUltimate"];
        [[NSFileManager defaultManager] createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *logURL = [folder URLByAppendingPathComponent:@"fallback_log.txt"];
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:logURL.path error:nil];
        if ([attrs fileSize] > 1024 * 1024) [[NSFileManager defaultManager] removeItemAtURL:logURL error:nil];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingToURL:logURL error:nil];
        if (handle) {
            [handle seekToEndOfFile];
            [handle writeData:data];
            [handle closeFile];
        } else {
            [data writeToURL:logURL atomically:YES];
        }
    });
}

#pragma mark - Settings

static BOOL ytmuFallbackEnabled(void) {
    NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    id value = prefs[@"offlineFallback"];
    return value ? [value boolValue] : YES;
}

#pragma mark - Small helpers

static id ytmuGet(id target, NSString *selectorName) {
    if (!target) return nil;
    SEL sel = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:sel]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(target, sel);
    } @catch (NSException *e) {
        return nil;
    }
}

static NSUInteger ytmuQueueCount(id queue) {
    if (![queue respondsToSelector:@selector(queueCount)]) return 0;
    return ((NSUInteger (*)(id, SEL))objc_msgSend)(queue, @selector(queueCount));
}

static NSInteger ytmuNowPlayingIndex(id queue) {
    if (![queue respondsToSelector:@selector(nowPlayingIndex)]) return -1;
    return (NSInteger)((NSUInteger (*)(id, SEL))objc_msgSend)(queue, @selector(nowPlayingIndex));
}

static id ytmuQueueItem(id queue, NSInteger index) {
    if (index < 0 || (NSUInteger)index >= ytmuQueueCount(queue)) return nil;
    if (![queue respondsToSelector:@selector(queueItemAtIndex:)]) return nil;
    @try {
        return ((id (*)(id, SEL, NSUInteger))objc_msgSend)(queue, @selector(queueItemAtIndex:), (NSUInteger)index);
    } @catch (NSException *e) {
        return nil;
    }
}

static BOOL ytmuIsRemoteQueue(id queue) {
    if (![queue respondsToSelector:@selector(isMDXRemoteQueue)]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(queue, @selector(isMDXRemoteQueue));
}

static NSString *ytmuPlainText(id formattedString) {
    NSString *text = ytmuGet(formattedString, @"stringWithFormattingRemoved");
    if ([text isKindOfClass:[NSString class]] && text.length > 0) return text;
    NSMutableString *joined = [NSMutableString string];
    for (id run in ytmuGet(formattedString, @"runsArray")) {
        NSString *part = ytmuGet(run, @"text");
        if ([part isKindOfClass:[NSString class]]) [joined appendString:part];
    }
    return joined.length > 0 ? joined : nil;
}

// A queue item can have a song version and a music-video version; the
// download may be stored under either ID.
static NSArray<NSString *> *ytmuItemVideoIds(id item) {
    NSMutableOrderedSet<NSString *> *ids = [NSMutableOrderedSet orderedSet];
    for (NSString *rendererName in @[@"videoRenderer", @"audioModeRenderer", @"videoModeRenderer"]) {
        NSString *videoId = ytmuGet(ytmuGet(item, rendererName), @"videoId");
        if ([videoId isKindOfClass:[NSString class]] && videoId.length > 0) [ids addObject:videoId];
    }
    return ids.array;
}

static NSString *ytmuItemTitle(id item) {
    return ytmuPlainText(ytmuGet(ytmuGet(item, @"videoRenderer"), @"title")) ?: @"?";
}

// videoId -> downloaded file name, for files that exist.
static NSDictionary<NSString *, NSString *> *ytmuLocalFilesByVideoId(void) {
    NSURL *documents = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSString *folder = [documents URLByAppendingPathComponent:@"YTMusicUltimate"].path;
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    NSDictionary *all = [YTMDownloadMetadata allMetadata];
    for (NSString *file in all) {
        NSDictionary *meta = all[file];
        if (![meta isKindOfClass:[NSDictionary class]]) continue;
        NSString *videoId = meta[@"videoId"];
        if (![videoId isKindOfClass:[NSString class]] || videoId.length == 0) continue;
        if (![[NSFileManager defaultManager] fileExistsAtPath:[folder stringByAppendingPathComponent:file]]) continue;
        map[videoId] = file;
    }
    return map;
}

static NSString *ytmuLocalFileForIds(NSArray<NSString *> *ids, NSDictionary<NSString *, NSString *> *map) {
    for (NSString *videoId in ids) {
        if (map[videoId]) return map[videoId];
    }
    return nil;
}

#pragma mark - State (main thread)

static __weak id gQueue = nil;

// The song change being watched.
static NSUInteger gAttemptToken = 0;
static NSInteger gAttemptIndex = -1;
static NSArray<NSString *> *gAttemptIds = nil;
static NSString *gAttemptTitle = nil;
static CFAbsoluteTime gAttemptStart = 0;
static double gAttemptStartTime = 0;
static BOOL gAttemptLoaded = NO, gAttemptFailed = NO, gAttemptDone = NO;
static NSUInteger gAttemptTicks = 0;
static double gAttemptLastMediaTime = -1;

static CFAbsoluteTime gLastTickAt = 0;
static CFAbsoluteTime gUserIntentAt = 0;
static BOOL gSeenLoadSignal = NO, gSeenTickSignal = NO;
static NSInteger gExpectedAttemptIndex = -1;   // our own return to the online queue

static BOOL gNetworkKnown = NO, gNetworkUp = YES;
static CFAbsoluteTime gNetworkUpSince = 0;

// The fallback itself.
static BOOL gSessionActive = NO;
static BOOL gSessionExhausted = NO;   // played all downloaded songs; waiting for the connection
static BOOL gSessionReleasing = NO;   // handing back to the online player
static NSArray<NSString *> *gSessionFiles = nil;
static NSArray<NSNumber *> *gSessionQueueIndices = nil;
static NSInteger gSessionLastFinishedQueueIndex = -1;
static NSInteger gSessionLocalIndex = -1;   // which local song is playing
// Tandem: during a fallback either player can have the music. YES once the
// online player has taken over the same song (you pressed its play
// button); the downloaded copy waits, paused, to take over again.
static BOOL gOnlineHasMusic = NO;
static NSInteger gTandemQueueIndex = -1;     // the song both players share
static double gLastTickMediaTime = 0;        // online player's position
// Our own song changes go through the same command path as yours; this
// keeps them from ending the fallback.
static CFAbsoluteTime gOwnNavigationUntil = 0;
static NSInteger gLastTickQueueIndex = -1;
static CFAbsoluteTime gSessionStarted = 0;
static YTMOfflineRepeatMode gSavedRepeatMode = YTMOfflineRepeatModeAll;
static BOOL gSavedShuffle = NO;

static NSString *ytmuNetworkText(void) {
    if (!gNetworkKnown) return @"unknown";
    if (!gNetworkUp) return @"offline";
    return [NSString stringWithFormat:@"online %.0fs", CFAbsoluteTimeGetCurrent() - gNetworkUpSince];
}

static BOOL ytmuNetworkStable(void) {
    if (!gNetworkKnown) return YES;   // no monitor: assume a boundary is a fine time to try
    return gNetworkUp && CFAbsoluteTimeGetCurrent() - gNetworkUpSince >= kNetworkStableSeconds;
}

BOOL YTMUOfflineFallbackHoldsOnline(void) {
    if (!gSessionActive || gSessionReleasing || gOnlineHasMusic) return NO;
    return [[YTMOfflinePlayerManager sharedManager] isPlaying];
}

#pragma mark - Notice pill

static void ytmuShowNotice(NSString *text, NSString *symbol) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = [UIApplication sharedApplication].keyWindow;
        if (!window) return;
        UIView *pill = [UIView new];
        pill.userInteractionEnabled = NO;
        pill.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.94];
        pill.layer.cornerRadius = 18;
        pill.layer.shadowColor = UIColor.blackColor.CGColor;
        pill.layer.shadowOpacity = 0.3;
        pill.layer.shadowRadius = 10;
        pill.layer.shadowOffset = CGSizeMake(0, 4);

        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold];
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:config]];
        icon.tintColor = UIColor.whiteColor;
        UILabel *label = [UILabel new];
        label.text = text;
        label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        label.textColor = UIColor.whiteColor;
        [label sizeToFit];
        [pill addSubview:icon];
        [pill addSubview:label];

        CGFloat maxWidth = window.bounds.size.width - 40;
        CGFloat labelWidth = MIN(label.bounds.size.width, maxWidth - 50);
        CGFloat width = labelWidth + 50, height = 36;
        pill.frame = CGRectMake((window.bounds.size.width - width) / 2, MAX(window.safeAreaInsets.top, 20) + 8, width, height);
        icon.frame = CGRectMake(14, (height - 18) / 2, 18, 18);
        icon.contentMode = UIViewContentModeScaleAspectFit;
        label.frame = CGRectMake(38, 0, labelWidth, height);
        label.lineBreakMode = NSLineBreakByTruncatingTail;

        pill.alpha = 0;
        pill.transform = CGAffineTransformMakeTranslation(0, -20);
        [window addSubview:pill];
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.3 options:0 animations:^{
            pill.alpha = 1;
            pill.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.3 delay:2.6 options:0 animations:^{
                pill.alpha = 0;
                pill.transform = CGAffineTransformMakeTranslation(0, -20);
            } completion:^(BOOL done) {
                [pill removeFromSuperview];
            }];
        }];
    });
}

#pragma mark - Session

static void ytmuEndSession(NSString *reason, BOOL handBackToOnline) {
    if (!gSessionActive) return;
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    ytmuFallbackLog(@"■ fallback ended after %.0fs: %@", CFAbsoluteTimeGetCurrent() - gSessionStarted, reason);
    gSessionReleasing = YES;
    manager.repeatMode = gSavedRepeatMode;
    manager.isShuffleEnabled = gSavedShuffle;
    if (handBackToOnline) [manager markOnlinePlayerActive];   // stops the local copy
    gSessionActive = NO;
    gSessionExhausted = NO;
    gSessionReleasing = NO;
    gOnlineHasMusic = NO;
    gTandemQueueIndex = -1;
    gSessionFiles = nil;
    gSessionQueueIndices = nil;
}

void YTMUOfflineFallbackUserNavigated(NSString *reason) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ YTMUOfflineFallbackUserNavigated(reason); });
        return;
    }
    if (!gSessionActive) return;
    if (CFAbsoluteTimeGetCurrent() < gOwnNavigationUntil) {
        ytmuFallbackLog(@"  (song command from our own hand-over; fallback continues)");
        return;
    }
    ytmuEndSession(reason ?: @"you picked something to play", NO);
}

// Plays the downloaded copies from queue index `startIndex` on: that song,
// then every later queue song that's downloaded.
static BOOL ytmuStartSession(NSInteger startIndex, NSString *reason, double startTime) {
    id queue = gQueue;
    if (!queue) return NO;
    NSDictionary<NSString *, NSString *> *local = ytmuLocalFilesByVideoId();
    NSUInteger count = ytmuQueueCount(queue);
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    NSMutableArray<NSNumber *> *indices = [NSMutableArray array];
    NSMutableArray<NSString *> *preview = [NSMutableArray array];
    for (NSUInteger i = (NSUInteger)startIndex; i < count && files.count < kMaxLocalSongs; i++) {
        id item = ytmuQueueItem(queue, i);
        NSString *file = ytmuLocalFileForIds(ytmuItemVideoIds(item), local);
        if (preview.count < 8) [preview addObject:[NSString stringWithFormat:@"%lu:%@%@", (unsigned long)i, file ? @"✓" : @"✕", ytmuItemTitle(item)]];
        if (!file || [files containsObject:file]) continue;
        [files addObject:file];
        [indices addObject:@(i)];
    }
    if (files.count == 0 || indices.firstObject.integerValue != startIndex) {
        ytmuFallbackLog(@"  could not start fallback at queue %ld: no downloaded copy found", (long)startIndex);
        return NO;
    }

    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    if (!gSessionActive) {
        gSavedRepeatMode = manager.repeatMode;
        gSavedShuffle = manager.isShuffleEnabled;
        gSessionStarted = CFAbsoluteTimeGetCurrent();
    }
    manager.repeatMode = YTMOfflineRepeatModeOff;   // the queue order decides what's next
    manager.isShuffleEnabled = NO;
    gSessionActive = YES;
    gSessionExhausted = NO;
    gSessionReleasing = NO;
    gSessionFiles = files;
    gSessionQueueIndices = indices;
    gSessionLastFinishedQueueIndex = startIndex - 1;
    gSessionLocalIndex = -1;
    gOnlineHasMusic = NO;
    gTandemQueueIndex = startIndex;

    ytmuFallbackLog(@"⤵ FALLBACK (%@): playing the downloaded copy of queue %ld '%@'; %lu downloaded song(s) from here on; queue ahead: %@",
        reason, (long)startIndex, ytmuItemTitle(ytmuQueueItem(queue, startIndex)), (unsigned long)files.count, [preview componentsJoinedByString:@" | "]);
    [manager playPlaylist:files startIndex:0];   // also pauses the online player
    if (startTime > 1.0) {
        // Continue where the other player was, not from the start.
        [manager seekToTime:startTime];
        ytmuFallbackLog(@"  continuing the downloaded copy at %.1fs", startTime);
    }
    ytmuShowNotice(@"Playing your downloaded copy", @"arrow.down.circle.fill");
    return YES;
}

// Continues the online queue at `queueIndex` (after local songs played).
static void ytmuReturnToOnline(NSInteger queueIndex, NSString *reason) {
    if (!gSessionActive) return;
    id queue = gQueue;
    NSUInteger count = ytmuQueueCount(queue);
    if (!queue || queueIndex < 0 || (NSUInteger)queueIndex >= count) {
        ytmuFallbackLog(@"⤴ %@, but the queue has nothing after index %ld (count %lu); stopping here", reason, (long)queueIndex - 1, (unsigned long)count);
        ytmuEndSession(@"end of queue", YES);
        return;
    }
    id item = ytmuQueueItem(queue, queueIndex);
    ytmuFallbackLog(@"⤴ back to the online queue (%@): queue %ld '%@' [%@], network %@",
        reason, (long)queueIndex, ytmuItemTitle(item), [ytmuItemVideoIds(item) componentsJoinedByString:@","], ytmuNetworkText());
    ytmuEndSession(reason, YES);
    gExpectedAttemptIndex = queueIndex;
    gUserIntentAt = CFAbsoluteTimeGetCurrent();
    gOwnNavigationUntil = gUserIntentAt + 2.0;
    @try {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(queue, @selector(playItemAtIndex:), (NSUInteger)queueIndex);
    } @catch (NSException *e) {
        ytmuFallbackLog(@"  playItemAtIndex: threw %@", e.reason);
    }
    ytmuShowNotice(@"Back online", @"wifi");
}

#pragma mark - Watching song changes

static void ytmuCheckAttempt(NSUInteger token, NSString *why) {
    if (token != gAttemptToken || gAttemptDone) return;
    double elapsed = CFAbsoluteTimeGetCurrent() - gAttemptStart;
    if (gAttemptTicks >= 2) { gAttemptDone = YES; return; }

    if (gAttemptLoaded && !gAttemptFailed) {
        ytmuFallbackLog(@"  queue %ld loaded but not playing after %.1fs (paused or buffering); not switching", (long)gAttemptIndex, elapsed);
        return;
    }
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    if (!gSessionActive && manager.isOfflinePlayerActive && manager.isPlaying) {
        ytmuFallbackLog(@"  queue %ld not loaded, but a downloaded song started from Downloads is already playing; leaving it", (long)gAttemptIndex);
        gAttemptDone = YES;
        return;
    }
    BOOL trusted = gSeenLoadSignal || gSeenTickSignal || (gNetworkKnown && !gNetworkUp);
    if (!trusted) {
        ytmuFallbackLog(@"  queue %ld hasn't loaded after %.1fs, but no load/playing signal has been seen yet this session, so it can't be judged; not switching", (long)gAttemptIndex, elapsed);
        return;
    }
    NSString *file = ytmuLocalFileForIds(gAttemptIds, ytmuLocalFilesByVideoId());
    if (!file) {
        ytmuFallbackLog(@"  queue %ld '%@' stalled (%@, %.1fs, network %@) and isn't downloaded; nothing to fall back to",
            (long)gAttemptIndex, gAttemptTitle, why, elapsed, ytmuNetworkText());
        gAttemptDone = YES;
        return;
    }
    if (!ytmuFallbackEnabled()) {
        ytmuFallbackLog(@"  queue %ld stalled and is downloaded, but Offline Fallback is off", (long)gAttemptIndex);
        gAttemptDone = YES;
        return;
    }
    gAttemptDone = YES;
    ytmuStartSession(gAttemptIndex, [NSString stringWithFormat:@"%@ after %.1fs, network %@", why, elapsed, ytmuNetworkText()], gAttemptStartTime);
}

static void ytmuAttemptStarted(id queue, NSInteger index, int autoplaySource, BOOL internal, double startTime) {
    gQueue = queue;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    id item = ytmuQueueItem(queue, index);
    NSMutableArray<NSString *> *ids = [ytmuItemVideoIds(item) mutableCopy];
    NSString *nowPlayingId = ytmuGet(queue, @"nowPlayingVideoID");
    if ([nowPlayingId isKindOfClass:[NSString class]] && nowPlayingId.length > 0 && ![ids containsObject:nowPlayingId]) [ids insertObject:nowPlayingId atIndex:0];

    BOOL ours = (gExpectedAttemptIndex == index);
    gExpectedAttemptIndex = -1;
    BOOL userIntent = now - gUserIntentAt < 2.0;
    BOOL recentlyPlaying = gLastTickAt > 0 && now - gLastTickAt < 15.0;
    NSString *origin = ours ? @"return-to-online" : (internal ? @"gapless" : (userIntent ? @"user" : @"auto"));
    NSString *local = ytmuLocalFileForIds(ids, ytmuLocalFilesByVideoId());

    gAttemptToken++;
    gAttemptIndex = index;
    gAttemptIds = ids;
    gAttemptTitle = ytmuItemTitle(item);
    gAttemptStart = now;
    gAttemptStartTime = startTime;
    gAttemptLoaded = gAttemptFailed = gAttemptDone = NO;
    gAttemptTicks = 0;
    gAttemptLastMediaTime = -1;

    ytmuFallbackLog(@"▶ song change #%lu: queue %ld/%lu '%@' [%@] origin=%@ autoplaySource=%d downloaded=%@ network=%@ lastTick=%@ session=%@",
        (unsigned long)gAttemptToken, (long)index, (unsigned long)ytmuQueueCount(queue), gAttemptTitle, [ids componentsJoinedByString:@","],
        origin, autoplaySource, local ? @"yes" : @"no", ytmuNetworkText(),
        gLastTickAt > 0 ? [NSString stringWithFormat:@"%.1fs ago", now - gLastTickAt] : @"never",
        gSessionActive ? @"active" : @"none");

    // A song change while a fallback is playing that we didn't ask for:
    // the user (or the app) moved on.
    if (gSessionActive && !ours && gOnlineHasMusic) {
        if (index == gTandemQueueIndex) {
            ytmuFallbackLog(@"  same song the online player already has; ignoring");
            gAttemptDone = YES;
            return;
        }
        // The online player moved on to another song: the downloaded copy
        // of the previous one isn't needed anymore.
        ytmuEndSession(@"the online player moved to another song", NO);
    }
    if (gSessionActive && !ours) {
        NSInteger playingIndex = (gSessionLocalIndex >= 0 && gSessionLocalIndex < (NSInteger)gSessionQueueIndices.count) ? gSessionQueueIndices[gSessionLocalIndex].integerValue : -1;
        if (index == playingIndex) {
            ytmuFallbackLog(@"  same song as the local copy that's playing; ignoring");
            gAttemptDone = YES;
            return;
        }
        if (local && ytmuFallbackEnabled() && YTMUOfflineFallbackHoldsOnline()) {
            ytmuFallbackLog(@"  fallback running and this song is downloaded too; switching the local copy to it");
            gAttemptDone = YES;
            ytmuStartSession(index, @"moved to another downloaded song", 0);
            return;
        }
        ytmuEndSession(@"moved to a song that isn't downloaded", YES);
    }

    if (!ytmuFallbackEnabled()) return;
    if (gYTMUPlayThroughActive) { ytmuFallbackLog(@"  not watching: playlist play-through is running"); return; }
    if (ytmuIsRemoteQueue(queue)) { ytmuFallbackLog(@"  not watching: casting"); return; }
    if (!(ours || internal || userIntent || recentlyPlaying)) {
        ytmuFallbackLog(@"  not watching: nothing was playing and no tap (probably the app restoring the queue)");
        return;
    }

    double delay = (gNetworkKnown && !gNetworkUp) ? kOfflineStallSeconds : kStallSeconds;
    NSUInteger token = gAttemptToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ytmuCheckAttempt(token, delay < 1 ? @"phone offline" : @"no load within 3s");
    });
    // A later look, for the log only.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != gAttemptToken || gAttemptTicks >= 2) return;
        ytmuFallbackLog(@"  status after 10s for #%lu: loaded=%@ failed=%@ ticks=%lu session=%@ network=%@",
            (unsigned long)token, gAttemptLoaded ? @"yes" : @"no", gAttemptFailed ? @"yes" : @"no", (unsigned long)gAttemptTicks,
            gSessionActive ? @"active" : @"none", ytmuNetworkText());
    });
}

static void ytmuTick(double mediaTime, double totalTime) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!gSeenTickSignal) ytmuFallbackLog(@"(playing-time signal works: first tick at %.1fs of %.1fs)", mediaTime, totalTime);
    gSeenTickSignal = YES;
    if (gLastTickAt > 0 && now - gLastTickAt > 5.0 && !gSessionActive) {
        ytmuFallbackLog(@"  playing again after %.1fs without progress (pause, buffering or a stall) at %.1fs/%.1fs", now - gLastTickAt, mediaTime, totalTime);
    }
    gLastTickAt = now;
    gLastTickMediaTime = mediaTime;
    gLastTickQueueIndex = ytmuNowPlayingIndex(gQueue);

    if (gAttemptDone || gAttemptIndex < 0) return;
    // Ticks from the previous song can still arrive right after a change.
    if (gAttemptTicks == 0 && mediaTime > gAttemptStartTime + 8.0) return;
    if (gAttemptLastMediaTime < 0 || mediaTime > gAttemptLastMediaTime + 0.01) gAttemptTicks++;
    gAttemptLastMediaTime = mediaTime;
    if (gAttemptTicks == 2) {
        ytmuFallbackLog(@"  queue %ld playing %.2fs after the change", (long)gAttemptIndex, now - gAttemptStart);
        gAttemptDone = YES;
    }
}

#pragma mark - Hooks

%hook YTQueueController

// Queue taps and the play button come through here first.
- (void)playItemAtIndex:(NSUInteger)index {
    gUserIntentAt = CFAbsoluteTimeGetCurrent();
    %orig;
}

// Every song change.
- (void)playItemAtIndex:(NSUInteger)index autoplaySource:(int)autoplaySource isPlaybackControllerInternalTransition:(BOOL)internal atStartTime:(double)startTime {
    %orig;
    @try {
        ytmuAttemptStarted(self, (NSInteger)index, autoplaySource, internal, startTime);
    } @catch (NSException *e) {
        ytmuFallbackLog(@"error watching song change: %@", e.reason);
    }
}

- (void)contentVideoMediaTimeDidChangeToTime:(double)time totalMediaTime:(double)totalTime {
    %orig;
    ytmuTick(time, totalTime);
}

- (void)playbackControllerDidLoadPlayerWithPlaybackData:(id)playbackData {
    %orig;
    if (!gSeenLoadSignal) ytmuFallbackLog(@"(loaded signal works)");
    gSeenLoadSignal = YES;
    gQueue = self;
    if (gAttemptIndex >= 0 && !gAttemptLoaded) {
        gAttemptLoaded = YES;
        NSString *nowPlaying = ytmuGet(self, @"nowPlayingVideoID");
        ytmuFallbackLog(@"  queue %ld loaded after %.2fs (now playing id %@)%@", (long)gAttemptIndex, CFAbsoluteTimeGetCurrent() - gAttemptStart, nowPlaying,
            gSessionActive ? @"; fallback is playing, so the online player stays paused" : @"");
    }
}

- (void)playbackControllerDidFailWithError:(id)error {
    NSError *err = [error isKindOfClass:[NSError class]] ? error : nil;
    ytmuFallbackLog(@"  player error for queue %ld: %@ %ld %@", (long)gAttemptIndex, err.domain ?: NSStringFromClass([error class]), (long)err.code, err.localizedDescription ?: @"");
    if (gAttemptIndex >= 0 && !gAttemptDone && gAttemptTicks < 2) {
        gAttemptFailed = YES;
        ytmuCheckAttempt(gAttemptToken, @"load failed");
    }
    %orig;
}

// While a local copy plays, the app must not skip ahead on its own because
// the online load of that same song failed.
- (void)handleAutoplayForUnplayableVideoID:(id)videoId {
    if (YTMUOfflineFallbackHoldsOnline()) {
        ytmuFallbackLog(@"  blocked the app's skip of unplayable %@ (its downloaded copy is playing)", videoId);
        return;
    }
    %orig;
}

- (void)advanceToNextWithAutoplay:(BOOL)autoplay isPlaybackControllerInternalTransition:(BOOL)internal unplayableVideoID:(id)videoId {
    if (YTMUOfflineFallbackHoldsOnline() && videoId) {
        ytmuFallbackLog(@"  blocked the app's skip past unplayable %@ (its downloaded copy is playing)", videoId);
        return;
    }
    %orig;
}

%end

#pragma mark - Local player events

// The local player moved to another song. When it moved on by one, the
// previous song finished (or was skipped): that's the moment to go back
// online if the connection has returned.
static void ytmuLocalTrackChanged(void) {
    if (!gSessionActive || gSessionReleasing || gOnlineHasMusic) return;
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    if (![manager.playlist isEqualToArray:gSessionFiles]) {
        ytmuEndSession(@"something else was started in Downloads", NO);
        return;
    }
    NSInteger localIndex = manager.currentIndex;
    if (localIndex < 0 || localIndex >= (NSInteger)gSessionQueueIndices.count) return;
    NSInteger previous = gSessionLocalIndex;
    gSessionLocalIndex = localIndex;
    gTandemQueueIndex = gSessionQueueIndices[localIndex].integerValue;
    ytmuFallbackLog(@"  local: now playing %@ (queue %@)", manager.currentFileName, gSessionQueueIndices[localIndex]);
    if (previous < 0 || localIndex != previous + 1) return;

    NSInteger finished = gSessionQueueIndices[previous].integerValue;
    gSessionLastFinishedQueueIndex = finished;
    if (ytmuNetworkStable()) {
        ytmuFallbackLog(@"  local song for queue %ld finished and the connection is back (%@)", (long)finished, ytmuNetworkText());
        ytmuReturnToOnline(finished + 1, @"connection back at the end of a song");
    } else {
        ytmuFallbackLog(@"  local song for queue %ld finished; still %@, continuing with the next downloaded song", (long)finished, ytmuNetworkText());
    }
}

static void ytmuLocalStateChanged(void) {
    if (!gSessionActive || gSessionReleasing || gOnlineHasMusic) return;
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    if (!manager.isOfflinePlayerActive) {
        // The online player started (the downloaded copy was paused): it
        // has the music now; the downloaded copy stands by for this song.
        gOnlineHasMusic = YES;
        ytmuFallbackLog(@"\u21C4 the online player started on its own; downloaded copy of queue %ld stands by", (long)gTandemQueueIndex);
    }
}

// The last downloaded song ended: the local player stops there (repeat is
// off during a fallback).
static void ytmuLocalItemEnded(void) {
    if (!gSessionActive || gSessionReleasing || gSessionExhausted || gOnlineHasMusic) return;
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    NSInteger localIndex = manager.currentIndex;
    if (!manager.isOfflinePlayerActive || localIndex < 0 || localIndex != (NSInteger)gSessionFiles.count - 1) return;
    if (![gSessionFiles[localIndex] isEqualToString:manager.currentFileName]) return;

    NSInteger finished = gSessionQueueIndices[localIndex].integerValue;
    gSessionLastFinishedQueueIndex = finished;
    if (ytmuNetworkStable()) {
        ytmuFallbackLog(@"  last downloaded song (queue %ld) finished and the connection is back (%@)", (long)finished, ytmuNetworkText());
        ytmuReturnToOnline(finished + 1, @"connection back after the last downloaded song");
    } else {
        gSessionExhausted = YES;
        ytmuFallbackLog(@"  last downloaded song (queue %ld) finished; still %@; will continue online when the connection returns", (long)finished, ytmuNetworkText());
    }
}

#pragma mark - Network

static nw_path_monitor_t gPathMonitor;

static void ytmuStartNetworkMonitor(void) {
    gPathMonitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(gPathMonitor, dispatch_get_main_queue());
    nw_path_monitor_set_update_handler(gPathMonitor, ^(nw_path_t path) {
        BOOL up = nw_path_get_status(path) == nw_path_status_satisfied;
        BOOL changed = !gNetworkKnown || up != gNetworkUp;
        gNetworkKnown = YES;
        if (!changed) return;
        gNetworkUp = up;
        if (up) gNetworkUpSince = CFAbsoluteTimeGetCurrent();
        ytmuFallbackLog(@"network: %@%@", up ? @"online" : @"OFFLINE",
            nw_path_uses_interface_type(path, nw_interface_type_wifi) ? @" (wifi)" : (nw_path_uses_interface_type(path, nw_interface_type_cellular) ? @" (cellular)" : @""));
        if (up && gSessionActive && gSessionExhausted) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kNetworkStableSeconds + 0.2) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (gSessionActive && gSessionExhausted && ytmuNetworkStable()) {
                    ytmuReturnToOnline(gSessionLastFinishedQueueIndex + 1, @"connection back after the downloaded songs ran out");
                }
            });
        }
    });
    nw_path_monitor_start(gPathMonitor);
}

#pragma mark - Tandem switching

// The online player takes the song over at the downloaded copy's position.
static void ytmuHandToOnline(NSString *why) {
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    id queue = gQueue;
    NSInteger index = gTandemQueueIndex;
    if (!queue || index < 0) return;
    double position = manager.currentTime;

    if (gNetworkKnown && !gNetworkUp) {
        // Still no connection: the online player can't play it anyway.
        ytmuFallbackLog(@"\u21C4 %@, but still offline; keeping the downloaded copy", why);
        if (!manager.isPlaying) [manager play];
        ytmuShowNotice(@"No connection \u00B7 playing your downloaded copy", @"wifi.slash");
        return;
    }

    ytmuFallbackLog(@"\u21C4 %@: online player takes queue %ld over at %.1fs (network %@)", why, (long)index, position, ytmuNetworkText());
    gOnlineHasMusic = YES;
    gSessionReleasing = YES;
    [manager markOnlinePlayerActive];   // pauses the downloaded copy
    gSessionReleasing = NO;

    gExpectedAttemptIndex = index;
    gUserIntentAt = CFAbsoluteTimeGetCurrent();
    gOwnNavigationUntil = gUserIntentAt + 2.0;
    @try {
        // Loads the song at that position. If it can't load, the stall
        // check puts the downloaded copy back at the same position.
        ((void (*)(id, SEL, NSUInteger, int, BOOL, double))objc_msgSend)(queue,
            @selector(playItemAtIndex:autoplaySource:isPlaybackControllerInternalTransition:atStartTime:),
            (NSUInteger)index, 0, NO, position);
    } @catch (NSException *e) {
        ytmuFallbackLog(@"  playItemAtIndex:...atStartTime: threw %@", e.reason);
    }
}

// The downloaded copy takes the song back at the online player's position.
static void ytmuHandToLocal(NSString *why) {
    NSInteger index = gTandemQueueIndex;
    if (index < 0) return;
    double position = (gLastTickQueueIndex == index) ? gLastTickMediaTime : [YTMOfflinePlayerManager sharedManager].currentTime;
    ytmuFallbackLog(@"\u21C4 %@: downloaded copy takes queue %ld over at %.1fs", why, (long)index, position);
    [[NSNotificationCenter defaultCenter] postNotificationName:YTMU_PauseOnlinePlayerNotification object:nil];
    ytmuStartSession(index, why, position);
}

// The app's own play button (mini player or full player) was tapped.
// Returns YES if it was handled here.
static BOOL ytmuNativePlayTapped(NSString *where) {
    if (gSessionActive && !gOnlineHasMusic) {
        ytmuHandToOnline([NSString stringWithFormat:@"play tapped on the %@", where]);
        return YES;
    }
    if (gSessionActive) return NO;

    // A song started from Downloads: if the app's player is on that same
    // song, it continues from the downloaded copy's position.
    YTMOfflinePlayerManager *manager = [YTMOfflinePlayerManager sharedManager];
    id queue = gQueue;
    if (!manager.isOfflinePlayerActive || manager.currentFileName.length == 0 || !queue) return NO;
    NSString *localId = [YTMDownloadMetadata videoIdForFileName:manager.currentFileName];
    NSString *onlineId = ytmuGet(queue, @"nowPlayingVideoID");
    NSInteger index = ytmuNowPlayingIndex(queue);
    if (localId.length == 0 || ![localId isEqualToString:onlineId] || index < 0) return NO;
    double position = manager.currentTime;
    if (position < 1.0) return NO;   // nothing to continue from

    ytmuFallbackLog(@"\u21C4 play tapped on the %@: app's player continues %@ (queue %ld) at %.1fs from the downloaded copy", where, localId, (long)index, position);
    [manager markOnlinePlayerActive];   // pauses the downloaded copy
    gExpectedAttemptIndex = index;
    gUserIntentAt = CFAbsoluteTimeGetCurrent();
    gOwnNavigationUntil = gUserIntentAt + 2.0;
    @try {
        ((void (*)(id, SEL, NSUInteger, int, BOOL, double))objc_msgSend)(queue,
            @selector(playItemAtIndex:autoplaySource:isPlaybackControllerInternalTransition:atStartTime:),
            (NSUInteger)index, 0, NO, position);
    } @catch (NSException *e) {
        ytmuFallbackLog(@"  playItemAtIndex:...atStartTime: threw %@", e.reason);
        return NO;
    }
    return YES;
}

BOOL YTMUOfflineFallbackIsActive(void) {
    return gSessionActive;
}

BOOL YTMUOfflineFallbackOnlineHasMusic(void) {
    return gSessionActive && gOnlineHasMusic;
}

BOOL YTMUOfflineFallbackNetworkIsUp(void) {
    return !gNetworkKnown || gNetworkUp;
}

double YTMUOfflineFallbackOnlinePosition(void) {
    return (gLastTickQueueIndex == gTandemQueueIndex) ? gLastTickMediaTime : 0;
}

// Play/pause on the downloaded-copy bar or sheet.
void YTMUOfflineFallbackDownloadedPlayPause(void) {
    if (!gSessionActive) {
        [[YTMOfflinePlayerManager sharedManager] togglePlayPause];
        return;
    }
    if (gOnlineHasMusic) {
        ytmuHandToLocal(@"play tapped on the downloaded copy");
        return;
    }
    [[YTMOfflinePlayerManager sharedManager] togglePlayPause];
}

void YTMUOfflineFallbackLogLine(NSString *line) {
    if (line.length > 0) ytmuFallbackLog(@"%@", line);
}

%hook YTMMiniPlayerView
- (void)didTapPlaybackButton {
    if (ytmuNativePlayTapped(@"mini player")) return;
    %orig;
}
%end

%hook YTMNowPlayingViewController
- (void)didTapPlayButton {
    if (ytmuNativePlayTapped(@"full player")) return;
    %orig;
}
%end

%ctor {
    %init;
    // On by default: write the setting so the switch shows it.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *prefs = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:@"YTMUltimate"] ?: @{}];
    if (!prefs[@"offlineFallback"]) {
        prefs[@"offlineFallback"] = @YES;
        [defaults setObject:prefs forKey:@"YTMUltimate"];
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        ytmuFallbackLog(@"==== app started (YouTube Music %@); Offline Fallback %@", version, ytmuFallbackEnabled() ? @"on" : @"off");
        ytmuStartNetworkMonitor();
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserverForName:YTMOfflinePlayerTrackDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) { ytmuLocalTrackChanged(); }];
        [center addObserverForName:YTMOfflinePlayerStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) { ytmuLocalStateChanged(); }];
        [center addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) {
            ytmuLocalItemEnded();
        }];
    });
}

