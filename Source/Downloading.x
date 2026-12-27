#import <Foundation/Foundation.h>
#import "Headers/Localization.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/utsname.h>
#import <malloc/malloc.h>
#import "FFMpegDownloader.h"
#import "Utils/YTMDownloadMetadata.h"
#import "Headers/YTUIResources.h"
#import "Headers/YTMActionSheetController.h"
#import "Headers/YTMActionRowView.h"
#import "Headers/YTIPlayerOverlayRenderer.h"
#import "Headers/YTIPlayerOverlayActionSupportedRenderers.h"
#import "Headers/YTMNowPlayingViewController.h"
#import "Headers/YTPlayerView.h"
#import "Headers/YTIThumbnailDetails_Thumbnail.h"
#import "Headers/YTIFormatStream.h"
#import "Headers/YTAlertView.h"
#import "Headers/ELMNodeController.h"
#import "NativePrefetch.h"
#import "DownloadBanner.h"
#import "OfflineFallback.h"

// Playlist downloads: 1 = native prefetch (play-through is only offered if native is unavailable
// or fails), 0 = play-through only.
#ifndef YTMU_NATIVE_PLAYLIST_PREFETCH
#define YTMU_NATIVE_PLAYLIST_PREFETCH 1
#endif
// How long to wait for the app's prefetch of one song.
#define YTMU_NATIVE_PREFETCH_TIMEOUT 20.0

static BOOL YTMU(NSString *key) {
    NSDictionary *YTMUltimateDict = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [YTMUltimateDict[key] boolValue];
}

@interface UIView (YTMAncestor)
- (UIViewController *)_viewControllerForAncestor;
@end

static __weak id gActivePlayerResponse = nil;
static __weak id gActivePlayerVC = nil;
// The download button handler from the last tap; its command names the playlist.
static __weak id gLastDownloadTapContext = nil;
static __weak id gLastDownloadTapELMContext = nil;
static __weak id gLastDownloadTapNode = nil;
// The now-playing screen; its Next button handler skips songs in play-through.
static __weak id gNowPlayingVC = nil;

static BOOL isValidPlaylistBrowseID(NSString *value);
static NSString *ytmuStringOrNil(id value);
static BOOL ytmuLooksLikeVideoId(NSString *value);

%hook YTMNowPlayingViewController
- (void)viewDidLoad {
    %orig;
    gNowPlayingVC = self;
}
%end

%hook YTPlayerViewController
- (void)setPlayerResponse:(id)response {
    gActivePlayerResponse = response;
    gActivePlayerVC = self;
    %orig;
}
%end

%hook YTMWatchViewController
- (void)setPlayerResponse:(id)response {
    gActivePlayerResponse = response;
    %orig;
}
- (void)setPlayerViewController:(id)playerVC {
    gActivePlayerVC = playerVC;
    %orig;
}
%end

// Calls a getter by name, but only if it really is a no-argument method that
// returns an object. Calling a method that returns a BOOL/int/struct as if it
// returned an object makes ARC retain a garbage pointer, which crashes.
static id callObjectSelector(id target, SEL sel) {
    if (!target || !sel) return nil;
    @try {
        if (![target respondsToSelector:sel]) return nil;
        NSMethodSignature *sig = [target methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != 2) return nil;
        const char *ret = sig.methodReturnType;
        if (!ret || ret[0] != '@' || ret[1] == '?') return nil;  // objects only, no blocks
        IMP imp = [target methodForSelector:sel];
        if (!imp) return nil;
        id (*func)(id, SEL) = (id (*)(id, SEL))imp;
        return func(target, sel);
    } @catch (NSException *e) {
        return nil;
    }
}

// Appends a timestamped line to Documents/YTMusicUltimate/<fileName> and to the
// system log (visible in Console.app as "[YTMU]"). Older code overwrote
// error_log.txt on every failure, so only the last error ever survived.
static void ytmuAppendLog(NSString *fileName, NSString *message) {
    if (message.length == 0) return;
    NSLog(@"[YTMU] %@", message);

    static dispatch_queue_t logQueue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        logQueue = dispatch_queue_create("ytmu.log", DISPATCH_QUEUE_SERIAL);
    });

    NSString *line = [NSString stringWithFormat:@"%@  %@\n", [NSDate date], message];
    // Written synchronously so the last line before a crash is still saved.
    dispatch_sync(logQueue, ^{
        NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
        NSURL *folderURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];
        [[NSFileManager defaultManager] createDirectoryAtURL:folderURL withIntermediateDirectories:YES attributes:nil error:nil];
        NSURL *logURL = [folderURL URLByAppendingPathComponent:fileName];

        // Keep the log from growing forever: start over past ~1 MB.
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:logURL.path error:nil];
        if ([attrs fileSize] > 1024 * 1024) {
            [[NSFileManager defaultManager] removeItemAtURL:logURL error:nil];
        }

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

#define YTMU_PLAYLIST_LOG(...) ytmuAppendLog(@"playlist_log.txt", [NSString stringWithFormat:__VA_ARGS__])

static id findPlayerResponseInObject(id obj, NSMutableSet *visited) {
    if (!obj || [visited containsObject:obj]) return nil;
    [visited addObject:obj];
    
    for (NSString *selName in @[@"playerResponse", @"activePlayerResponse", @"playerData"]) {
        SEL sel = NSSelectorFromString(selName);
        if ([obj respondsToSelector:sel]) {
            id res = callObjectSelector(obj, sel);
            if (res) return res;
        }
    }
    
    for (NSString *ivarName in @[@"_playerResponse", @"_playerData", @"_activePlayerResponse", @"_playerViewController"]) {
        if (class_getInstanceVariable([obj class], [ivarName UTF8String]) != NULL) {
            id res = [obj valueForKey:ivarName];
            if (res) {
                id found = findPlayerResponseInObject(res, visited);
                if (found) return found;
            }
        }
    }
    
    if ([obj isKindOfClass:[UIViewController class]]) {
        UIViewController *vc = (UIViewController *)obj;
        if (vc.parentViewController) {
            id found = findPlayerResponseInObject(vc.parentViewController, visited);
            if (found) return found;
        }
        if (vc.presentedViewController) {
            id found = findPlayerResponseInObject(vc.presentedViewController, visited);
            if (found) return found;
        }
        for (UIViewController *child in vc.childViewControllers) {
            id found = findPlayerResponseInObject(child, visited);
            if (found) return found;
        }
    }
    
    if ([obj isKindOfClass:[UIView class]]) {
        UIView *v = (UIView *)obj;
        if ([v respondsToSelector:@selector(_viewControllerForAncestor)]) {
            id ancestor = [v _viewControllerForAncestor];
            if (ancestor) {
                id found = findPlayerResponseInObject(ancestor, visited);
                if (found) return found;
            }
        }
        if (v.nextResponder) {
            id found = findPlayerResponseInObject(v.nextResponder, visited);
            if (found) return found;
        }
        for (UIView *sub in v.subviews) {
            id found = findPlayerResponseInObject(sub, visited);
            if (found) return found;
        }
    }
    
    return nil;
}

static YTPlayerResponse *findActivePlayerResponse(UIView *sourceView) {
    if (gActivePlayerResponse) {
        return (YTPlayerResponse *)gActivePlayerResponse;
    }
    
    NSMutableSet *visited = [NSMutableSet set];
    if (sourceView) {
        id resp = findPlayerResponseInObject(sourceView, visited);
        if (resp) return (YTPlayerResponse *)resp;
    }
    
    UIWindow *window = [UIApplication sharedApplication].keyWindow;
    if (window && window.rootViewController) {
        id resp = findPlayerResponseInObject(window.rootViewController, visited);
        if (resp) return (YTPlayerResponse *)resp;
    }
    
    return nil;
}

static NSString *getContentVideoIDFromHierarchy(UIView *sourceView) {
    if (gActivePlayerVC) {
        for (NSString *selName in @[@"contentVideoID", @"currentVideoID", @"videoId"]) {
            SEL sel = NSSelectorFromString(selName);
            id res = callObjectSelector(gActivePlayerVC, sel);
            if ([res isKindOfClass:[NSString class]] && [(NSString *)res length] > 0) {
                return (NSString *)res;
            }
        }
    }
    
    id playerResp = findActivePlayerResponse(sourceView);
    if (playerResp) {
        id playerData = [playerResp respondsToSelector:@selector(playerData)] ? callObjectSelector(playerResp, @selector(playerData)) : playerResp;
        id videoDetails = callObjectSelector(playerData, NSSelectorFromString(@"videoDetails"));
        if (videoDetails && [videoDetails respondsToSelector:NSSelectorFromString(@"videoId")]) {
            NSString *vId = callObjectSelector(videoDetails, NSSelectorFromString(@"videoId"));
            if ([vId isKindOfClass:[NSString class]] && vId.length > 0) return vId;
        }
    }
    
    return nil;
}

static CGFloat getTotalMediaTimeFromHierarchy(UIView *sourceView) {
    if (gActivePlayerVC && [gActivePlayerVC respondsToSelector:NSSelectorFromString(@"currentVideoTotalMediaTime")]) {
        SEL sel = NSSelectorFromString(@"currentVideoTotalMediaTime");
        IMP imp = [gActivePlayerVC methodForSelector:sel];
        CGFloat (*func)(id, SEL) = (CGFloat (*)(id, SEL))imp;
        return func(gActivePlayerVC, sel);
    }
    return 0;
}

static NSString *sanitizeFileNameString(NSString *input) {
    if (!input) return @"";
    NSCharacterSet *illegal = [NSCharacterSet characterSetWithCharactersInString:@"/\\:?*\"<>|"];
    NSString *clean = [[input componentsSeparatedByCharactersInSet:illegal] componentsJoinedByString:@""];
    clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return clean.length > 0 ? clean : @"Track";
}

static NSString *generateSAPISIDHASH(NSString *sapisid, NSString *origin) {
    if (!sapisid || sapisid.length == 0) return nil;
    
    NSTimeInterval timeStamp = [[NSDate date] timeIntervalSince1970];
    NSString *timestampStr = [NSString stringWithFormat:@"%lld", (long long)timeStamp];
    
    NSString *inputStr = [NSString stringWithFormat:@"%@ %@ %@", timestampStr, sapisid, origin];
    
    const char *cstr = [inputStr UTF8String];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(cstr, (CC_LONG)strlen(cstr), digest);
    
    NSMutableString *sha1Str = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [sha1Str appendFormat:@"%02x", digest[i]];
    }
    
    return [NSString stringWithFormat:@"SAPISIDHASH %@_%@", timestampStr, sha1Str];
}

@interface ELMTouchCommandPropertiesHandler : NSObject
- (void)downloadAudio:(id)sourceView;
- (void)downloadAudioInternal:(id)sourceView completion:(void (^)(void))completion;
- (void)downloadCoverImage:(id)sourceView;
- (void)downloadPlaylistTracks:(id)sourceView;
- (void)ytmuDownloadTrackList:(NSArray<NSDictionary *> *)tracks playlistName:(NSString *)playlistName hud:(MBProgressHUD *)hud partial:(BOOL)partial;
- (NSString *)getURLFromManifest:(NSURL *)manifest;
@end

static NSString *getPlaylistTitleFromHierarchy(UIView *sourceView) {
    UIViewController *topVC = [sourceView respondsToSelector:@selector(_viewControllerForAncestor)] ? [sourceView _viewControllerForAncestor] : nil;
    if (!topVC) {
        topVC = [UIApplication sharedApplication].keyWindow.rootViewController;
        while (topVC.presentedViewController) {
            topVC = topVC.presentedViewController;
        }
    }
    
    if ([topVC respondsToSelector:@selector(title)] && topVC.title.length > 0) {
        return topVC.title;
    }
    
    NSMutableArray *queue = [NSMutableArray arrayWithObject:topVC.view ?: sourceView];
    while (queue.count > 0) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *lbl = (UILabel *)v;
            if (lbl.text.length > 0 && lbl.font.pointSize >= 18) {
                return lbl.text;
            }
        }
        for (UIView *sub in v.subviews) {
            [queue addObject:sub];
        }
    }
    return @"Downloaded Playlist";
}

static void extractVideoIdAndTitleFromObject(id obj, NSString **outVideoId, NSString **outTitle) {
    if (!obj) return;
    
    NSString *vId = nil;
    NSString *tTitle = nil;
    
    if ([obj respondsToSelector:NSSelectorFromString(@"playlistItemData")]) {
        id itemData = callObjectSelector(obj, NSSelectorFromString(@"playlistItemData"));
        if (itemData && [itemData respondsToSelector:NSSelectorFromString(@"videoId")]) {
            id v = callObjectSelector(itemData, NSSelectorFromString(@"videoId"));
            if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) vId = v;
        }
    }
    
    if (!vId && [obj respondsToSelector:NSSelectorFromString(@"videoId")]) {
        id v = callObjectSelector(obj, NSSelectorFromString(@"videoId"));
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) vId = v;
    }
    
    for (NSString *epKey in @[@"watchEndpoint", @"navigationEndpoint", @"endpoint", @"command", @"serviceEndpoint", @"playNavigationEndpoint"]) {
        if (!vId && [obj respondsToSelector:NSSelectorFromString(epKey)]) {
            id ep = callObjectSelector(obj, NSSelectorFromString(epKey));
            if (ep) {
                if ([ep respondsToSelector:NSSelectorFromString(@"videoId")]) {
                    id v = callObjectSelector(ep, NSSelectorFromString(@"videoId"));
                    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) vId = v;
                }
                if (!vId && [ep respondsToSelector:NSSelectorFromString(@"watchEndpoint")]) {
                    id wep = callObjectSelector(ep, NSSelectorFromString(@"watchEndpoint"));
                    if (wep && [wep respondsToSelector:NSSelectorFromString(@"videoId")]) {
                        id v = callObjectSelector(wep, NSSelectorFromString(@"videoId"));
                        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) vId = v;
                    }
                }
            }
        }
    }
    
    if (!vId && [obj respondsToSelector:NSSelectorFromString(@"flexColumns")]) {
        id cols = callObjectSelector(obj, NSSelectorFromString(@"flexColumns"));
        if ([cols isKindOfClass:[NSArray class]]) {
            for (id col in cols) {
                extractVideoIdAndTitleFromObject(col, &vId, &tTitle);
                if (vId) break;
            }
        }
    }
    
    for (NSString *renKey in @[@"playlistPanelVideoRenderer", @"musicResponsiveListItemRenderer", @"musicTwoRowItemRenderer", @"compactVideoRenderer", @"musicResponsiveListItemFlexColumnRenderer"]) {
        if (!vId && [obj respondsToSelector:NSSelectorFromString(renKey)]) {
            id ren = callObjectSelector(obj, NSSelectorFromString(renKey));
            if (ren) {
                extractVideoIdAndTitleFromObject(ren, &vId, &tTitle);
            }
        }
    }
    
    if (vId) {
        if ([obj respondsToSelector:NSSelectorFromString(@"title")]) {
            id tObj = callObjectSelector(obj, NSSelectorFromString(@"title"));
            if ([tObj isKindOfClass:[NSString class]]) {
                tTitle = tObj;
            } else if (tObj) {
                if ([tObj respondsToSelector:NSSelectorFromString(@"runs")]) {
                    NSArray *runs = callObjectSelector(tObj, NSSelectorFromString(@"runs"));
                    if ([runs isKindOfClass:[NSArray class]] && runs.count > 0) {
                        id firstRun = runs.firstObject;
                        if ([firstRun respondsToSelector:NSSelectorFromString(@"text")]) {
                            id txt = callObjectSelector(firstRun, NSSelectorFromString(@"text"));
                            if ([txt isKindOfClass:[NSString class]]) tTitle = txt;
                        }
                    }
                } else if ([tObj respondsToSelector:NSSelectorFromString(@"simpleText")]) {
                    id txt = callObjectSelector(tObj, NSSelectorFromString(@"simpleText"));
                    if ([txt isKindOfClass:[NSString class]]) tTitle = txt;
                }
            }
        }
        
        *outVideoId = vId;
        if (tTitle && !*outTitle) *outTitle = tTitle;
    }
}

static void scanObjectForTracksDepth(id obj, NSMutableArray *tracks, NSMutableSet *visited, NSUInteger depth);

static void scanObjectForTracks(id obj, NSMutableArray *tracks, NSMutableSet *visited) {
    scanObjectForTracksDepth(obj, tracks, visited, 0);
}

static void scanObjectForTracksDepth(id obj, NSMutableArray *tracks, NSMutableSet *visited, NSUInteger depth) {
    if (!obj || depth > 40) return;
    NSValue *ptrVal = [NSValue valueWithNonretainedObject:obj];
    if ([visited containsObject:ptrVal]) return;
    [visited addObject:ptrVal];
    
    if (visited.count > 3000) return;
    
    if (gActivePlayerVC && (obj == gActivePlayerVC || ([obj isKindOfClass:[UIView class]] && [(UIView *)obj isDescendantOfView:((UIViewController *)gActivePlayerVC).view]))) {
        return;
    }
    
    NSString *clsName = NSStringFromClass([obj class]);
    if ([clsName containsString:@"Carousel"] || [clsName containsString:@"Recom"] || [clsName containsString:@"WatchNext"] || [clsName containsString:@"WatchPanel"]) return;
    
    if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) {
            scanObjectForTracksDepth(item, tracks, visited, depth + 1);
        }
        return;
    }
    
    if ([obj isKindOfClass:[NSDictionary class]]) {
        for (id val in [(NSDictionary *)obj allValues]) {
            scanObjectForTracksDepth(val, tracks, visited, depth + 1);
        }
        return;
    }
    
    NSString *vId = nil;
    NSString *tTitle = nil;
    extractVideoIdAndTitleFromObject(obj, &vId, &tTitle);
    if (vId && vId.length > 0) {
        BOOL exists = NO;
        for (NSDictionary *d in tracks) {
            if ([d[@"videoId"] isEqualToString:vId]) {
                exists = YES;
                break;
            }
        }
        if (!exists) {
            [tracks addObject:@{
                @"videoId": vId,
                @"title": tTitle ?: @"Track"
            }];
        }
        return;
    }
    
    if ([obj isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)obj;
        id ds = cv.dataSource;
        if (ds && ds != cv) scanObjectForTracksDepth(ds, tracks, visited, depth + 1);
    } else if ([obj isKindOfClass:[UITableView class]]) {
        UITableView *tv = (UITableView *)obj;
        id ds = tv.dataSource;
        if (ds && ds != tv) scanObjectForTracksDepth(ds, tracks, visited, depth + 1);
    }
    
    NSArray *selNames = @[
        @"contents", @"items", @"sections", @"renderers", @"model", @"entry",
        @"renderer", @"playlistPanel", @"watchNextResponse", @"sectionListRenderer",
        @"playlistPanelRenderer", @"singleColumnWatchNextResults", @"results",
        @"playlist", @"playlistVideoListRenderer", @"playlistPanelVideoRenderer",
        @"musicResponsiveListItemRenderer", @"content", @"response", @"browseResponse",
        @"singleColumnBrowseResultsRenderer", @"tabs", @"tabRenderer", @"playlistItemData",
        @"navigationEndpoint", @"watchEndpoint", @"menu", @"menuRenderer", @"flexColumns",
        @"musicResponsiveListItemFlexColumnRenderer", @"text", @"runs", @"overlay",
        @"musicItemThumbnailOverlayRenderer", @"playNavigationEndpoint", @"compactVideoRenderer"
    ];
    for (NSString *selName in selNames) {
        SEL sel = NSSelectorFromString(selName);
        if ([obj respondsToSelector:sel]) {
            id child = callObjectSelector(obj, sel);
            if (child) scanObjectForTracksDepth(child, tracks, visited, depth + 1);
        }
    }
    
    if ([obj isKindOfClass:[UIView class]]) {
        UIView *v = (UIView *)obj;
        if (class_getInstanceVariable([v class], "_controller") != NULL) {
            id controller = [v valueForKey:@"_controller"];
            if (controller) scanObjectForTracksDepth(controller, tracks, visited, depth + 1);
        }
        for (UIView *sub in v.subviews) {
            scanObjectForTracksDepth(sub, tracks, visited, depth + 1);
        }
    } else if ([obj isKindOfClass:[UIViewController class]]) {
        UIViewController *vc = (UIViewController *)obj;
        if (gActivePlayerVC && vc == gActivePlayerVC) return;
        
        if (vc.view) scanObjectForTracksDepth(vc.view, tracks, visited, depth + 1);
        for (UIViewController *child in vc.childViewControllers) {
            if (gActivePlayerVC && child == gActivePlayerVC) continue;
            scanObjectForTracksDepth(child, tracks, visited, depth + 1);
        }
        if (vc.presentedViewController) scanObjectForTracksDepth(vc.presentedViewController, tracks, visited, depth + 1);
    }
}

// The old check uppercased the string and accepted anything starting with
// PL/VL/OL/RD/UU, so ordinary strings such as "player", "playlist_header" or
// "uuid-..." were treated as playlist IDs. This only accepts real formats:
//   PL…, OLAK5uy_… (album), RD… (mix), UU… (uploads), LM (Liked Music),
//   each optionally prefixed with VL, plus album browse IDs (MPREb_…).
static BOOL isValidPlaylistBrowseID(NSString *value) {
    if (![value isKindOfClass:[NSString class]] || value.length < 2 || value.length > 128) return NO;

    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:
            @"^(?:VL)?(?:PL[A-Za-z0-9_-]{10,}|OLAK5uy_[A-Za-z0-9_-]{10,}|RD[A-Za-z0-9_-]{10,}|UU[A-Za-z0-9_-]{10,}|LM)$|^MPREb_[A-Za-z0-9_-]{6,}$"
                                                          options:0
                                                            error:nil];
    });
    return [regex numberOfMatchesInString:value options:0 range:NSMakeRange(0, value.length)] > 0;
}

// Turns a playlist ID into what the browse endpoint expects.
// Returns nil for mixes (RD…), which only work through the "next" endpoint.
static NSString *browseIdForPlaylistId(NSString *playlistId) {
    if ([playlistId hasPrefix:@"MPREb_"] || [playlistId hasPrefix:@"VL"]) {
        return [playlistId hasPrefix:@"VLRD"] ? nil : playlistId;
    }
    if ([playlistId hasPrefix:@"RD"]) return nil;
    return [@"VL" stringByAppendingString:playlistId];
}

// ---------------------------------------------------------------------------
// Reading the app's own objects safely.
//
// The newer, Elements-based pages (Liked Music, mixes, most playlists) keep
// their data in protobuf messages behind plain instance variables rather
// than getters. These helpers follow only ivars the runtime marks as strong
// or weak, and check that each strong pointer is a live heap block before
// touching it. (The old ivar walker also followed "assign" ivars, which can
// point at freed memory; that's what crashed on big pages.) Protobuf messages
// are then serialized and searched for IDs.
// ---------------------------------------------------------------------------

static BOOL ytmuLayoutCoversOffset(const uint8_t *layout, ptrdiff_t localOffset) {
    if (!layout || localOffset < 0 || localOffset % (ptrdiff_t)sizeof(void *) != 0) return NO;
    ptrdiff_t index = 0, target = localOffset / (ptrdiff_t)sizeof(void *);
    uint8_t byte;
    while ((byte = *layout++)) {
        index += (byte >> 4);
        if (index > target) return NO;
        index += (byte & 0x0F);
        if (index > target) return YES;
    }
    return NO;
}

static BOOL ytmuIsSystemClassName(const char *name) {
    static const char *prefixes[] = {"UI", "_UI", "NS", "_NS", "__NS", "CA", "OS_", "CF", "__CF", "Swift.", "_Swift", NULL};
    for (int i = 0; prefixes[i]; i++) {
        if (strncmp(name, prefixes[i], strlen(prefixes[i])) == 0) return YES;
    }
    return NO;
}

// Pointers back up the tree lead into other rows or the whole page.
static BOOL ytmuIvarPointsUpward(const char *name) {
    static const char *words[] = {"super", "parent", "delegate", "datasource", "owner", "window", "presenting", "navigation", "collection", "table", "responder", "owning", "context", "root", "host", "page", "scroll", NULL};
    for (int i = 0; words[i]; i++) {
        if (strcasestr(name, words[i])) return YES;
    }
    return NO;
}

static void ytmuForEachSafeObjectIvar(id obj, void (^block)(id value)) {
    if (!obj) return;
    for (Class cls = object_getClass(obj); cls && !ytmuIsSystemClassName(class_getName(cls)); cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        if (!ivars) continue;

        const uint8_t *strongLayout = class_getIvarLayout(cls);
        const uint8_t *weakLayout = class_getWeakIvarLayout(cls);
        Class superclass = class_getSuperclass(cls);
        size_t instanceStart = superclass ? class_getInstanceSize(superclass) : 0;
        instanceStart = (instanceStart + sizeof(void *) - 1) & ~(sizeof(void *) - 1);

        for (unsigned int i = 0; i < count; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@' || type[1] == '?') continue;
            const char *name = ivar_getName(ivars[i]);
            if (name && ytmuIvarPointsUpward(name)) continue;

            ptrdiff_t offset = ivar_getOffset(ivars[i]);
            ptrdiff_t localOffset = offset - (ptrdiff_t)instanceStart;
            BOOL isWeak = ytmuLayoutCoversOffset(weakLayout, localOffset);
            BOOL isStrong = !isWeak && ytmuLayoutCoversOffset(strongLayout, localOffset);
            if (!isWeak && !isStrong) continue;

            if (isStrong) {
                void *raw = *(void **)((char *)(__bridge void *)obj + offset);
                if (!raw) continue;
                BOOL tagged = ((uintptr_t)raw & (1ULL << 63)) != 0;
                if (!tagged && malloc_size(raw) == 0) continue;   // not a live heap object
            }

            id value = object_getIvar(obj, ivars[i]);   // loads weak ivars safely
            if (value) block(value);
        }
        free(ivars);
    }
}

// Breadth-first walk from root through safe ivars, collections and subviews.
// visit() returns NO to stop at an object. With boundaryView set, views
// outside it are skipped, so a walk from one cell stays in that cell.
static void ytmuWalkObjectGraph(id root, UIView *boundaryView, NSUInteger maxDepth, NSUInteger maxObjects, BOOL (^visit)(id obj)) {
    if (!root) return;
    NSMutableSet<NSValue *> *seen = [NSMutableSet set];
    NSMutableArray *level = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;

    for (NSUInteger depth = 0; depth <= maxDepth && level.count > 0; depth++) {
        NSMutableArray *next = [NSMutableArray array];
        for (id obj in level) {
            NSValue *key = [NSValue valueWithNonretainedObject:obj];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            if (++visited > maxObjects) return;

            if ([obj isKindOfClass:[UIViewController class]] || [obj isKindOfClass:[UIWindow class]]) continue;
            if (boundaryView && [obj isKindOfClass:[UIView class]] && obj != boundaryView && ![(UIView *)obj isDescendantOfView:boundaryView]) continue;
            if (gActivePlayerVC && [obj isKindOfClass:[UIView class]] && [(UIView *)obj isDescendantOfView:((UIViewController *)gActivePlayerVC).view]) continue;

            BOOL descend = NO;
            @try { descend = visit(obj); } @catch (NSException *e) { descend = NO; }
            if (!descend || depth == maxDepth) continue;

            @try {
                if ([obj isKindOfClass:[NSArray class]] || [obj isKindOfClass:[NSSet class]] || [obj isKindOfClass:[NSOrderedSet class]]) {
                    NSUInteger n = 0;
                    for (id item in obj) { if (++n > 200) break; [next addObject:item]; }
                } else if ([obj isKindOfClass:[NSDictionary class]]) {
                    NSUInteger n = 0;
                    for (id item in [(NSDictionary *)obj allValues]) { if (++n > 200) break; [next addObject:item]; }
                } else {
                    if ([obj isKindOfClass:[UIView class]]) [next addObjectsFromArray:[(UIView *)obj subviews]];
                    ytmuForEachSafeObjectIvar(obj, ^(id value) { [next addObject:value]; });
                }
            } @catch (NSException *e) {}
        }
        level = next;
    }
}

static BOOL ytmuIsIdChar(uint8_t c) {
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
}

// Finds length-prefixed ID-like strings ([A-Za-z0-9_-]) in serialized
// protobuf bytes. tag is the byte before the length (0x0A = field 1).
static void ytmuScanProtoIdStrings(NSData *data, NSUInteger minLength, NSUInteger maxLength, void (^found)(NSString *value, uint8_t tag)) {
    if (![data isKindOfClass:[NSData class]]) return;
    const uint8_t *bytes = data.bytes;
    NSUInteger n = data.length;
    if (n < minLength + 2 || n > 4 * 1024 * 1024) return;

    for (NSUInteger i = 1; i + 1 < n; i++) {
        NSUInteger length = bytes[i];
        if (length < minLength || length > maxLength || i + 1 + length > n) continue;
        NSUInteger j = 0;
        while (j < length && ytmuIsIdChar(bytes[i + 1 + j])) j++;
        if (j != length) continue;
        NSString *value = [[NSString alloc] initWithBytes:bytes + i + 1 length:length encoding:NSASCIIStringEncoding];
        if (value) found(value, bytes[i - 1]);
    }
}

static NSData *ytmuSerializedMessage(id obj) {
    static Class messageClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ messageClass = NSClassFromString(@"GPBMessage"); });
    if (!messageClass || ![obj isKindOfClass:messageClass]) return nil;
    NSData *data = callObjectSelector(obj, @selector(data));
    return [data isKindOfClass:[NSData class]] ? data : nil;
}

static BOOL ytmuIsMixPlaylistId(NSString *value) {
    return [value hasPrefix:@"RD"] || [value hasPrefix:@"VLRD"];
}

static NSString *ytmuPlaylistIdFromModelText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return nil;
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:
            @"(?:^|[^A-Za-z0-9_-])((?:VL)?(?:PL[A-Za-z0-9_-]{10,}|OLAK5uy_[A-Za-z0-9_-]{10,}|RD[A-Za-z0-9_-]{10,}|UU[A-Za-z0-9_-]{10,}|LM)|MPREb_[A-Za-z0-9_-]{6,})(?:$|[^A-Za-z0-9_-])"
                                                          options:0 error:nil];
    });
    NSArray<NSTextCheckingResult *> *matches = [regex matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    NSString *mix = nil;
    for (NSTextCheckingResult *match in matches) {
        if (match.numberOfRanges < 2) continue;
        NSString *candidate = [text substringWithRange:[match rangeAtIndex:1]];
        if (!isValidPlaylistBrowseID(candidate)) continue;
        if (ytmuIsMixPlaylistId(candidate)) { if (!mix) mix = candidate; }
        else return candidate;
    }
    return mix;
}

// elementData is the serialized payload of a concrete ELM renderer. Decode
// it with the app's generated protobuf classes so playlistId is read from the
// correct field instead of guessed from any ID-like string in the tap graph.
static id ytmuParseGPBDataAsClass(NSData *data, NSString *className) {
    if (![data isKindOfClass:[NSData class]] || data.length == 0) return nil;
    Class messageClass = NSClassFromString(className);
    SEL selector = NSSelectorFromString(@"parseFromData:error:");
    if (!messageClass || ![messageClass respondsToSelector:selector]) return nil;
    NSMethodSignature *signature = [messageClass methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 4) return nil;
    IMP imp = [messageClass methodForSelector:selector];
    if (!imp) return nil;
    NSError *error = nil;
    id (*parse)(id, SEL, NSData *, NSError **) = (id (*)(id, SEL, NSData *, NSError **))imp;
    @try { return parse(messageClass, selector, data, &error); }
    @catch (NSException *exception) { return nil; }
}

static NSString *ytmuPlaylistIdFromElementData(NSData *data) {
    static NSArray<NSString *> *rendererClasses;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rendererClasses = @[
            @"YTIPlaylistHeaderRenderer",
            @"YTIPlaylistVideoListRenderer",
            @"YTIPlaylistPanelRenderer"
        ];
    });
    NSString *mix = nil;
    for (NSString *className in rendererClasses) {
        id renderer = ytmuParseGPBDataAsClass(data, className);
        NSString *candidate = ytmuStringOrNil(callObjectSelector(renderer, NSSelectorFromString(@"playlistId")));
        if (!isValidPlaylistBrowseID(candidate)) continue;
        YTMU_PLAYLIST_LOG(@"ELM elementData decoded as %@; playlistId=%@", className, candidate);
        if (ytmuIsMixPlaylistId(candidate)) { if (!mix) mix = candidate; }
        else return candidate;
    }
    return mix;
}

static NSString *ytmuPlaylistIdFromRendererObject(id object, NSUInteger depth) {
    if (!object || depth > 7) return nil;
    NSString *mix = nil;
    for (NSString *selectorName in @[@"playlistId", @"browseId"]) {
        NSString *candidate = ytmuStringOrNil(callObjectSelector(object, NSSelectorFromString(selectorName)));
        if (!isValidPlaylistBrowseID(candidate)) continue;
        if (ytmuIsMixPlaylistId(candidate)) { if (!mix) mix = candidate; }
        else return candidate;
    }

    NSData *elementData = callObjectSelector(object, NSSelectorFromString(@"elementData"));
    if ([elementData isKindOfClass:[NSData class]]) {
        NSString *candidate = ytmuPlaylistIdFromElementData(elementData);
        if (candidate) {
            if (ytmuIsMixPlaylistId(candidate)) mix = mix ?: candidate;
            else return candidate;
        }
    }

    NSData *serialized = ytmuSerializedMessage(object);
    if (serialized) {
        __block NSString *serializedPlaylist = nil, *serializedMix = nil;
        ytmuScanProtoIdStrings(serialized, 12, 127, ^(NSString *value, uint8_t tag) {
            if (!isValidPlaylistBrowseID(value)) return;
            if (ytmuIsMixPlaylistId(value)) { if (!serializedMix) serializedMix = value; }
            else if (!serializedPlaylist) serializedPlaylist = value;
        });
        if (serializedPlaylist) return serializedPlaylist;
        mix = mix ?: serializedMix;
    }

    NSString *modelText = callObjectSelector(object, NSSelectorFromString(@"protoText"));
    NSString *fromText = ytmuPlaylistIdFromModelText(modelText);
    if (fromText) {
        if (ytmuIsMixPlaylistId(fromText)) mix = mix ?: fromText;
        else return fromText;
    }

    for (NSString *selectorName in @[
        @"playlistHeaderRenderer", @"playlistVideoListRenderer", @"playlistPanelRenderer",
        @"renderer", @"elementRenderer", @"elementEntry", @"element"
    ]) {
        id child = callObjectSelector(object, NSSelectorFromString(selectorName));
        if (!child || child == object) continue;
        NSString *candidate = ytmuPlaylistIdFromRendererObject(child, depth + 1);
        if (!candidate) continue;
        if (ytmuIsMixPlaylistId(candidate)) mix = mix ?: candidate;
        else return candidate;
    }
    return mix;
}

// Real video IDs are 11 random base64url characters, so they mix cases.
static BOOL ytmuLooksLikeVideoId(NSString *s) {
    if (s.length != 11) return NO;
    BOOL lower = NO, upperOrDigit = NO;
    for (NSUInteger i = 0; i < 11; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= 'a' && c <= 'z') lower = YES;
        else if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) upperOrDigit = YES;
    }
    return lower && upperOrDigit;
}

// The track a list row belongs to: the video ID that appears most often in
// the row's data (its play command, menu items, like button all name it).
static NSString *ytmuVideoIdFromCellData(UIView *cell, NSUInteger *outMessages, NSUInteger *outModelTexts, NSMutableOrderedSet<NSString *> *messageClasses) {
    NSCountedSet<NSString *> *votes = [NSCountedSet set];
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    __block NSUInteger messages = 0;
    __block NSUInteger modelTexts = 0;

    void (^scanText)(NSString *) = ^(NSString *text) {
        if (![text isKindOfClass:[NSString class]] || text.length == 0) return;
        static NSRegularExpression *videoIDRegex;
        static dispatch_once_t regexToken;
        dispatch_once(&regexToken, ^{
            videoIDRegex = [NSRegularExpression regularExpressionWithPattern:
                @"(?:video[_ ]?id|videoId)\\s*[:=]\\s*\\\"([A-Za-z0-9_-]{11})\\\""
                options:NSRegularExpressionCaseInsensitive error:nil];
        });
        for (NSTextCheckingResult *match in [videoIDRegex matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
            if (match.numberOfRanges < 2) continue;
            NSString *value = [text substringWithRange:[match rangeAtIndex:1]];
            if (!ytmuLooksLikeVideoId(value)) continue;
            if ([votes countForObject:value] == 0) [order addObject:value];
            [votes addObject:value];
        }
    };

    void (^scan)(NSData *) = ^(NSData *data) {
        ytmuScanProtoIdStrings(data, 11, 11, ^(NSString *value, uint8_t tag) {
            if (tag != 0x0A || !ytmuLooksLikeVideoId(value)) return;
            if ([votes countForObject:value] == 0) [order addObject:value];
            [votes addObject:value];
        });
    };

    ytmuWalkObjectGraph(cell, cell, 8, 700, ^BOOL(id obj) {
        NSData *serialized = ytmuSerializedMessage(obj);
        if (serialized) {
            messages++;
            if (messageClasses.count < 12) [messageClasses addObject:NSStringFromClass([obj class])];
            scan(serialized);
            NSData *elementData = callObjectSelector(obj, NSSelectorFromString(@"elementData"));
            if ([elementData isKindOfClass:[NSData class]]) scan(elementData);
            NSString *protoText = callObjectSelector(obj, NSSelectorFromString(@"protoText"));
            if (protoText.length > 0) { modelTexts++; scanText(protoText); }
            return NO;
        }
        if ([obj isKindOfClass:[NSData class]]) { scan(obj); return NO; }
        NSString *protoText = callObjectSelector(obj, NSSelectorFromString(@"protoText"));
        if (protoText.length > 0) {
            modelTexts++;
            if (messageClasses.count < 12) [messageClasses addObject:NSStringFromClass([obj class])];
            scanText(protoText);
        }
        if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]] || [obj isKindOfClass:[UIImage class]]) return NO;
        return YES;
    });

    if (outMessages) *outMessages = messages;
    if (outModelTexts) *outModelTexts = modelTexts;
    NSString *best = nil;
    NSUInteger bestCount = 0;
    for (NSString *candidate in order) {
        NSUInteger count = [votes countForObject:candidate];
        if (count > bestCount) { best = candidate; bestCount = count; }
    }
    return best;
}

// Playlist ID from the tapped download button's own command.
static NSString *ytmuPlaylistIdFromTapContext(id context) {
    if (!context) return nil;
    __block NSString *playlist = nil, *mix = nil;

    void (^consider)(NSString *) = ^(NSString *value) {
        if ([value isEqualToString:@"LM"] || !isValidPlaylistBrowseID(value)) return;
        BOOL isMix = [value hasPrefix:@"RD"] || [value hasPrefix:@"VLRD"];
        if (isMix) { if (!mix) mix = value; }
        else if (!playlist) playlist = value;
    };

    ytmuWalkObjectGraph(context, nil, 5, 500, ^BOOL(id obj) {
        if (playlist) return NO;
        NSData *serialized = ytmuSerializedMessage(obj);
        if (serialized) {
            ytmuScanProtoIdStrings(serialized, 12, 127, ^(NSString *value, uint8_t tag) { consider(value); });
            return NO;
        }
        if ([obj isKindOfClass:[NSData class]]) {
            ytmuScanProtoIdStrings(obj, 12, 127, ^(NSString *value, uint8_t tag) { consider(value); });
            return NO;
        }
        if ([obj isKindOfClass:[NSString class]]) { consider(obj); return NO; }
        if ([obj isKindOfClass:[NSNumber class]] || [obj isKindOfClass:[UIImage class]]) return NO;
        return YES;
    });

    return playlist ?: mix;
}

static void ytmuLogTapContextDiagnostics(id context) {
    if (!context) { YTMU_PLAYLIST_LOG(@"Diag: no tap context"); return; }
    __block NSUInteger messages = 0;
    NSMutableOrderedSet<NSString *> *classes = [NSMutableOrderedSet orderedSet];
    ytmuWalkObjectGraph(context, nil, 5, 500, ^BOOL(id obj) {
        if (classes.count < 30) [classes addObject:NSStringFromClass([obj class])];
        if (ytmuSerializedMessage(obj)) { messages++; return NO; }
        if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]]) return NO;
        return YES;
    });
    YTMU_PLAYLIST_LOG(@"Diag: tap context %@ reaches %lu protobufs; classes: %@", NSStringFromClass([context class]), (unsigned long)messages, [classes.array componentsJoinedByString:@", "]);
}

static NSString *extractPlaylistIdFromObject(id obj, NSMutableSet *visited, NSUInteger depth) {
    if (!obj || depth > 10) return nil;

    if ([obj isKindOfClass:[NSString class]]) {
        return isValidPlaylistBrowseID(obj) ? obj : nil;
    }

    NSValue *ptrVal = [NSValue valueWithNonretainedObject:obj];
    if ([visited containsObject:ptrVal]) return nil;
    [visited addObject:ptrVal];
    if (visited.count > 4000) return nil;

    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        NSString *mix = nil;

        for (NSString *key in @[@"playlistId", @"browseId"]) {
            id value = dict[key];
            if ([value isKindOfClass:[NSString class]] && isValidPlaylistBrowseID(value)) {
                if (ytmuIsMixPlaylistId(value)) mix = mix ?: value;
                else return value;
            }
        }

        for (NSString *key in @[@"browseEndpoint", @"navigationEndpoint", @"endpoint", @"command", @"serviceEndpoint", @"watchEndpoint"]) {
            NSString *found = extractPlaylistIdFromObject(dict[key], visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) mix = mix ?: found;
        }

        for (id value in dict.allValues) {
            NSString *found = extractPlaylistIdFromObject(value, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) mix = mix ?: found;
        }
        return mix;
    }

    if ([obj isKindOfClass:[NSArray class]]) {
        NSString *mix = nil;
        for (id item in (NSArray *)obj) {
            NSString *found = extractPlaylistIdFromObject(item, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) mix = mix ?: found;
        }
        return mix;
    }

    __block NSString *deferredMix = nil;
    NSString *rendererID = ytmuPlaylistIdFromRendererObject(obj, 0);
    if (rendererID && !ytmuIsMixPlaylistId(rendererID)) return rendererID;
    if (rendererID) deferredMix = rendererID;

    // (The ivar-walking fallback that used to be here read raw instance
    // variables, including "assign" pointers to freed objects, and crashed
    // on big pages such as Liked Music. Only safe getters are used now.)

    for (NSString *selName in @[
        @"playlistId", @"browseId", @"browseEndpoint", @"navigationEndpoint",
        @"endpoint", @"command", @"serviceEndpoint", @"watchEndpoint",
        @"node", @"controller", @"element", @"elementEntry", @"elementRenderer",
        @"owningComponent", @"materializedInstance", @"data", @"model", @"content",
        @"renderer", @"playlist", @"response", @"browseResponse", @"sectionListRenderer",
        @"tabs", @"tabRenderer"
    ]) {
        SEL sel = NSSelectorFromString(selName);
        if (![obj respondsToSelector:sel]) continue;
        id child = callObjectSelector(obj, sel);
        NSString *found = extractPlaylistIdFromObject(child, visited, depth + 1);
        if (found && !ytmuIsMixPlaylistId(found)) return found;
        if (found) deferredMix = deferredMix ?: found;
    }

    if ([obj isKindOfClass:[UIViewController class]]) {
        UIViewController *vc = (UIViewController *)obj;
        if (gActivePlayerVC && vc == gActivePlayerVC) return nil;

        NSString *found = extractPlaylistIdFromObject(vc.view, visited, depth + 1);
        if (found && !ytmuIsMixPlaylistId(found)) return found;
        if (found) deferredMix = deferredMix ?: found;

        for (UIViewController *child in vc.childViewControllers) {
            if (gActivePlayerVC && child == gActivePlayerVC) continue;
            found = extractPlaylistIdFromObject(child, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) deferredMix = deferredMix ?: found;
        }

        if (vc.presentedViewController) {
            found = extractPlaylistIdFromObject(vc.presentedViewController, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) deferredMix = deferredMix ?: found;
        }

        if (vc.parentViewController) {
            found = extractPlaylistIdFromObject(vc.parentViewController, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) deferredMix = deferredMix ?: found;
        }
    } else if ([obj isKindOfClass:[UIView class]]) {
        UIView *view = (UIView *)obj;

        if (class_getInstanceVariable([view class], "_controller") != NULL) {
            id controller = [view valueForKey:@"_controller"];
            NSString *found = extractPlaylistIdFromObject(controller, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) deferredMix = deferredMix ?: found;
        }

        if ([view respondsToSelector:@selector(_viewControllerForAncestor)]) {
            UIViewController *ancestorVC = [view _viewControllerForAncestor];
            NSString *found = extractPlaylistIdFromObject(ancestorVC, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) deferredMix = deferredMix ?: found;
        }

        if (view.superview) {
            NSString *found = extractPlaylistIdFromObject(view.superview, visited, depth + 1);
            if (found && !ytmuIsMixPlaylistId(found)) return found;
            if (found) deferredMix = deferredMix ?: found;
        }
    }

    return deferredMix;
}

static NSString *findContinuationToken(id obj, NSMutableSet *visited, NSUInteger depth) {
    if (!obj || depth > 16) return nil;

    NSValue *ptrVal = [NSValue valueWithNonretainedObject:obj];
    if ([visited containsObject:ptrVal]) return nil;
    [visited addObject:ptrVal];
    if (visited.count > 5000) return nil;

    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;

        NSDictionary *continuationCommand = dict[@"continuationCommand"];
        if ([continuationCommand isKindOfClass:[NSDictionary class]]) {
            NSString *token = continuationCommand[@"token"];
            if ([token isKindOfClass:[NSString class]] && token.length > 0) return token;
        }

        id continuationEndpoint = dict[@"continuationEndpoint"];
        if (continuationEndpoint) {
            NSString *token = findContinuationToken(continuationEndpoint, visited, depth + 1);
            if (token) return token;
        }

        NSDictionary *nextContinuationData = dict[@"nextContinuationData"];
        if ([nextContinuationData isKindOfClass:[NSDictionary class]]) {
            NSString *token = nextContinuationData[@"continuation"];
            if ([token isKindOfClass:[NSString class]] && token.length > 0) return token;
        }

        for (id value in dict.allValues) {
            NSString *token = findContinuationToken(value, visited, depth + 1);
            if (token) return token;
        }
    } else if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) {
            NSString *token = findContinuationToken(item, visited, depth + 1);
            if (token) return token;
        }
    }

    return nil;
}

static BOOL isLikedMusicPlaylistId(NSString *playlistId) {
    return [playlistId isEqualToString:@"LM"] || [playlistId isEqualToString:@"VLLM"];
}

static NSString *extractPlaylistIdFromPoomSmartObject(id obj) {
    if (!obj) return nil;

    NSString *className = NSStringFromClass([obj class]);
    BOOL isSectionController =
        [className containsString:@"YTPlaylistVideoListSectionController"] ||
        [className containsString:@"YTPlaylistPanelSectionController"];
    BOOL isPlaylistRenderer =
        [className containsString:@"YTIPlaylistVideoListRenderer"] ||
        [className containsString:@"YTIPlaylistPanelRenderer"];

    id renderer = nil;
    if (isSectionController) {
        renderer = callObjectSelector(obj, NSSelectorFromString(@"renderer"));
    } else if (isPlaylistRenderer) {
        renderer = obj;
    } else {
        return nil;
    }

    if (!renderer) return nil;

    id value = callObjectSelector(renderer, NSSelectorFromString(@"playlistId"));
    if ([value isKindOfClass:[NSString class]] && isValidPlaylistBrowseID(value)) {
        YTMU_PLAYLIST_LOG([NSString stringWithFormat:
            @"PoomSmart playlist context: %@ -> %@", className, value]);
        return value;
    }

    return nil;
}


static NSString *extractPlaylistIdFromTextDescription(NSString *description) {
    if (![description isKindOfClass:[NSString class]] || description.length == 0) return nil;

    NSArray<NSString *> *markers = @[@"&list=", @"?list=", @"/playlist?list="];
    for (NSString *marker in markers) {
        NSRange markerRange = [description rangeOfString:marker options:NSCaseInsensitiveSearch];
        if (markerRange.location == NSNotFound) continue;

        NSUInteger start = NSMaxRange(markerRange);
        NSUInteger end = start;
        NSCharacterSet *terminators = [NSCharacterSet characterSetWithCharactersInString:@"\\\"'& <>),]\n\r"];
        while (end < description.length && ![terminators characterIsMember:[description characterAtIndex:end]]) {
            end++;
        }
        if (end <= start) continue;

        NSString *candidate = [description substringWithRange:NSMakeRange(start, end - start)];
        if ([candidate hasSuffix:@"Z"] && candidate.length > 2) {
            candidate = [candidate substringToIndex:candidate.length - 1];
        }
        if (isValidPlaylistBrowseID(candidate)) return candidate;
    }
    return nil;
}

// Follow the same ELM context path used by PoomSmart: handler._context ->
// parentResponder -> elementEntry / playlist cell controller -> section renderer.
static NSString *ytmuPlaylistIdFromElementEntry(id entry) {
    if (!entry) return nil;
    __block NSString *playlist = nil, *mix = nil;
    void (^consider)(NSString *) = ^(NSString *value) {
        if (!isValidPlaylistBrowseID(value)) return;
        BOOL isMix = ytmuIsMixPlaylistId(value);
        if (isMix) { if (!mix) mix = value; }
        else if (!playlist) playlist = value;
    };

    NSString *directValue = ytmuStringOrNil(callObjectSelector(entry, NSSelectorFromString(@"playlistId")));
    consider(directValue);
    directValue = ytmuStringOrNil(callObjectSelector(entry, NSSelectorFromString(@"browseId")));
    consider(directValue);

    NSData *elementData = callObjectSelector(entry, NSSelectorFromString(@"elementData"));
    if ([elementData isKindOfClass:[NSData class]]) consider(ytmuPlaylistIdFromElementData(elementData));
    else if ([elementData isKindOfClass:[NSString class]]) {
        consider(ytmuPlaylistIdFromModelText(elementData));
        consider(elementData);
    }

    NSData *serialized = ytmuSerializedMessage(entry);
    if (serialized) ytmuScanProtoIdStrings(serialized, 12, 127, ^(NSString *value, uint8_t tag) { consider(value); });
    consider(ytmuPlaylistIdFromModelText(callObjectSelector(entry, NSSelectorFromString(@"protoText"))));
    consider(ytmuPlaylistIdFromRendererObject(entry, 0));
    NSString *fromObjects = extractPlaylistIdFromObject(entry, [NSMutableSet set], 0);
    consider(fromObjects);
    if (playlist) return playlist;
    if (fromObjects && !ytmuIsMixPlaylistId(fromObjects)) return fromObjects;
    if (mix) YTMU_PLAYLIST_LOG(@"ELM elementEntry only exposed a mix ID; deferring it until page models are checked");
    return nil;
}

static NSString *extractPlaylistIdFromELMContext(id context) {
    if (!context) return nil;

    NSString *deferredMix = nil;
    NSMutableSet *visited = [NSMutableSet set];
    id current = callObjectSelector(context, NSSelectorFromString(@"parentResponder"));

    for (NSUInteger depth = 0; current && depth < 10; depth++) {
        NSValue *pointer = [NSValue valueWithNonretainedObject:current];
        if ([visited containsObject:pointer]) break;
        [visited addObject:pointer];

        NSString *className = NSStringFromClass([current class]);
        BOOL isPlaylistCell =
            [className containsString:@"YTPlaylistVideoCellController"] ||
            [className containsString:@"YTPlaylistPanelProminentThumbnailVideoCellController"];

        if (isPlaylistCell) {
            id sectionController = callObjectSelector(current, NSSelectorFromString(@"parentResponder"));
            id renderer = callObjectSelector(sectionController, NSSelectorFromString(@"renderer"));
            id playlistValue = callObjectSelector(renderer, NSSelectorFromString(@"playlistId"));
            if ([playlistValue isKindOfClass:[NSString class]] && isValidPlaylistBrowseID(playlistValue)) {
                if (ytmuIsMixPlaylistId(playlistValue)) deferredMix = deferredMix ?: playlistValue;
                else {
                    YTMU_PLAYLIST_LOG([NSString stringWithFormat:@"ELM playlist cell path: %@ -> %@", className, playlistValue]);
                    return playlistValue;
                }
            }
        }

        id entry = callObjectSelector(current, NSSelectorFromString(@"elementEntry"));
        if (entry) {
            NSString *fromDescription = extractPlaylistIdFromTextDescription([entry description]);
            if (fromDescription) {
                if (ytmuIsMixPlaylistId(fromDescription)) deferredMix = deferredMix ?: fromDescription;
                else {
                    YTMU_PLAYLIST_LOG([NSString stringWithFormat:@"ELM elementEntry description resolved playlist: %@", fromDescription]);
                    return fromDescription;
                }
            }

            NSString *fromEntry = ytmuPlaylistIdFromElementEntry(entry);
            if (fromEntry) {
                YTMU_PLAYLIST_LOG(@"Playlist ID from ELM elementEntry: %@ (%@)", fromEntry, NSStringFromClass([entry class]));
                return fromEntry;
            }
        }

        NSString *fromCurrent = extractPlaylistIdFromPoomSmartObject(current);
        if (fromCurrent) {
            if (ytmuIsMixPlaylistId(fromCurrent)) deferredMix = deferredMix ?: fromCurrent;
            else return fromCurrent;
        }

        id next = callObjectSelector(current, NSSelectorFromString(@"parentResponder"));
        if (!next || next == current) break;
        current = next;
    }

    // The ELM element entry itself can carry a watch/playlist endpoint.
    id directEntry = callObjectSelector(context, NSSelectorFromString(@"elementEntry"));
    if (directEntry) {
        NSString *fromDescription = extractPlaylistIdFromTextDescription([directEntry description]);
        if (fromDescription && !ytmuIsMixPlaylistId(fromDescription)) return fromDescription;
        if (fromDescription) deferredMix = deferredMix ?: fromDescription;
        NSString *fromEntry = ytmuPlaylistIdFromElementEntry(directEntry);
        if (fromEntry) {
            YTMU_PLAYLIST_LOG(@"Playlist ID from direct ELM elementEntry: %@ (%@)", fromEntry, NSStringFromClass([directEntry class]));
            return fromEntry;
        }
    }

    if (deferredMix) YTMU_PLAYLIST_LOG(@"ELM context mix candidate deferred until the playlist page model is checked");
    return nil;
}

static NSString *ytmuPlaylistIdFromELMNodeChain(id startingNode) {
    NSMutableSet<NSValue *> *visited = [NSMutableSet set];
    NSMutableArray<NSString *> *diagnostics = [NSMutableArray array];
    NSString *deferredMix = nil;
    id current = startingNode;
    for (NSUInteger depth = 0; current && depth < 16; depth++) {
        NSValue *pointer = [NSValue valueWithNonretainedObject:current];
        if ([visited containsObject:pointer]) break;
        [visited addObject:pointer];

        NSString *key = ytmuStringOrNil(callObjectSelector(current, NSSelectorFromString(@"key"))) ?: @"(no key)";
        NSString *candidate = ytmuPlaylistIdFromRendererObject(current, 0);
        id element = callObjectSelector(current, NSSelectorFromString(@"element"));
        NSString *protoText = callObjectSelector(element, NSSelectorFromString(@"protoText"));
        NSString *fromProtoText = ytmuPlaylistIdFromModelText(protoText);
        if (fromProtoText && (!candidate || ytmuIsMixPlaylistId(candidate) || !ytmuIsMixPlaylistId(fromProtoText))) candidate = fromProtoText;
        [diagnostics addObject:[NSString stringWithFormat:@"%lu:%@/%@ element=%@ protoText=%lu candidate=%@",
            (unsigned long)depth, NSStringFromClass([current class]), key,
            element ? NSStringFromClass([element class]) : @"(none)", (unsigned long)protoText.length,
            candidate ?: @"(none)"]];
        if (candidate) {
            if (ytmuIsMixPlaylistId(candidate)) deferredMix = deferredMix ?: candidate;
            else {
                YTMU_PLAYLIST_LOG(@"Playlist ID from ELM model chain: %@ key=%@ class=%@ element=%@", candidate, key,
                    NSStringFromClass([current class]), element ? NSStringFromClass([element class]) : @"(none)");
                return candidate;
            }
        }

        id next = callObjectSelector(current, NSSelectorFromString(@"parent"));
        if (!next || next == current) {
            id component = callObjectSelector(current, NSSelectorFromString(@"owningComponent"));
            next = callObjectSelector(component, NSSelectorFromString(@"materializedInstance"));
            if (!next || next == current) {
                id parentComponent = callObjectSelector(component, NSSelectorFromString(@"owningComponent"));
                next = callObjectSelector(parentComponent, NSSelectorFromString(@"materializedInstance"));
            }
        }
        current = next;
    }
    if (diagnostics.count > 0) {
        YTMU_PLAYLIST_LOG(@"Diag: ELM model chain: %@", [diagnostics componentsJoinedByString:@" | "]);
    }
    if (deferredMix) YTMU_PLAYLIST_LOG(@"ELM node chain only exposed mix ID %@; leaving it as a last resort", deferredMix);
    return nil;
}


static NSString *extractPlaylistIdFromHierarchy(UIView *sourceView) {
    // Resolve the tapped ELM command through its parent responders before scanning UI objects.
    NSString *elmPlaylistId = extractPlaylistIdFromELMContext(gLastDownloadTapELMContext ?: gLastDownloadTapContext);
    if (elmPlaylistId) {
        YTMU_PLAYLIST_LOG(@"Playlist ID from ELM context: %@", elmPlaylistId);
        return elmPlaylistId;
    }

    NSString *nodePlaylistId = ytmuPlaylistIdFromELMNodeChain(gLastDownloadTapNode);
    if (nodePlaylistId) return nodePlaylistId;

    NSMutableSet *visited = [NSMutableSet set];
    __block NSString *deferredMix = nil;

    NSString * (^preferNonMix)(NSString *, NSString *) = ^NSString *(NSString *candidate, NSString *source) {
        if (!isValidPlaylistBrowseID(candidate)) return nil;
        if (ytmuIsMixPlaylistId(candidate)) {
            if (!deferredMix) deferredMix = candidate;
            YTMU_PLAYLIST_LOG(@"Deferred mix ID %@ from %@ while checking page models", candidate, source);
            return nil;
        }
        YTMU_PLAYLIST_LOG(@"Playlist ID from %@: %@", source, candidate);
        return candidate;
    };

    // Liked Music is an automatic playlist with a fixed ID.
    NSString *pageTitle = [getPlaylistTitleFromHierarchy(sourceView) lowercaseString];
    if ([pageTitle isEqualToString:@"liked music"] || [pageTitle isEqualToString:@"your likes"]) {
        return @"LM";
    }

    // Search page models before the download badge's command, which can carry
    // only a radio/mix ID even when it sits on a saved-playlist page.
    NSString *playlistId = preferNonMix(extractPlaylistIdFromObject(sourceView, visited, 0), @"tapped view");
    if (playlistId) return playlistId;

    UIViewController *vc = nil;
    if (sourceView && [sourceView respondsToSelector:@selector(_viewControllerForAncestor)]) {
        vc = [sourceView _viewControllerForAncestor];
    }

    playlistId = preferNonMix(extractPlaylistIdFromObject(vc, visited, 0), @"view controller");
    if (playlistId) return playlistId;

    UIWindow *window = [UIApplication sharedApplication].keyWindow;
    UIViewController *root = window.rootViewController;
    if (root) {
        UIViewController *top = root;
        while (top.presentedViewController) top = top.presentedViewController;
        playlistId = preferNonMix(extractPlaylistIdFromObject(top, visited, 0), @"top controller");
        if (playlistId) return playlistId;
    }

    NSString *fromTap = ytmuPlaylistIdFromTapContext(gLastDownloadTapELMContext ?: gLastDownloadTapContext);
    if (fromTap && !ytmuIsMixPlaylistId(fromTap)) {
        YTMU_PLAYLIST_LOG(@"Playlist ID from the download button command: %@", fromTap);
        return fromTap;
    }
    if (fromTap) deferredMix = deferredMix ?: fromTap;
    if (deferredMix) YTMU_PLAYLIST_LOG(@"Using mix ID %@ only after page and playlist IDs were not found", deferredMix);
    return deferredMix;
}

// Joins the text of a {runs:[{text}...]} or {simpleText} object.
static NSString *ytmuTextFromRuns(id textObj) {
    if (![textObj isKindOfClass:[NSDictionary class]]) return nil;
    NSString *simple = textObj[@"simpleText"];
    if ([simple isKindOfClass:[NSString class]] && simple.length > 0) return simple;
    NSArray *runs = textObj[@"runs"];
    if (![runs isKindOfClass:[NSArray class]]) return nil;
    NSMutableString *joined = [NSMutableString string];
    for (NSDictionary *run in runs) {
        if (![run isKindOfClass:[NSDictionary class]]) continue;
        NSString *text = run[@"text"];
        if ([text isKindOfClass:[NSString class]]) [joined appendString:text];
    }
    return joined.length > 0 ? joined : nil;
}

// "3:45" or "1:02:03" -> seconds.
static NSInteger ytmuParseDurationText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return 0;
    NSInteger total = 0;
    for (NSString *part in [text componentsSeparatedByString:@":"]) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0 || [trimmed rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound) return 0;
        total = total * 60 + trimmed.integerValue;
    }
    return total;
}

static NSString *ytmuLastThumbnailURL(id thumbnailContainer) {
    if (![thumbnailContainer isKindOfClass:[NSDictionary class]]) return nil;
    NSArray *thumbs = thumbnailContainer[@"thumbnails"];
    if (![thumbs isKindOfClass:[NSArray class]] || thumbs.count == 0) return nil;
    NSDictionary *last = thumbs.lastObject;
    NSString *url = [last isKindOfClass:[NSDictionary class]] ? last[@"url"] : nil;
    return [url isKindOfClass:[NSString class]] && url.length > 0 ? url : nil;
}

static id ytmuDictPath(id obj, NSArray<NSString *> *path) {
    for (NSString *key in path) {
        if (![obj isKindOfClass:[NSDictionary class]]) return nil;
        obj = obj[key];
    }
    return obj;
}

static void ytmuAddTrackDict(NSMutableArray *tracks, NSString *videoId, NSString *title, NSString *artist, NSString *thumbnail, NSInteger duration) {
    if (![videoId isKindOfClass:[NSString class]] || videoId.length == 0) return;
    for (NSDictionary *d in tracks) {
        if ([d[@"videoId"] isEqualToString:videoId]) return;
    }
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[@"videoId"] = videoId;
    dict[@"title"] = title.length > 0 ? title : @"Track";
    if (artist.length > 0) dict[@"artist"] = artist;
    if (thumbnail.length > 0) dict[@"thumbnail"] = thumbnail;
    if (duration > 0) dict[@"duration"] = @(duration);
    [tracks addObject:dict];
}

// Pulls every track row out of a browse/next JSON response, with the title,
// artist, artwork and length shown in the list, so a download only needs
// /player for the stream itself.
static void extractTracksFromJSONObject(id obj, NSMutableArray *tracks) {
    if (!obj) return;

    if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) extractTracksFromJSONObject(item, tracks);
        return;
    }
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *dict = (NSDictionary *)obj;

    // Playlist and album rows.
    NSDictionary *renderer = dict[@"musicResponsiveListItemRenderer"];
    if ([renderer isKindOfClass:[NSDictionary class]]) {
        NSString *videoId = ytmuDictPath(renderer, @[@"playlistItemData", @"videoId"]);
        if (![videoId isKindOfClass:[NSString class]] || videoId.length == 0) {
            videoId = ytmuDictPath(renderer, @[@"overlay", @"musicItemThumbnailOverlayRenderer", @"content", @"musicPlayButtonRenderer", @"playNavigationEndpoint", @"watchEndpoint", @"videoId"]);
        }

        NSString *title = nil, *artist = nil;
        NSArray *flexColumns = renderer[@"flexColumns"];
        if ([flexColumns isKindOfClass:[NSArray class]]) {
            if (flexColumns.count > 0) title = ytmuTextFromRuns(ytmuDictPath(flexColumns[0], @[@"musicResponsiveListItemFlexColumnRenderer", @"text"]));
            if (flexColumns.count > 1) artist = ytmuTextFromRuns(ytmuDictPath(flexColumns[1], @[@"musicResponsiveListItemFlexColumnRenderer", @"text"]));
        }

        NSInteger duration = 0;
        NSArray *fixedColumns = renderer[@"fixedColumns"];
        if ([fixedColumns isKindOfClass:[NSArray class]] && fixedColumns.count > 0) {
            duration = ytmuParseDurationText(ytmuTextFromRuns(ytmuDictPath(fixedColumns[0], @[@"musicResponsiveListItemFixedColumnRenderer", @"text"])));
        }

        NSString *thumbnail = ytmuLastThumbnailURL(ytmuDictPath(renderer, @[@"thumbnail", @"musicThumbnailRenderer", @"thumbnail"]));

        ytmuAddTrackDict(tracks, videoId, title, artist, thumbnail, duration);
        return;
    }

    // Queue/mix rows (from the "next" endpoint).
    NSDictionary *panelRenderer = dict[@"playlistPanelVideoRenderer"];
    if ([panelRenderer isKindOfClass:[NSDictionary class]]) {
        NSString *artist = ytmuTextFromRuns(panelRenderer[@"shortBylineText"]);
        // Byline is "Artist • Album • Year"; keep the artist part.
        NSRange dot = [artist rangeOfString:@" • "];
        if (dot.location != NSNotFound) artist = [artist substringToIndex:dot.location];

        ytmuAddTrackDict(tracks,
                         panelRenderer[@"videoId"],
                         ytmuTextFromRuns(panelRenderer[@"title"]),
                         artist,
                         ytmuLastThumbnailURL(panelRenderer[@"thumbnail"]),
                         ytmuParseDurationText(ytmuTextFromRuns(panelRenderer[@"lengthText"])));
        return;
    }

    for (id val in dict.allValues) extractTracksFromJSONObject(val, tracks);
}

// WEB_REMIX client version sent with playlist lookups. If browse requests
// start failing with HTTP 400, bump this to a newer value.
#define YTMU_WEB_REMIX_VERSION @"1.20241106.01.00"

// Sends one InnerTube request and returns the parsed JSON (nil on failure).
// Must be called off the main thread: it blocks until the request finishes.
static NSDictionary *ytmuInnerTubeRequest(NSString *endpoint, NSDictionary *payload) {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://music.youtube.com/youtubei/v1/%@?prettyPrint=false", endpoint]];

    NSMutableDictionary *body = [payload mutableCopy];
    body[@"context"] = @{
        @"client": @{
            @"clientName": @"WEB_REMIX",
            @"clientVersion": YTMU_WEB_REMIX_VERSION,
            @"hl": @"en",
            @"gl": @"US"
        }
    };

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"https://music.youtube.com" forHTTPHeaderField:@"Origin"];
    [request setValue:@"https://music.youtube.com" forHTTPHeaderField:@"Referer"];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];

    // If a signed-in web session cookie exists, use it so private playlists
    // can resolve. Without it only public playlists and albums work.
    NSString *sapisid = nil;
    for (NSHTTPCookie *cookie in [[NSHTTPCookieStorage sharedHTTPCookieStorage] cookies]) {
        if ([cookie.name isEqualToString:@"SAPISID"]) { sapisid = cookie.value; break; }
    }
    NSString *authHeader = generateSAPISIDHASH(sapisid, @"https://music.youtube.com");
    if (authHeader) {
        [request setValue:authHeader forHTTPHeaderField:@"Authorization"];
        [request setValue:@"0" forHTTPHeaderField:@"X-Goog-AuthUser"];
    }

    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    dispatch_semaphore_t sema = dispatch_semaphore_create(0);
    __block NSData *responseData = nil;
    __block NSError *requestError = nil;
    __block NSInteger statusCode = 0;

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) statusCode = [(NSHTTPURLResponse *)response statusCode];
        if (data.length > 0) responseData = data;
        requestError = error;
        dispatch_semaphore_signal(sema);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sema, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC))) != 0) {
        [task cancel];
        YTMU_PLAYLIST_LOG(@"%@: timed out", endpoint);
        return nil;
    }

    YTMU_PLAYLIST_LOG(@"%@: HTTP %ld, %lu bytes, signedIn=%@, error=%@", endpoint, (long)statusCode, (unsigned long)responseData.length, authHeader ? @"yes" : @"no", requestError.localizedDescription ?: @"none");
    if (requestError || statusCode >= 400 || responseData.length == 0) return nil;

    id json = [NSJSONSerialization JSONObjectWithData:responseData options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] ? json : nil;
}

// Network half of the playlist lookup. Runs on a background queue and never
// touches UIKit (the old version walked views from a background thread).
static NSArray<NSDictionary *> *fetchPlaylistTracksFromAPI(NSString *playlistId) {
    NSMutableArray<NSDictionary *> *tracks = [NSMutableArray array];
    if (playlistId.length == 0) return tracks;

    NSString *browseId = browseIdForPlaylistId(playlistId);

    // Mixes/radios (RD…) can't be browsed; their tracks come from "next".
    // A mix is endless, so take the first batch (usually ~25–50 tracks).
    if (!browseId) {
        NSString *mixId = [playlistId hasPrefix:@"VL"] ? [playlistId substringFromIndex:2] : playlistId;
        NSDictionary *json = ytmuInnerTubeRequest(@"next", @{ @"playlistId": mixId, @"isAudioOnly": @YES });
        if (json) extractTracksFromJSONObject(json, tracks);
        YTMU_PLAYLIST_LOG(@"mix %@: %lu tracks", mixId, (unsigned long)tracks.count);
        return tracks;
    }

    NSString *continuation = nil;
    NSMutableSet<NSString *> *seenTokens = [NSMutableSet set];

    for (NSUInteger page = 0; page < 100; page++) {
        NSDictionary *payload = continuation.length > 0 ? @{ @"continuation": continuation } : @{ @"browseId": browseId };
        NSDictionary *json = ytmuInnerTubeRequest(@"browse", payload);
        if (!json) break;

        NSUInteger before = tracks.count;
        extractTracksFromJSONObject(json, tracks);

        NSString *nextToken = findContinuationToken(json, [NSMutableSet set], 0);
        YTMU_PLAYLIST_LOG(@"browse %@ page %lu: +%lu tracks (total %lu), next=%@", browseId, (unsigned long)page, (unsigned long)(tracks.count - before), (unsigned long)tracks.count, nextToken.length ? @"yes" : @"no");

        if (nextToken.length == 0 || [seenTokens containsObject:nextToken]) break;
        if (tracks.count == before && page > 0) break;

        [seenTokens addObject:nextToken];
        continuation = nextToken;
    }

    return tracks;
}

// ---------------------------------------------------------------------------
// Scroll-and-collect: for playlists the web API can't return (Liked Music and
// other private playlists, since that API isn't signed in), scroll the
// playlist on screen so the app itself loads every row, collecting tracks at
// each step. Runs on the main thread in small timed steps, never blocking.
// ---------------------------------------------------------------------------

static BOOL ytmuIsVerticalList(UIView *v) {
    if (![v isKindOfClass:[UICollectionView class]] && ![v isKindOfClass:[UITableView class]]) return NO;
    UIScrollView *sv = (UIScrollView *)v;
    if (!sv.window || sv.hidden || sv.alpha < 0.01) return NO;
    if (sv.bounds.size.height < 200) return NO;
    // Not a sideways carousel.
    return sv.contentSize.width <= sv.bounds.size.width + 1;
}

static UIScrollView *ytmuFindPlaylistScrollView(UIView *sourceView) {
    // The header with the download button is usually a row of the playlist
    // list itself, so the list is one of its ancestors. (The old code only
    // searched inside the header's own view controller, which is why it
    // never found anything on these pages.)
    for (UIView *v = sourceView.superview; v; v = v.superview) {
        if (ytmuIsVerticalList(v)) return (UIScrollView *)v;
    }

    // Otherwise the biggest vertical list on screen, outside the player.
    UIView *root = sourceView.window ?: [UIApplication sharedApplication].keyWindow;
    if (!root) return nil;
    UIScrollView *best = nil;
    CGFloat bestArea = 0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger seen = 0;
    while (queue.count > 0 && seen < 8000) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        seen++;
        if (v.hidden || v.alpha < 0.01) continue;
        if (gActivePlayerVC && [v isDescendantOfView:((UIViewController *)gActivePlayerVC).view]) continue;

        if (ytmuIsVerticalList(v)) {
            CGRect onScreen = CGRectIntersection([v convertRect:v.bounds toView:nil], v.window.bounds);
            CGFloat area = CGRectIsNull(onScreen) ? 0 : onScreen.size.width * onScreen.size.height;
            if (area > bestArea) { best = (UIScrollView *)v; bestArea = area; }
        }
        [queue addObjectsFromArray:v.subviews];
    }
    return best;
}

// Written to the log when a playlist can't be read, so the next fix can be
// based on what the page really looks like.
static void ytmuLogViewDiagnostics(UIView *sourceView, UIScrollView *list) {
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    for (UIView *v = sourceView; v && chain.count < 30; v = v.superview) {
        NSString *entry = NSStringFromClass([v class]);
        if ([v isKindOfClass:[UIScrollView class]]) {
            UIScrollView *sv = (UIScrollView *)v;
            entry = [entry stringByAppendingFormat:@"[%.0fx%.0f content %.0fx%.0f]", sv.bounds.size.width, sv.bounds.size.height, sv.contentSize.width, sv.contentSize.height];
        }
        [chain addObject:entry];
    }
    YTMU_PLAYLIST_LOG(@"Diag: tap chain: %@", [chain componentsJoinedByString:@" < "]);

    if (!list) {
        NSMutableArray<NSString *> *lists = [NSMutableArray array];
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:sourceView.window ?: [UIApplication sharedApplication].keyWindow];
        NSUInteger seen = 0;
        while (queue.count > 0 && seen < 8000 && lists.count < 15) {
            UIView *v = queue.firstObject;
            [queue removeObjectAtIndex:0];
            seen++;
            if ([v isKindOfClass:[UIScrollView class]] && v.bounds.size.height > 100) {
                UIScrollView *sv = (UIScrollView *)v;
                [lists addObject:[NSString stringWithFormat:@"%@[%.0fx%.0f content %.0fx%.0f%@]", NSStringFromClass([v class]), sv.bounds.size.width, sv.bounds.size.height, sv.contentSize.width, sv.contentSize.height, (v.hidden || !v.window) ? @" hidden" : @""]];
            }
            [queue addObjectsFromArray:v.subviews];
        }
        YTMU_PLAYLIST_LOG(@"Diag: scroll views on screen: %@", lists.count ? [lists componentsJoinedByString:@", "] : @"(none)");
        return;
    }

    NSArray<UIView *> *cells = [list isKindOfClass:[UICollectionView class]] ? (NSArray<UIView *> *)[(UICollectionView *)list visibleCells] : (NSArray<UIView *> *)[(UITableView *)list visibleCells];
    YTMU_PLAYLIST_LOG(@"Diag: list %@ has %lu visible cells", NSStringFromClass([list class]), (unsigned long)cells.count);
    NSUInteger shown = 0;
    for (UIView *cell in cells) {
        if (shown++ >= 3) break;
        NSUInteger messages = 0;
        NSUInteger modelTexts = 0;
        NSMutableOrderedSet<NSString *> *classes = [NSMutableOrderedSet orderedSet];
        NSString *videoId = ytmuVideoIdFromCellData(cell, &messages, &modelTexts, classes);
        NSMutableArray<NSString *> *subviewClasses = [NSMutableArray array];
        for (UIView *sub in cell.subviews) {
            [subviewClasses addObject:NSStringFromClass([sub class])];
            for (UIView *subsub in sub.subviews) {
                if (subviewClasses.count >= 8) break;
                [subviewClasses addObject:[@">" stringByAppendingString:NSStringFromClass([subsub class])]];
            }
            if (subviewClasses.count >= 8) break;
        }
        YTMU_PLAYLIST_LOG(@"Diag: cell %@ subviews=[%@] protobufs=%lu modelTexts=%lu [%@] videoId=%@",
            NSStringFromClass([cell class]), [subviewClasses componentsJoinedByString:@","], (unsigned long)messages, (unsigned long)modelTexts,
            [classes.array componentsJoinedByString:@","], videoId ?: @"(none)");
    }
}

static void ytmuMergeTracks(NSMutableArray<NSDictionary *> *into, NSMutableSet<NSString *> *seenIds, NSArray<NSDictionary *> *found) {
    for (NSDictionary *t in found) {
        NSString *vid = t[@"videoId"];
        if (vid.length == 0 || [seenIds containsObject:vid]) continue;
        [seenIds addObject:vid];
        [into addObject:t];
    }
}

static NSArray<NSDictionary *> *ytmuScanScrollView(UIScrollView *scrollView) {
    NSMutableArray *found = [NSMutableArray array];
    // Each visible cell, top to bottom, so tracks keep playlist order.
    NSArray<UIView *> *cells = nil;
    if ([scrollView isKindOfClass:[UICollectionView class]]) {
        cells = [(UICollectionView *)scrollView visibleCells];
    } else if ([scrollView isKindOfClass:[UITableView class]]) {
        cells = [(UITableView *)scrollView visibleCells];
    }
    cells = [cells sortedArrayUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ya = a.frame.origin.y, yb = b.frame.origin.y;
        return ya < yb ? NSOrderedAscending : (ya > yb ? NSOrderedDescending : NSOrderedSame);
    }];
    for (UIView *cell in cells) {
        // Older-style rows expose the track through getters.
        NSMutableArray *cellTracks = [NSMutableArray array];
        scanObjectForTracks(cell, cellTracks, [NSMutableSet set]);
        if (cellTracks.count > 0) {
            [found addObjectsFromArray:cellTracks];
            continue;
        }
        // Elements-based rows only have it in their protobuf data.
        NSString *videoId = ytmuVideoIdFromCellData(cell, NULL, NULL, nil);
        if (videoId) [found addObject:@{ @"videoId": videoId, @"title": @"Track" }];
    }
    return found;
}

static void ytmuCollectTracksByScrolling(UIView *sourceView, MBProgressHUD *hud, void (^done)(NSArray<NSDictionary *> *tracks, BOOL reachedEnd)) {
    UIScrollView *scrollView = ytmuFindPlaylistScrollView(sourceView);
    if (!scrollView) {
        YTMU_PLAYLIST_LOG(@"Scroll-collect: no scrollable list found");
        ytmuLogViewDiagnostics(sourceView, nil);
        done(@[], NO);
        return;
    }
    YTMU_PLAYLIST_LOG(@"Scroll-collect: using %@ (contentHeight=%.0f)", NSStringFromClass([scrollView class]), scrollView.contentSize.height);

    NSMutableArray<NSDictionary *> *tracks = [NSMutableArray array];
    NSMutableSet<NSString *> *seenIds = [NSMutableSet set];
    CGPoint originalOffset = scrollView.contentOffset;
    __block NSUInteger idleSteps = 0;
    __block NSUInteger steps = 0;
    __block void (^step)(void) = nil;

    // Start from the top so nothing above the current position is missed.
    [scrollView setContentOffset:CGPointMake(originalOffset.x, -scrollView.adjustedContentInset.top) animated:NO];

    step = ^{
        if (!scrollView.window) {
            YTMU_PLAYLIST_LOG(@"Scroll-collect: list left the screen; stopping with %lu tracks", (unsigned long)tracks.count);
            done(tracks, NO);
            step = nil;
            return;
        }

        NSUInteger before = tracks.count;
        ytmuMergeTracks(tracks, seenIds, ytmuScanScrollView(scrollView));
        idleSteps = (tracks.count == before) ? idleSteps + 1 : 0;
        steps++;

        UIEdgeInsets inset = scrollView.adjustedContentInset;
        CGFloat maxY = MAX(scrollView.contentSize.height + inset.bottom - scrollView.bounds.size.height, -inset.top);
        BOOL atBottom = scrollView.contentOffset.y >= maxY - 2;

        hud.label.text = [NSString stringWithFormat:@"Loading playlist... %lu tracks found", (unsigned long)tracks.count];

        // Stop at the bottom once a few extra waits have loaded nothing new
        // (the app fetches more rows when you near the end), or give up if
        // nothing new appears for a long stretch.
        BOOL reachedEnd = atBottom && idleSteps >= 4;
        if (reachedEnd || idleSteps >= 12 || steps >= 1500) {
            YTMU_PLAYLIST_LOG(@"Scroll-collect: done after %lu steps, %lu tracks, reachedEnd=%@", (unsigned long)steps, (unsigned long)tracks.count, reachedEnd ? @"yes" : @"no");
            if (tracks.count == 0) ytmuLogViewDiagnostics(sourceView, scrollView);
            [scrollView setContentOffset:originalOffset animated:NO];
            done(tracks, reachedEnd);
            step = nil;
            return;
        }

        if (!atBottom) {
            CGFloat next = MIN(scrollView.contentOffset.y + scrollView.bounds.size.height * 0.75, maxY);
            [scrollView setContentOffset:CGPointMake(scrollView.contentOffset.x, next) animated:NO];
        }
        void (^nextStep)(void) = step;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), nextStep);
    };

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), step);
}

// ===========================================================================
// Unified download pipeline
//
// Every download, whether it's the song that's playing or a whole playlist,
// goes through the same three steps:
//
//   1. A list of YTMUTrack. It comes from the player (one track), the
//      playlist browse API, or scrolling the playlist on screen.
//   2. YTMUStreamResolver turns each videoId into a stream URL. It checks a
//      cache first. Every player response the app loads itself is recorded
//      there (the current song and the ones it prefetches for the queue).
//      Only on a miss does it make its own /player request.
//   3. YTMUDownloadQueue downloads tracks one at a time. While a track
//      downloads, it resolves the next two in the background, so each URL is
//      fetched shortly before it's used (stream URLs expire after a few
//      hours). A URL that's rejected anyway is fetched again once.
//
// Details for every track go to YTMusicUltimate/playlist_log.txt.
// ===========================================================================

// Client info for our own /player requests. IOS_MUSIC is tried first, using
// the version of the YouTube Music app this tweak runs in. If lookups start
// failing for both clients, bump the IOS values to a current YouTube release.
#define YTMU_IOS_CLIENT_VERSION @"20.10.4"
#define YTMU_IOS_DEVICE_MODEL   @"iPhone16,2"
#define YTMU_IOS_OS_VERSION     @"18.3.2.22D82"
#define YTMU_IOS_OS_VERSION_UA  @"18_3_2"

// How many upcoming tracks to resolve while the current one downloads.
#define YTMU_PREFETCH_AHEAD 2

// ANDROID_VR (YouTube on Meta Quest) gives plain audio links that, unlike
// the iOS clients' links, usually download without extra tokens.
#define YTMU_ANDROID_VR_VERSION @"1.62.27"
#define YTMU_ANDROID_VR_UA      @"com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"

// Like callObjectSelector, for getters that return a number (lengthSeconds).
static long long callIntegerSelector(id target, SEL sel) {
    if (!target || !sel) return 0;
    @try {
        if (![target respondsToSelector:sel]) return 0;
        NSMethodSignature *sig = [target methodSignatureForSelector:sel];
        if (!sig || sig.numberOfArguments != 2) return 0;
        const char *ret = sig.methodReturnType;
        if (!ret) return 0;
        IMP imp = [target methodForSelector:sel];
        if (!imp) return 0;
        switch (ret[0]) {
            case 'q': case 'Q': case 'l': case 'L':
                return ((long long (*)(id, SEL))imp)(target, sel);
            case 'i':
                return ((int (*)(id, SEL))imp)(target, sel);
            case 'I':
                return ((unsigned int (*)(id, SEL))imp)(target, sel);
            case 'd':
                return (long long)((double (*)(id, SEL))imp)(target, sel);
            case 'f':
                return (long long)((float (*)(id, SEL))imp)(target, sel);
            case '@': {
                id obj = ((id (*)(id, SEL))imp)(target, sel);
                if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]]) {
                    return [obj longLongValue];
                }
                return 0;
            }
            default:
                return 0;
        }
    } @catch (NSException *e) {
        return 0;
    }
}

static NSString *ytmuStringOrNil(id value) {
    return ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) ? value : nil;
}

// Stream URLs carry their expiry time: ".../expire/1730000000/..." or "expire=1730000000".
static NSDate *ytmuExpiryFromStreamURL(NSString *url) {
    if (url.length == 0) return nil;
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"expire[/=](\\d{9,11})" options:0 error:nil];
    });
    NSTextCheckingResult *match = [regex firstMatchInString:url options:0 range:NSMakeRange(0, url.length)];
    if (!match) return nil;
    return [NSDate dateWithTimeIntervalSince1970:[[url substringWithRange:[match rangeAtIndex:1]] doubleValue]];
}

// Playlist thumbnails are tiny (60x60). Ask for album-art size instead.
static NSString *ytmuLargeThumbnailURL(NSString *url) {
    if (url.length == 0) return nil;
    if (![url containsString:@"googleusercontent.com"] && ![url containsString:@"ggpht.com"]) return url;
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"=w\\d+-h\\d+" options:0 error:nil];
    });
    return [regex stringByReplacingMatchesInString:url options:0 range:NSMakeRange(0, url.length) withTemplate:@"=w544-h544"];
}

// Blocking GET for small files (HLS manifests, cover art). Background threads only.
static NSData *ytmuGetData(NSString *urlString, NSTimeInterval timeout, NSString *userAgent, NSInteger *outStatus) {
    if (outStatus) *outStatus = 0;
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return nil;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = timeout;
    if (userAgent.length > 0) [request setValue:userAgent forHTTPHeaderField:@"User-Agent"];

    dispatch_semaphore_t sema = dispatch_semaphore_create(0);
    __block NSData *result = nil;
    __block NSInteger status = 0;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) status = [(NSHTTPURLResponse *)response statusCode];
        if (!error && data.length > 0 && (status == 0 || status < 400)) result = data;
        dispatch_semaphore_signal(sema);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sema, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout + 5) * NSEC_PER_SEC))) != 0) {
        [task cancel];
        return nil;
    }
    if (outStatus) *outStatus = status;
    return result;
}

// Blocking JSON POST. Background threads only.
static NSDictionary *ytmuPostJSON(NSString *urlString, NSDictionary<NSString *, NSString *> *headers, NSDictionary *body, NSTimeInterval timeout, NSInteger *outStatus, NSString **outError) {
    if (outStatus) *outStatus = 0;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlString]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = timeout;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:key];
    }];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    dispatch_semaphore_t sema = dispatch_semaphore_create(0);
    __block NSData *responseData = nil;
    __block NSInteger status = 0;
    __block NSString *errorText = nil;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) status = [(NSHTTPURLResponse *)response statusCode];
        responseData = data;
        errorText = error.localizedDescription;
        dispatch_semaphore_signal(sema);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sema, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout + 5) * NSEC_PER_SEC))) != 0) {
        [task cancel];
        if (outError) *outError = @"timed out";
        return nil;
    }
    if (outStatus) *outStatus = status;
    if (outError) *outError = errorText;
    if (responseData.length == 0) return nil;
    id json = [NSJSONSerialization JSONObjectWithData:responseData options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] ? json : nil;
}

#pragma mark - Models

// One track to download. Only videoId is required; the rest is filled in
// from the stream lookup when missing.
@interface YTMUTrack : NSObject
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *thumbnailURL;
@property (nonatomic) NSInteger durationSeconds;
+ (NSArray<YTMUTrack *> *)tracksFromDictionaries:(NSArray<NSDictionary *> *)dicts;
@end

@implementation YTMUTrack
+ (NSArray<YTMUTrack *> *)tracksFromDictionaries:(NSArray<NSDictionary *> *)dicts {
    NSMutableArray<YTMUTrack *> *tracks = [NSMutableArray array];
    for (NSDictionary *dict in dicts) {
        NSString *videoId = ytmuStringOrNil(dict[@"videoId"]);
        if (!videoId) continue;
        YTMUTrack *track = [YTMUTrack new];
        track.videoId = videoId;
        NSString *title = ytmuStringOrNil(dict[@"title"]);
        track.title = [title isEqualToString:@"Track"] ? nil : title;
        track.artist = ytmuStringOrNil(dict[@"artist"]);
        track.thumbnailURL = ytmuLargeThumbnailURL(ytmuStringOrNil(dict[@"thumbnail"]));
        track.durationSeconds = [dict[@"duration"] integerValue];
        [tracks addObject:track];
    }
    return tracks;
}
@end

// Everything a player response gives us for one track.
@interface YTMUStreamInfo : NSObject
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, copy) NSString *hlsManifestURL;   // HLS master playlist
@property (nonatomic, copy) NSString *directAudioURL;   // plain adaptive audio URL (fallback)
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *thumbnailURL;
@property (nonatomic) NSInteger durationSeconds;
@property (nonatomic, copy) NSString *source;           // "app", "IOS_MUSIC", "ANDROID_VR", "IOS"
@property (nonatomic, copy) NSString *userAgent;        // must be sent when downloading our own links
@property (nonatomic, strong) NSDate *fetchedAt;
@property (nonatomic, strong) NSDate *expiresAt;
- (BOOL)hasStream;
- (BOOL)isFresh;
@end

@implementation YTMUStreamInfo
- (BOOL)hasStream {
    return self.hlsManifestURL.length > 0 || self.directAudioURL.length > 0;
}
- (BOOL)isFresh {
    if (![self hasStream]) return NO;
    NSDate *now = [NSDate date];
    // Leave a margin so a URL doesn't expire halfway through a download.
    if (self.expiresAt) return [self.expiresAt timeIntervalSinceDate:now] > 15 * 60;
    return [now timeIntervalSinceDate:(self.fetchedAt ?: now)] < 60 * 60;
}
@end

// Reads a player response object the app built (YTIPlayerResponse).
static YTMUStreamInfo *ytmuStreamInfoFromPlayerData(id playerData) {
    if (!playerData) return nil;
    id videoDetails = callObjectSelector(playerData, NSSelectorFromString(@"videoDetails"));
    NSString *videoId = ytmuStringOrNil(callObjectSelector(videoDetails, NSSelectorFromString(@"videoId")));
    if (!videoId) return nil;

    id streamingData = callObjectSelector(playerData, NSSelectorFromString(@"streamingData"));

    YTMUStreamInfo *info = [YTMUStreamInfo new];
    info.videoId = videoId;
    info.hlsManifestURL = ytmuStringOrNil(callObjectSelector(streamingData, NSSelectorFromString(@"hlsManifestURL")));
    info.title = ytmuStringOrNil(callObjectSelector(videoDetails, NSSelectorFromString(@"title")));
    info.author = ytmuStringOrNil(callObjectSelector(videoDetails, NSSelectorFromString(@"author")));
    info.durationSeconds = (NSInteger)callIntegerSelector(videoDetails, NSSelectorFromString(@"lengthSeconds"));

    id thumbnailDetails = callObjectSelector(videoDetails, NSSelectorFromString(@"thumbnail"));
    NSArray *thumbnails = callObjectSelector(thumbnailDetails, NSSelectorFromString(@"thumbnailsArray"));
    if ([thumbnails isKindOfClass:[NSArray class]] && thumbnails.count > 0) {
        info.thumbnailURL = ytmuStringOrNil(callObjectSelector(thumbnails.lastObject, NSSelectorFromString(@"URL")));
    }

    info.source = @"app";
    info.fetchedAt = [NSDate date];
    info.expiresAt = ytmuExpiryFromStreamURL(info.hlsManifestURL);
    return info;
}

// Reads a /player JSON response from our own request.
static YTMUStreamInfo *ytmuStreamInfoFromPlayerJSON(NSDictionary *json, NSString *videoId, NSString *source, NSString **outReason) {
    NSDictionary *playability = json[@"playabilityStatus"];
    NSString *status = [playability isKindOfClass:[NSDictionary class]] ? ytmuStringOrNil(playability[@"status"]) : nil;
    if (status && ![status isEqualToString:@"OK"]) {
        if (outReason) *outReason = [NSString stringWithFormat:@"%@ (%@)", status, ytmuStringOrNil(playability[@"reason"]) ?: @"no reason given"];
        return nil;
    }

    NSDictionary *streamingData = json[@"streamingData"];
    if (![streamingData isKindOfClass:[NSDictionary class]]) {
        if (outReason) *outReason = @"no streamingData";
        return nil;
    }

    YTMUStreamInfo *info = [YTMUStreamInfo new];
    info.videoId = videoId;
    info.source = source;
    info.fetchedAt = [NSDate date];

    // Note the JSON key is "hlsManifestUrl". The old code looked for
    // "hlsManifestURL" (the in-app property name), so it never found HLS here.
    info.hlsManifestURL = ytmuStringOrNil(streamingData[@"hlsManifestUrl"]) ?: ytmuStringOrNil(streamingData[@"hlsManifestURL"]);

    // Best AAC audio with a plain URL. Formats that only have a
    // signatureCipher can't be used without deciphering, so they're skipped.
    NSInteger bestBitrate = -1;
    NSUInteger cipheredOnly = 0;
    NSArray *adaptiveFormats = streamingData[@"adaptiveFormats"];
    if ([adaptiveFormats isKindOfClass:[NSArray class]]) {
        for (NSDictionary *fmt in adaptiveFormats) {
            if (![fmt isKindOfClass:[NSDictionary class]]) continue;
            NSString *mime = ytmuStringOrNil(fmt[@"mimeType"]);
            if (![mime hasPrefix:@"audio/mp4"]) continue;
            NSString *url = ytmuStringOrNil(fmt[@"url"]);
            if (!url) {
                if (fmt[@"signatureCipher"] || fmt[@"cipher"]) cipheredOnly++;
                continue;
            }
            NSInteger bitrate = [fmt[@"bitrate"] integerValue];
            if (bitrate > bestBitrate) {
                bestBitrate = bitrate;
                info.directAudioURL = url;
            }
        }
    }

    if (![info hasStream]) {
        if (outReason) *outReason = cipheredOnly > 0 ? @"only ciphered formats" : @"no audio formats";
        return nil;
    }

    NSDictionary *videoDetails = json[@"videoDetails"];
    if ([videoDetails isKindOfClass:[NSDictionary class]]) {
        info.title = ytmuStringOrNil(videoDetails[@"title"]);
        info.author = ytmuStringOrNil(videoDetails[@"author"]);
        info.durationSeconds = [videoDetails[@"lengthSeconds"] integerValue];
        NSArray *thumbs = videoDetails[@"thumbnail"][@"thumbnails"];
        if ([thumbs isKindOfClass:[NSArray class]] && thumbs.count > 0 && [thumbs.lastObject isKindOfClass:[NSDictionary class]]) {
            info.thumbnailURL = ytmuStringOrNil([thumbs.lastObject objectForKey:@"url"]);
        }
    }

    info.expiresAt = ytmuExpiryFromStreamURL(info.hlsManifestURL ?: info.directAudioURL);
    return info;
}

static NSString *ytmuDeviceModel(void) {
    struct utsname systemInfo;
    if (uname(&systemInfo) != 0) return @"iPhone14,2";
    NSString *model = [NSString stringWithCString:systemInfo.machine encoding:NSUTF8StringEncoding];
    return [model hasPrefix:@"iPhone"] || [model hasPrefix:@"iPad"] ? model : @"iPhone14,2";
}

// How often each lookup method's links were refused at download time.
// Methods that keep failing are tried last; one success resets the count.
static NSMutableDictionary<NSString *, NSNumber *> *ytmuClientStrikeTable(void) {
    static NSMutableDictionary *table;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ table = [NSMutableDictionary dictionary]; });
    return table;
}

static NSInteger ytmuClientStrikes(NSString *name) {
    if (name.length == 0) return 0;
    NSMutableDictionary *table = ytmuClientStrikeTable();
    @synchronized (table) { return [table[name] integerValue]; }
}

static void ytmuReportClientDownload(NSString *name, BOOL ok) {
    if (name.length == 0 || [name isEqualToString:@"app"]) return;
    NSMutableDictionary *table = ytmuClientStrikeTable();
    @synchronized (table) {
        NSInteger strikes = ok ? 0 : [table[name] integerValue] + 1;
        if (!ok && strikes == 3) YTMU_PLAYLIST_LOG(@"  %@ links keep getting refused; trying other methods first from now on", name);
        table[name] = @(strikes);
    }
}

static NSArray<NSDictionary *> *ytmuPlayerClients(void) {
    NSString *appVersion = ytmuStringOrNil([[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]) ?: @"7.27.4";
    NSString *model = ytmuDeviceModel();
    NSString *osVersion = [UIDevice currentDevice].systemVersion ?: @"17.5";
    NSString *osVersionUA = [osVersion stringByReplacingOccurrencesOfString:@"." withString:@"_"];

    NSArray<NSDictionary *> *clients = @[
        @{
            @"name": @"IOS_MUSIC",
            @"id": @"26",
            @"version": appVersion,
            @"host": @"https://youtubei.googleapis.com",
            @"userAgent": [NSString stringWithFormat:@"com.google.ios.youtubemusic/%@ (%@; U; CPU iOS %@ like Mac OS X;)", appVersion, model, osVersionUA],
            @"client": @{
                @"clientName": @"IOS_MUSIC",
                @"clientVersion": appVersion,
                @"deviceMake": @"Apple",
                @"deviceModel": model,
                @"osName": @"iOS",
                @"osVersion": osVersion
            }
        },
        @{
            @"name": @"ANDROID_VR",
            @"id": @"28",
            @"version": YTMU_ANDROID_VR_VERSION,
            @"host": @"https://www.youtube.com",
            @"userAgent": YTMU_ANDROID_VR_UA,
            @"client": @{
                @"clientName": @"ANDROID_VR",
                @"clientVersion": YTMU_ANDROID_VR_VERSION,
                @"deviceMake": @"Oculus",
                @"deviceModel": @"Quest 3",
                @"androidSdkVersion": @32,
                @"osName": @"Android",
                @"osVersion": @"12L",
                @"userAgent": YTMU_ANDROID_VR_UA
            }
        },
        @{
            @"name": @"IOS",
            @"id": @"5",
            @"version": YTMU_IOS_CLIENT_VERSION,
            @"host": @"https://youtubei.googleapis.com",
            @"userAgent": [NSString stringWithFormat:@"com.google.ios.youtube/%@ (%@; U; CPU iOS %@ like Mac OS X;)", YTMU_IOS_CLIENT_VERSION, YTMU_IOS_DEVICE_MODEL, YTMU_IOS_OS_VERSION_UA],
            @"client": @{
                @"clientName": @"IOS",
                @"clientVersion": YTMU_IOS_CLIENT_VERSION,
                @"deviceMake": @"Apple",
                @"deviceModel": YTMU_IOS_DEVICE_MODEL,
                @"osName": @"iOS",
                @"osVersion": YTMU_IOS_OS_VERSION
            }
        }
    ];

    // Stable sort: fewest refusals first, otherwise the order above.
    return [clients sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSInteger sa = ytmuClientStrikes(a[@"name"]) >= 3 ? 1 : 0;
        NSInteger sb = ytmuClientStrikes(b[@"name"]) >= 3 ? 1 : 0;
        return sa < sb ? NSOrderedAscending : (sa > sb ? NSOrderedDescending : NSOrderedSame);
    }];
}

// Our own /player lookup, used only when the app hasn't loaded this track.
// Methods in `excluded` are skipped (their links already failed for it).
// After YouTube answers with a bot check or "too many requests", our own
// lookups stop for a while instead of adding to the pile.
static NSDate *gOwnLookupsPausedUntil = nil;

static NSDate *ytmuOwnLookupsPausedUntil(void) {
    @synchronized ([YTMUStreamInfo class]) { return gOwnLookupsPausedUntil; }
}

static void ytmuPauseOwnLookups(NSString *why) {
    @synchronized ([YTMUStreamInfo class]) {
        if (gOwnLookupsPausedUntil && [gOwnLookupsPausedUntil timeIntervalSinceNow] > 0) return;
        gOwnLookupsPausedUntil = [NSDate dateWithTimeIntervalSinceNow:30 * 60];
    }
    YTMU_PLAYLIST_LOG(@"  Pausing our own lookups for 30 minutes (%@)", why);
}

static YTMUStreamInfo *ytmuFetchStreamInfoFromNetwork(NSString *videoId, NSSet<NSString *> *excluded, NSString **outReason) {
    NSDate *pausedUntil = ytmuOwnLookupsPausedUntil();
    if (pausedUntil && [pausedUntil timeIntervalSinceNow] > 0) {
        if (outReason) *outReason = [NSString stringWithFormat:@"own lookups paused for %.0f more min after YouTube's bot check", ceil([pausedUntil timeIntervalSinceNow] / 60.0)];
        return nil;
    }
    NSString *hl = [[NSLocale currentLocale] objectForKey:NSLocaleLanguageCode] ?: @"en";
    NSString *gl = [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode] ?: @"US";
    NSMutableArray<NSString *> *reasons = [NSMutableArray array];

    for (NSDictionary *client in ytmuPlayerClients()) {
        if ([excluded containsObject:client[@"name"]]) continue;

        NSMutableDictionary *clientContext = [client[@"client"] mutableCopy];
        clientContext[@"hl"] = hl;
        clientContext[@"gl"] = gl;

        NSDictionary *body = @{
            @"context": @{ @"client": clientContext },
            @"videoId": videoId,
            @"contentCheckOk": @YES,
            @"racyCheckOk": @YES
        };
        NSDictionary *headers = @{
            @"User-Agent": client[@"userAgent"],
            @"X-Youtube-Client-Name": client[@"id"],
            @"X-Youtube-Client-Version": client[@"version"]
        };

        NSInteger status = 0;
        NSString *networkError = nil;
        NSString *url = [client[@"host"] stringByAppendingString:@"/youtubei/v1/player?prettyPrint=false"];
        NSDictionary *json = ytmuPostJSON(url, headers, body, 15, &status, &networkError);

        NSString *reason = nil;
        YTMUStreamInfo *info = json ? ytmuStreamInfoFromPlayerJSON(json, videoId, client[@"name"], &reason) : nil;
        if (info) {
            info.userAgent = client[@"userAgent"];
            YTMU_PLAYLIST_LOG(@"  %@: resolved via %@ (hls=%@, direct=%@)%@", videoId, client[@"name"],
                info.hlsManifestURL ? @"yes" : @"no", info.directAudioURL ? @"yes" : @"no",
                reasons.count ? [NSString stringWithFormat:@" after %@", [reasons componentsJoinedByString:@"; "]] : @"");
            return info;
        }
        if (!reason) reason = [NSString stringWithFormat:@"HTTP %ld%@", (long)status, networkError ? [@", " stringByAppendingString:networkError] : @""];
        [reasons addObject:[NSString stringWithFormat:@"%@: %@", client[@"name"], reason]];
        if (status == 429 || [reason rangeOfString:@"not a bot" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            ytmuPauseOwnLookups([NSString stringWithFormat:@"%@: %@", client[@"name"], reason]);
            break;
        }
    }

    NSString *summary = reasons.count ? [reasons componentsJoinedByString:@"; "] : @"every lookup method already failed for this track";
    YTMU_PLAYLIST_LOG(@"  %@: no stream found (%@)", videoId, summary);
    if (outReason) *outReason = summary;
    return nil;
}

// Picks the audio-only rendition out of an HLS master playlist (itag 234,
// then 233, then any audio). Sets *outStatus to the HTTP status of the fetch.
static NSString *ytmuAudioURLFromHLSManifest(NSString *manifestURL, NSString *userAgent, NSInteger *outStatus) {
    if (manifestURL.length == 0) return nil;
    NSData *data = ytmuGetData(manifestURL, 15, userAgent, outStatus);
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (text.length == 0) return nil;

    NSURL *baseURL = [NSURL URLWithString:manifestURL];
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];

    NSString *(^uriFromLine)(NSString *) = ^NSString *(NSString *line) {
        NSRange start = [line rangeOfString:@"URI=\""];
        if (start.location == NSNotFound) return nil;
        NSUInteger from = NSMaxRange(start);
        NSRange end = [line rangeOfString:@"\"" options:0 range:NSMakeRange(from, line.length - from)];
        if (end.location == NSNotFound) return nil;
        NSString *uri = [line substringWithRange:NSMakeRange(from, end.location - from)];
        return [NSURL URLWithString:uri relativeToURL:baseURL].absoluteString ?: uri;
    };

    for (NSString *groupID in @[@"234", @"233"]) {
        NSString *needle = [NSString stringWithFormat:@"GROUP-ID=\"%@\"", groupID];
        for (NSString *line in lines) {
            if ([line hasPrefix:@"#EXT-X-MEDIA"] && [line containsString:@"TYPE=AUDIO"] && [line containsString:needle]) {
                NSString *uri = uriFromLine(line);
                if (uri.length > 0) return uri;
            }
        }
    }
    for (NSString *line in lines) {
        if ([line hasPrefix:@"#EXT-X-MEDIA"] && [line containsString:@"TYPE=AUDIO"]) {
            NSString *uri = uriFromLine(line);
            if (uri.length > 0) return uri;
        }
    }
    return nil;
}

#pragma mark - Resolver

@interface YTMUStreamResolver : NSObject
+ (instancetype)shared;
- (void)recordStreamInfo:(YTMUStreamInfo *)info;
- (YTMUStreamInfo *)freshCachedInfoForVideoId:(NSString *)videoId;
- (void)invalidateVideoId:(NSString *)videoId;
// Blocking; call from a background thread.
- (YTMUStreamInfo *)resolveVideoId:(NSString *)videoId error:(NSString **)error;
// Same, but never returns a stream from the given sources ("app", client names).
- (YTMUStreamInfo *)resolveVideoId:(NSString *)videoId excluding:(NSSet<NSString *> *)excluded error:(NSString **)error;
// Resolves in the background and stores the result in the cache.
- (void)prefetchVideoIds:(NSArray<NSString *> *)videoIds;
@end

@implementation YTMUStreamResolver {
    NSMutableDictionary<NSString *, YTMUStreamInfo *> *_cache;
    NSMutableDictionary<NSString *, dispatch_group_t> *_inFlight;
    dispatch_queue_t _prefetchQueue;
    dispatch_semaphore_t _networkSlots;
}

+ (instancetype)shared {
    static YTMUStreamResolver *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [YTMUStreamResolver new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _cache = [NSMutableDictionary dictionary];
        _inFlight = [NSMutableDictionary dictionary];
        _prefetchQueue = dispatch_queue_create("ytmu.resolver.prefetch", DISPATCH_QUEUE_CONCURRENT);
        // At most two of our own /player requests at a time.
        _networkSlots = dispatch_semaphore_create(2);
    }
    return self;
}

- (void)recordStreamInfo:(YTMUStreamInfo *)info {
    if (info.videoId.length == 0 || ![info hasStream]) return;
    @synchronized (self) {
        YTMUStreamInfo *existing = _cache[info.videoId];
        // Prefer the app's own response: it was made signed in.
        if (existing && [existing isFresh] && [existing.source isEqualToString:@"app"] && ![info.source isEqualToString:@"app"]) return;
        _cache[info.videoId] = info;

        if (_cache.count > 300) {
            for (NSString *key in _cache.allKeys) {
                if (![_cache[key] isFresh]) [_cache removeObjectForKey:key];
            }
            while (_cache.count > 300) {
                NSString *oldestKey = nil;
                NSDate *oldest = nil;
                for (NSString *key in _cache) {
                    NSDate *fetched = _cache[key].fetchedAt;
                    if (!oldest || [fetched compare:oldest] == NSOrderedAscending) { oldest = fetched; oldestKey = key; }
                }
                if (!oldestKey) break;
                [_cache removeObjectForKey:oldestKey];
            }
        }
    }
}

- (YTMUStreamInfo *)freshCachedInfoForVideoId:(NSString *)videoId {
    if (videoId.length == 0) return nil;
    @synchronized (self) {
        YTMUStreamInfo *info = _cache[videoId];
        return [info isFresh] ? info : nil;
    }
}

- (void)invalidateVideoId:(NSString *)videoId {
    if (videoId.length == 0) return;
    @synchronized (self) {
        [_cache removeObjectForKey:videoId];
    }
}

// Registers a fetch for videoId. Returns nil if one is already running.
- (dispatch_group_t)claimFetchForVideoId:(NSString *)videoId {
    @synchronized (self) {
        if (_inFlight[videoId]) return nil;
        dispatch_group_t group = dispatch_group_create();
        dispatch_group_enter(group);
        _inFlight[videoId] = group;
        return group;
    }
}

- (dispatch_group_t)inFlightGroupForVideoId:(NSString *)videoId {
    @synchronized (self) {
        return _inFlight[videoId];
    }
}

- (YTMUStreamInfo *)runFetchForVideoId:(NSString *)videoId group:(dispatch_group_t)group excluding:(NSSet<NSString *> *)excluded error:(NSString **)error {
    dispatch_semaphore_wait(_networkSlots, DISPATCH_TIME_FOREVER);
    NSString *reason = nil;
    YTMUStreamInfo *info = nil;
    @try {
        info = ytmuFetchStreamInfoFromNetwork(videoId, excluded, &reason);
    } @catch (NSException *e) {
        reason = [NSString stringWithFormat:@"exception: %@", e.reason];
    }
    dispatch_semaphore_signal(_networkSlots);

    if (info) [self recordStreamInfo:info];
    @synchronized (self) {
        if (_inFlight[videoId] == group) [_inFlight removeObjectForKey:videoId];
    }
    dispatch_group_leave(group);

    if (!info && error) *error = reason ?: @"No playable stream";
    return info;
}

// A cached stream is usable unless its source is excluded for this track or
// keeps getting refused (prefetches may have used it before that showed).
- (YTMUStreamInfo *)usableCachedInfoForVideoId:(NSString *)videoId excluding:(NSSet<NSString *> *)excluded {
    YTMUStreamInfo *cached = [self freshCachedInfoForVideoId:videoId];
    if (!cached) return nil;
    if ([excluded containsObject:cached.source]) return nil;
    if (![cached.source isEqualToString:@"app"] && ytmuClientStrikes(cached.source) >= 3) return nil;
    return cached;
}

- (YTMUStreamInfo *)resolveVideoId:(NSString *)videoId error:(NSString **)error {
    return [self resolveVideoId:videoId excluding:nil error:error];
}

- (YTMUStreamInfo *)resolveVideoId:(NSString *)videoId excluding:(NSSet<NSString *> *)excluded error:(NSString **)error {
    if (videoId.length == 0) {
        if (error) *error = @"Missing video ID";
        return nil;
    }

    for (int round = 0; round < 3; round++) {
        YTMUStreamInfo *cached = [self usableCachedInfoForVideoId:videoId excluding:excluded];
        if (cached) return cached;

        dispatch_group_t mine = [self claimFetchForVideoId:videoId];
        if (mine) return [self runFetchForVideoId:videoId group:mine excluding:excluded error:error];

        // A prefetch for this track is already running; wait for it rather
        // than asking twice, then check the cache again.
        dispatch_group_t running = [self inFlightGroupForVideoId:videoId];
        if (running) dispatch_group_wait(running, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45 * NSEC_PER_SEC)));
    }

    YTMUStreamInfo *cached = [self usableCachedInfoForVideoId:videoId excluding:excluded];
    if (!cached && error) *error = @"Stream lookup did not finish";
    return cached;
}

- (void)prefetchVideoIds:(NSArray<NSString *> *)videoIds {
    for (NSString *videoId in videoIds) {
        if (videoId.length == 0 || [self freshCachedInfoForVideoId:videoId]) continue;
        dispatch_group_t group = [self claimFetchForVideoId:videoId];
        if (!group) continue;
        dispatch_async(_prefetchQueue, ^{
            [self runFetchForVideoId:videoId group:group excluding:nil error:NULL];
        });
    }
}
@end

// Record every player response the app reads: the song that's playing and
// the ones it loads ahead for the queue. A download of any of those tracks
// then uses the app's own (signed-in) stream instead of our request.
static void ytmuRecordAppPlayerData(id playerData) {
    if (!playerData) return;
    static NSHashTable *seen;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ seen = [NSHashTable weakObjectsHashTable]; });

    @synchronized (seen) {
        if ([seen containsObject:playerData]) return;
        [seen addObject:playerData];
    }

    YTMUStreamInfo *info = ytmuStreamInfoFromPlayerData(playerData);
    if ([info hasStream]) [[YTMUStreamResolver shared] recordStreamInfo:info];
}

%hook YTPlayerResponse
- (id)playerData {
    id data = %orig;
    @try {
        ytmuRecordAppPlayerData(data);
    } @catch (NSException *e) {}
    return data;
}
%end

#pragma mark - Queue

typedef NS_ENUM(NSInteger, YTMUDownloadResult) {
    YTMUDownloadResultOK,
    YTMUDownloadResultFailed,
    YTMUDownloadResultStreamExpired,   // URL rejected; worth one fresh lookup
    YTMUDownloadResultCancelled
};

static BOOL ytmuOutputLooksLikeExpiredURL(NSString *output) {
    if (output.length == 0) return NO;
    return [output containsString:@"403 Forbidden"] || [output containsString:@"HTTP error 403"] ||
           [output containsString:@"410 Gone"] || [output containsString:@"HTTP error 410"];
}

static double ytmuRandomBetween(double low, double high) {
    return low + (high - low) * ((double)arc4random_uniform(10001) / 10000.0);
}

// The app's own "next" button; falls back to seeking to the end of the song.
static NSString *ytmuSkipToNextTrack(void) {
    YTMNowPlayingViewController *nowPlaying = gNowPlayingVC;
    if (nowPlaying && [nowPlaying respondsToSelector:@selector(didTapNextButton)]) {
        [nowPlaying didTapNextButton];
        return @"next button";
    }
    YTPlayerViewController *player = gActivePlayerVC;
    CGFloat total = getTotalMediaTimeFromHierarchy(nil);
    if (player && total > 3 && [player respondsToSelector:@selector(seekToTime:)]) {
        [player seekToTime:total - 0.5];
        return @"seek to end";
    }
    return nil;
}

@interface YTMUDownloadQueue : NSObject <StatisticsDelegate>
+ (instancetype)shared;
- (void)enqueueTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial;
// Playlists: play through the songs in the app and save each from its own stream.
- (void)startPlayThroughForTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial;
// Playlists: the app's own prefetch service loads each song; nothing plays.
- (void)startNativePrefetchForTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial;
@property (atomic) BOOL cancelRequested;
@property (atomic) NSUInteger batchIndex;
@property (atomic) NSUInteger batchCount;
@property (atomic) NSInteger currentDuration;
@property (nonatomic, strong) MBProgressHUD *hud;   // main thread only
@property (nonatomic, copy) NSString *hudTrackName;    // main thread only
@property (nonatomic, strong) UIImage *hudLastChip;    // main thread only
// Every audio download uses the top banner. Main thread only.
@property (nonatomic, strong) YTMUDownloadBanner *banner;
- (void)showOneShotResult:(YTMUBannerResult)result title:(NSString *)title detail:(NSString *)detail;
- (void)finishProgressWithResult:(YTMUBannerResult)result title:(NSString *)title detail:(NSString *)detail;
@end

static UIWindow *ytmuActiveWindow(void) {
    UIApplication *application = [UIApplication sharedApplication];
    UIWindow *keyWindow = application.keyWindow;
    if (keyWindow) return keyWindow;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in application.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]] || scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) return window;
        }
    }
    return application.windows.firstObject;
}

// Result chip shown under the current track: how the previous one went.
typedef NS_ENUM(NSInteger, YTMULastResult) {
    YTMULastResultSaved,
    YTMULastResultAlreadyHad,
    YTMULastResultSkipped
};

static UIImage *ytmuResultChipImage(YTMULastResult kind, NSString *title) {
    NSString *label;
    UIColor *color;
    switch (kind) {
        case YTMULastResultSaved:
            label = @"\u2713 Saved";
            color = [UIColor colorWithRed:0.13 green:0.55 blue:0.27 alpha:1.0];
            break;
        case YTMULastResultAlreadyHad:
            label = @"\u2713 Already had";
            color = [UIColor colorWithRed:0.33 green:0.40 blue:0.50 alpha:1.0];
            break;
        default:
            label = @"\u2715 Skipped";
            color = [UIColor colorWithRed:0.80 green:0.20 blue:0.20 alpha:1.0];
            break;
    }
    NSString *text = title.length > 0 ? [NSString stringWithFormat:@"%@ \u00B7 %@", label, title] : label;

    UIFont *font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attributes = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: [UIColor whiteColor], NSParagraphStyleAttributeName: paragraph };

    CGSize textSize = [text sizeWithAttributes:attributes];
    CGFloat textWidth = MIN(ceil(textSize.width), 210);
    CGFloat textHeight = ceil(font.lineHeight);
    CGSize size = CGSizeMake(textWidth + 20, textHeight + 8);

    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        UIBezierPath *capsule = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height) cornerRadius:size.height / 2];
        [color setFill];
        [capsule fill];
        [text drawWithRect:CGRectMake(10, 4, textWidth, textHeight) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine attributes:attributes context:nil];
    }];
}

#pragma mark - Single song destination (MaxMusic / Share / Files)

// videoId -> @{@"files": BOOL, @"keep": BOOL}. Main thread only.
static NSMutableDictionary<NSString *, NSDictionary *> *ytmuPendingExports = nil;

static UIViewController *ytmuTopController(void) {
    UIViewController *top = ytmuActiveWindow().rootViewController;
    while (top.presentedViewController != nil && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}

// Called when a one-song download finishes.
static void ytmuExportIfRequested(NSString *videoId, BOOL ok) {
    NSDictionary *request = videoId ? ytmuPendingExports[videoId] : nil;
    if (request == nil) return;
    [ytmuPendingExports removeObjectForKey:videoId];
    if (!ok) return;

    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *fileName = [YTMDownloadMetadata fileNameForVideoId:videoId];
    if (fileName.length == 0) return;
    NSURL *documentsURL = [[manager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *folderURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];
    NSURL *source = [folderURL URLByAppendingPathComponent:fileName];
    NSURL *exportFolder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"MaxMusicExport-" stringByAppendingString:NSUUID.UUID.UUIDString]] isDirectory:YES];
    [manager createDirectoryAtURL:exportFolder withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *target = [exportFolder URLByAppendingPathComponent:fileName];

    if ([request[@"keep"] boolValue]) {
        // The song was already in the library: export a copy and leave it there.
        if (![manager copyItemAtURL:source toURL:target error:nil]) return;
    } else {
        // Only shared / saved to Files: it does not stay among the MaxMusic downloads.
        if (![manager moveItemAtURL:source toURL:target error:nil]) return;
        NSString *cover = [[fileName stringByDeletingPathExtension] stringByAppendingString:@".png"];
        [manager removeItemAtURL:[folderURL URLByAppendingPathComponent:cover] error:nil];
        [YTMDownloadMetadata removeMetadataForFileName:fileName];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];
    }

    UIViewController *presenter = ytmuTopController();
    if ([request[@"files"] boolValue]) {
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc] initWithURL:target inMode:UIDocumentPickerModeExportToService];
        [presenter presentViewController:picker animated:YES completion:nil];
    } else {
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[target]
                                                                            applicationActivities:nil];
        share.popoverPresentationController.sourceView = presenter.view;
        share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(presenter.view.bounds),
                                                                    CGRectGetMidY(presenter.view.bounds), 1, 1);
        [presenter presentViewController:share animated:YES completion:nil];
    }
}

static void ytmuAskDestinationAndEnqueue(YTMUTrack *track) {
    void (^start)(NSNumber *) = ^(NSNumber *toFiles) {
        if (ytmuPendingExports == nil) ytmuPendingExports = [NSMutableDictionary dictionary];
        if (toFiles == nil) {
            [ytmuPendingExports removeObjectForKey:track.videoId];
        } else {
            NSString *existing = [YTMDownloadMetadata fileNameForVideoId:track.videoId];
            NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
            NSString *path = [[documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"]
                URLByAppendingPathComponent:existing ?: @""].path;
            BOOL keep = existing.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:path];
            ytmuPendingExports[track.videoId] = @{@"files": toFiles, @"keep": @(keep)};
        }
        [[YTMUDownloadQueue shared] enqueueTracks:@[track] playlistName:nil partial:NO];
    };

    UIAlertController *chooser = [UIAlertController alertControllerWithTitle:LOC(@"MM_SAVE_TITLE")
        message:track.title preferredStyle:UIAlertControllerStyleAlert];
    [chooser addAction:[UIAlertAction actionWithTitle:LOC(@"MM_SAVE_MAXMUSIC") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { start(nil); }]];
    [chooser addAction:[UIAlertAction actionWithTitle:LOC(@"MM_SAVE_SHARE") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { start(@NO); }]];
    [chooser addAction:[UIAlertAction actionWithTitle:LOC(@"MM_SAVE_FILES") style:UIAlertActionStyleDefault
        handler:^(UIAlertAction *action) { start(@YES); }]];
    [chooser addAction:[UIAlertAction actionWithTitle:LOC(@"MM_CANCEL") style:UIAlertActionStyleCancel handler:nil]];

    // The YouTube action sheet may still be closing.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [ytmuTopController() presentViewController:chooser animated:YES completion:nil];
    });
}

@implementation YTMUDownloadQueue {
    NSOperationQueue *_queue;
}

+ (instancetype)shared {
    static YTMUDownloadQueue *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [YTMUDownloadQueue new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _queue = [NSOperationQueue new];
        _queue.name = @"ytmu.downloads";
        // FFmpeg's progress reporting is global, so one download at a time.
        // Lookups for upcoming tracks still run in parallel (see prefetch).
        _queue.maxConcurrentOperationCount = 1;
    }
    return self;
}

- (void)enqueueTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial {
    NSArray<YTMUTrack *> *batch = [tracks copy];
    if (batch.count == 0) return;

    if (_queue.operationCount > 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MBProgressHUD *toast = [MBProgressHUD showHUDAddedTo:[UIApplication sharedApplication].keyWindow animated:YES];
            toast.mode = MBProgressHUDModeText;
            toast.label.text = @"Added to downloads";
            toast.detailsLabel.text = @"It will start when the current download finishes.";
            [toast hideAnimated:YES afterDelay:2.0];
        });
    }

    [_queue addOperationWithBlock:^{
        [self runBatch:batch playlistName:playlistName partial:partial];
    }];
}

#pragma mark Progress UI

- (void)showHUDForTotal:(NSUInteger)total {
    self.hud = [MBProgressHUD showHUDAddedTo:[UIApplication sharedApplication].keyWindow animated:YES];
    self.hud.mode = MBProgressHUDModeAnnularDeterminate;
    self.hud.label.text = total == 1 ? LOC(@"DOWNLOADING") : [NSString stringWithFormat:@"Downloading 1/%lu", (unsigned long)total];
    self.hud.label.numberOfLines = 2;
    self.hud.detailsLabel.numberOfLines = 3;
    self.hudTrackName = nil;
    self.hudLastChip = nil;
    [self.hud.button setTitle:LOC(@"CANCEL") forState:UIControlStateNormal];
    [self.hud.button addTarget:self action:@selector(cancelTapped:) forControlEvents:UIControlEventTouchUpInside];
}

- (void)updateHUDForTrack:(YTMUTrack *)track index:(NSUInteger)index total:(NSUInteger)total {
    NSString *name = track.title.length > 0 ? track.title : [NSString stringWithFormat:@"Track %lu", (unsigned long)(index + 1)];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.banner) {   // playlist downloads
            if (self.cancelRequested) return;
            [self.banner setProgress:(float)index / (float)MAX(total, 1) animated:YES];
            self.banner.title = [NSString stringWithFormat:@"Downloading %lu of %lu", (unsigned long)(index + 1), (unsigned long)total];
            self.banner.countText = [NSString stringWithFormat:@"%lu/%lu", (unsigned long)(index + 1), (unsigned long)total];
            self.banner.trackName = name;
            return;
        }
        if (!self.hud || self.cancelRequested) return;
        self.hud.progress = (float)index / (float)MAX(total, 1);
        if (total > 1) self.hud.label.text = [NSString stringWithFormat:@"Downloading %lu/%lu", (unsigned long)(index + 1), (unsigned long)total];
        self.hudTrackName = name;
        [self refreshHUDDetails];
    });
}

// Once the stream lookup knows the real title (Liked Music rows don't
// carry one), show it instead of "Track N".
- (void)updateHUDTrackName:(NSString *)name {
    if (name.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.banner) {
            if (!self.cancelRequested) self.banner.trackName = name;
            return;
        }
        if (!self.hud || self.cancelRequested) return;
        self.hudTrackName = name;
        [self refreshHUDDetails];
    });
}

- (void)showLastResult:(YTMULastResult)kind title:(NSString *)title {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.banner) {
            if (self.cancelRequested) return;
            YTMUBannerResult result = kind == YTMULastResultSaved ? YTMUBannerResultSaved : (kind == YTMULastResultAlreadyHad ? YTMUBannerResultAlreadyHad : YTMUBannerResultSkipped);
            [self.banner showResult:result title:title];
            return;
        }
        if (!self.hud || self.cancelRequested) return;
        self.hudLastChip = ytmuResultChipImage(kind, title);
        [self refreshHUDDetails];
    });
}

// Details line: current track name, then the chip for the previous track.
- (void)refreshHUDDetails {
    UILabel *details = self.hud.detailsLabel;
    if (!details) return;
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.alignment = NSTextAlignmentCenter;
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    paragraph.paragraphSpacing = 6;

    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:self.hudTrackName ?: @"" attributes:@{
        NSFontAttributeName: details.font ?: [UIFont boldSystemFontOfSize:12],
        NSForegroundColorAttributeName: details.textColor ?: [UIColor labelColor],
        NSParagraphStyleAttributeName: paragraph
    }];
    if (self.hudLastChip) {
        NSTextAttachment *attachment = [NSTextAttachment new];
        attachment.image = self.hudLastChip;
        attachment.bounds = CGRectMake(0, -4, self.hudLastChip.size.width, self.hudLastChip.size.height);
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:@{ NSParagraphStyleAttributeName: paragraph }]];
        NSMutableAttributedString *chip = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
        [chip addAttribute:NSParagraphStyleAttributeName value:paragraph range:NSMakeRange(0, chip.length)];
        [text appendAttributedString:chip];
    }
    details.attributedText = text;
}

- (void)statisticsCallback:(Statistics *)statistics {
    int milliseconds = [statistics getTime];
    NSInteger duration = self.currentDuration;
    if (milliseconds <= 0 || duration <= 0) return;
    double fraction = MIN(1.0, (milliseconds / 1000.0) / (double)duration);
    NSUInteger index = self.batchIndex;
    NSUInteger total = MAX(self.batchCount, (NSUInteger)1);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.banner) {
            if (!self.cancelRequested) [self.banner setProgress:(float)((index + fraction) / (double)total) animated:NO];
            return;
        }
        if (!self.hud || self.cancelRequested) return;
        self.hud.progress = (float)((index + fraction) / (double)total);
    });
}

- (void)cancelTapped:(UIButton *)sender {
    self.cancelRequested = YES;
    self.hud.label.text = @"Cancelling...";
    self.hud.detailsLabel.text = nil;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [MobileFFmpeg cancel];
    });
}

#pragma mark Download notification banner

// All audio downloads use the top notification. Main thread.
- (void)showBannerForTotal:(NSUInteger)total {
    [self.banner dismiss];
    self.banner = [YTMUDownloadBanner presentInWindow:ytmuActiveWindow()];
    if (!self.banner) {
        [self showHUDForTotal:total];
        return;
    }
    self.banner.title = [NSString stringWithFormat:@"Downloading 1 of %lu", (unsigned long)total];
    self.banner.countText = [NSString stringWithFormat:@"1/%lu", (unsigned long)total];
    self.banner.trackName = @"Starting\u2026";
    __weak typeof(self) weakSelf = self;
    self.banner.cancelHandler = ^{
        weakSelf.cancelRequested = YES;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            [MobileFFmpeg cancel];
        });
    };
}

- (void)showOneShotResult:(YTMUBannerResult)result title:(NSString *)title detail:(NSString *)detail {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self showOneShotResult:result title:title detail:detail]; });
        return;
    }
    YTMUDownloadBanner *banner = [YTMUDownloadBanner presentInWindow:ytmuActiveWindow()];
    [banner showCompletionWithResult:result title:title detail:detail];
}

- (void)finishProgressWithResult:(YTMUBannerResult)result title:(NSString *)title detail:(NSString *)detail {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self finishProgressWithResult:result title:title detail:detail]; });
        return;
    }
    [self.hud hideAnimated:YES];
    self.hud = nil;
    if (!self.banner) {
        [self showOneShotResult:result title:title detail:detail];
        return;
    }
    [self.banner showCompletionWithResult:result title:title detail:detail];
}

// Main thread.
- (void)setProgressTitle:(NSString *)title {
    if (self.cancelRequested) return;
    if (self.banner) self.banner.title = title;
    else if (self.hud) self.hud.label.text = title;
}

// Main thread.
- (void)hideProgressUI {
    [self.banner dismiss];
    self.banner = nil;
    [self.hud hideAnimated:YES];
    self.hud = nil;
}

#pragma mark Batch

- (void)runBatch:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial {
    NSUInteger total = tracks.count;
    self.cancelRequested = NO;
    self.batchCount = total;
    self.batchIndex = 0;

    YTMU_PLAYLIST_LOG(@"==== Download queue: %lu track(s)%@", (unsigned long)total, playlistName.length ? [NSString stringWithFormat:@" into '%@'", playlistName] : @"");

    dispatch_sync(dispatch_get_main_queue(), ^{
        [self showBannerForTotal:total];
        if (playlistName.length > 0) [YTMDownloadMetadata createPlaylistNamed:playlistName];
    });

    YTMUStreamResolver *resolver = [YTMUStreamResolver shared];
    NSUInteger okCount = 0, failCount = 0, appStreams = 0, consecutiveFails = 0;
    NSString *lastError = nil, *stopReason = nil;
    BOOL cancelled = NO;

    for (NSUInteger i = 0; i < total; i++) {
        if (self.cancelRequested) { cancelled = YES; break; }
        YTMUTrack *track = tracks[i];
        self.batchIndex = i;

        // Look ahead: resolve the next tracks while this one downloads.
        NSMutableArray<NSString *> *upcoming = [NSMutableArray array];
        for (NSUInteger j = i + 1; j < total && j <= i + YTMU_PREFETCH_AHEAD; j++) {
            [upcoming addObject:tracks[j].videoId];
        }
        [resolver prefetchVideoIds:upcoming];

        [self updateHUDForTrack:track index:i total:total];

        // Already downloaded (e.g. re-running a playlist after some tracks
        // failed): just add it to the playlist.
        __block BOOL alreadyHave = NO;
        __block NSString *existingName = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{
            NSString *existing = [YTMDownloadMetadata fileNameForVideoId:track.videoId];
            if (existing.length == 0) return;
            existingName = [existing stringByDeletingPathExtension];
            NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
            NSString *path = [[documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"] URLByAppendingPathComponent:existing].path;
            if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return;
            alreadyHave = YES;
            if (playlistName.length > 0) [YTMDownloadMetadata addTrack:existing toPlaylist:playlistName];
        });
        if (alreadyHave && playlistName.length > 0) {
            YTMU_PLAYLIST_LOG(@"[%lu/%lu] %@: already downloaded, added to playlist", (unsigned long)(i + 1), (unsigned long)total, track.videoId);
            okCount++;
            [self showLastResult:YTMULastResultAlreadyHad title:track.title ?: existingName];
            continue;
        }

        // Try each source in turn: the app's own stream if it has one, then
        // each lookup method. A source whose link is refused isn't used again
        // for this track.
        NSString *error = nil;
        YTMUDownloadResult result = YTMUDownloadResultFailed;
        NSMutableSet<NSString *> *refusedSources = [NSMutableSet set];
        NSString *displayTitle = track.title;
        BOOL usedOwnLookup = NO;
        for (int attempt = 0; attempt < 4; attempt++) {
            error = nil;
            YTMUStreamInfo *info = [resolver resolveVideoId:track.videoId excluding:refusedSources error:&error];
            if (!info) { result = YTMUDownloadResultFailed; break; }
            if (displayTitle.length == 0 && info.title.length > 0) {
                displayTitle = info.title;
                [self updateHUDTrackName:displayTitle];
            }
            if (attempt == 0 && [info.source isEqualToString:@"app"]) appStreams++;
            if (![info.source isEqualToString:@"app"]) usedOwnLookup = YES;

            YTMU_PLAYLIST_LOG(@"[%lu/%lu] %@ '%@': stream from %@", (unsigned long)(i + 1), (unsigned long)total, track.videoId, track.title ?: info.title ?: @"?", info.source);
            result = [self downloadTrack:track info:info playlistName:playlistName error:&error];

            if (result == YTMUDownloadResultOK) {
                ytmuReportClientDownload(info.source, YES);
                break;
            }
            if (result != YTMUDownloadResultStreamExpired) break;

            ytmuReportClientDownload(info.source, NO);
            [refusedSources addObject:info.source ?: @"?"];
            [resolver invalidateVideoId:track.videoId];
            YTMU_PLAYLIST_LOG(@"  %@: %@ link refused, trying another source", track.videoId, info.source);
        }

        if (result == YTMUDownloadResultOK) {
            okCount++;
            consecutiveFails = 0;
            [self showLastResult:YTMULastResultSaved title:displayTitle];
        } else if (result == YTMUDownloadResultCancelled || self.cancelRequested) {
            cancelled = YES;
            break;
        } else {
            failCount++;
            consecutiveFails++;
            lastError = error ?: @"Unknown error";
            YTMU_PLAYLIST_LOG(@"  %@ failed: %@", track.videoId, lastError);
            [self showLastResult:YTMULastResultSkipped title:displayTitle];
            if (consecutiveFails >= 5) {
                stopReason = @"Stopped after 5 failed songs in a row, so YouTube doesn't start blocking requests.";
                YTMU_PLAYLIST_LOG(@"  %@", stopReason);
                break;
            }
        }
        // Space out our own lookups so they don't arrive in a burst.
        if (usedOwnLookup && i + 1 < total) [NSThread sleepForTimeInterval:ytmuRandomBetween(1.0, 2.0)];
    }

    YTMU_PLAYLIST_LOG(@"==== Done: %lu ok, %lu failed, %lu of them from the app's own stream, cancelled=%@, partial=%@",
        (unsigned long)okCount, (unsigned long)failCount, (unsigned long)appStreams, cancelled ? @"yes" : @"no", partial ? @"yes" : @"no");

    BOOL single = (total == 1 && playlistName.length == 0);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (single) ytmuExportIfRequested(tracks.firstObject.videoId, okCount == 1 && !cancelled);
        [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];
        YTMUBannerResult bannerResult = (cancelled || failCount > 0) ? YTMUBannerResultSkipped : YTMUBannerResultSaved;
        NSString *title = nil;
        NSString *detail = nil;
        if (cancelled) {
            title = @"Download paused";
            detail = [NSString stringWithFormat:@"Saved %lu of %lu songs.", (unsigned long)okCount, (unsigned long)total];
        } else if (single) {
            if (okCount == 1) {
                title = @"Song downloaded";
                detail = tracks.firstObject.title.length > 0 ? tracks.firstObject.title : @"Saved to Downloads";
            } else {
                title = @"Download failed";
                detail = lastError ?: @"See playlist_log.txt for details.";
            }
        } else {
            title = stopReason ? @"Download stopped" : (failCount ? @"Playlist downloaded with skips" : @"Playlist downloaded");
            detail = [NSString stringWithFormat:@"%lu saved · %lu failed · %@%@", (unsigned long)okCount, (unsigned long)failCount,
                playlistName ?: @"Downloads", partial ? @" · list may be incomplete" : @""];
            if (stopReason) detail = [detail stringByAppendingFormat:@" · %@", stopReason];
        }
        [self finishProgressWithResult:bannerResult title:title detail:detail];
    });
}

#pragma mark Play-through (playlists)

// YouTube no longer gives working links to requests made outside the app,
// so playlists are downloaded by letting the app play them: each song's
// stream comes from the app's own signed-in player, gets saved, and the
// player skips to the next one. Songs go in random bursts of 3-7 with a
// short random pause (0.1-5s) in between.

- (NSString *)currentPlayingVideoId {
    __block NSString *videoId = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{ videoId = getContentVideoIDFromHierarchy(nil); });
    return videoId;
}

// Sleeps in small steps so Cancel stays responsive. With a countdown format
// ("Pausing %lds"), the HUD title counts down. Returns NO if cancelled.
- (BOOL)waitSeconds:(double)seconds countdown:(NSString *)format {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([end timeIntervalSinceNow] > 0) {
        if (self.cancelRequested) return NO;
        if (format) {
            long remaining = (long)ceil([end timeIntervalSinceNow]);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.banner && !self.cancelRequested) self.banner.title = [NSString stringWithFormat:format, remaining];
                else if (self.hud && !self.cancelRequested) self.hud.label.text = [NSString stringWithFormat:format, remaining];
            });
        }
        [NSThread sleepForTimeInterval:MIN(0.5, MAX(0.05, [end timeIntervalSinceNow]))];
    }
    return !self.cancelRequested;
}

// Waits until the player is on a song other than `previous`.
- (NSString *)waitForTrackOtherThan:(NSString *)previous timeout:(double)timeout {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([end timeIntervalSinceNow] > 0 && !self.cancelRequested) {
        NSString *current = [self currentPlayingVideoId];
        if (current.length > 0 && ![current isEqualToString:previous]) return current;
        [NSThread sleepForTimeInterval:0.15];
    }
    return nil;
}

// The app's own stream for the song that's playing.
- (YTMUStreamInfo *)waitForAppStreamForVideoId:(NSString *)videoId timeout:(double)timeout {
    YTMUStreamResolver *resolver = [YTMUStreamResolver shared];
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([end timeIntervalSinceNow] > 0 && !self.cancelRequested) {
        YTMUStreamInfo *cached = [resolver freshCachedInfoForVideoId:videoId];
        if ([cached.source isEqualToString:@"app"]) return cached;

        __block YTMUStreamInfo *live = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{
            id response = findActivePlayerResponse(nil);
            id playerData = [response respondsToSelector:@selector(playerData)] ? callObjectSelector(response, @selector(playerData)) : response;
            YTMUStreamInfo *info = ytmuStreamInfoFromPlayerData(playerData);
            if ([info.videoId isEqualToString:videoId] && [info hasStream]) {
                if (info.durationSeconds <= 0) info.durationSeconds = (NSInteger)round(getTotalMediaTimeFromHierarchy(nil));
                live = info;
            }
        });
        if (live) {
            [resolver recordStreamInfo:live];
            return live;
        }
        [NSThread sleepForTimeInterval:0.2];
    }
    return nil;
}

// Skips unless the player already moved on by itself (e.g. the song ended
// during a pause), so no song is skipped without being saved.
- (void)skipIfStillOn:(NSString *)videoId {
    NSString *current = [self currentPlayingVideoId];
    if (current.length > 0 && ![current isEqualToString:videoId]) return;
    __block NSString *how = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{ how = ytmuSkipToNextTrack(); });
    if (!how) YTMU_PLAYLIST_LOG(@"  play-through: no way to skip found");
}

- (void)startPlayThroughForTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self startPlayThroughForTracks:tracks playlistName:playlistName partial:partial]; });
        return;
    }
    if (playlistName.length == 0) playlistName = @"Downloaded Playlist";
    [YTMDownloadMetadata createPlaylistNamed:playlistName];

    // Songs already on the phone just join the playlist.
    NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *folderURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];
    NSMutableArray<YTMUTrack *> *pending = [NSMutableArray array];
    NSMutableSet<NSString *> *allIds = [NSMutableSet set];
    NSUInteger alreadyHad = 0;
    for (YTMUTrack *track in tracks) {
        if ([allIds containsObject:track.videoId]) continue;
        [allIds addObject:track.videoId];
        NSString *existing = [YTMDownloadMetadata fileNameForVideoId:track.videoId];
        if (existing.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:[folderURL URLByAppendingPathComponent:existing].path]) {
            [YTMDownloadMetadata addTrack:existing toPlaylist:playlistName];
            alreadyHad++;
        } else {
            [pending addObject:track];
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];
    YTMU_PLAYLIST_LOG(@"Play-through '%@': %lu songs, %lu already downloaded, %lu to go", playlistName, (unsigned long)allIds.count, (unsigned long)alreadyHad, (unsigned long)pending.count);

    if (pending.count == 0) {
        [self showOneShotResult:YTMUBannerResultAlreadyHad title:@"Playlist already saved"
                         detail:[NSString stringWithFormat:@"All %lu songs are in %@.", (unsigned long)allIds.count, playlistName]];
        return;
    }

    // About 3s to save + ~0.5s gap per song, plus a short pause every few songs.
    NSUInteger minutes = MAX((NSUInteger)1, (NSUInteger)ceil(pending.count * 4.0 / 60.0));
    NSString *estimate = minutes >= 60 ? [NSString stringWithFormat:@"about %.1f hours", minutes / 60.0] : [NSString stringWithFormat:@"about %lu min", (unsigned long)minutes];
    NSString *howItWorks = [NSString stringWithFormat:@"%lu songs to download (%@). MaxMusic plays the playlist and skips through it, saving each song as it plays, in small bursts with short pauses so YouTube doesn't block it. Keep the app open; music will play.", (unsigned long)pending.count, estimate];

    NSString *current = getContentVideoIDFromHierarchy(nil);
    if (current.length == 0 || ![allIds containsObject:current]) {
        YTAlertView *alert = [NSClassFromString(@"YTAlertView") infoDialog];
        alert.title = @"Start the Playlist First";
        alert.subtitle = [NSString stringWithFormat:@"Press Play on '%@' (shuffle off works best), then tap Download again.\n\n%@", playlistName, howItWorks];
        [alert show];
        return;
    }

    NSArray<YTMUTrack *> *batch = [pending copy];
    YTAlertView *confirm = [NSClassFromString(@"YTAlertView") confirmationDialogWithAction:^{
        [self->_queue addOperationWithBlock:^{
            [self runPlayThrough:batch playlistName:playlistName allIds:allIds alreadyHad:alreadyHad partial:partial];
        }];
    } actionTitle:@"Start"];
    confirm.title = @"Download by Playing Through";
    confirm.subtitle = howItWorks;
    [confirm show];
}

- (void)runPlayThrough:(NSArray<YTMUTrack *> *)pending playlistName:(NSString *)playlistName allIds:(NSSet<NSString *> *)allIds alreadyHad:(NSUInteger)alreadyHad partial:(BOOL)partial {
    NSUInteger total = pending.count;
    NSMutableDictionary<NSString *, YTMUTrack *> *byId = [NSMutableDictionary dictionary];
    for (YTMUTrack *track in pending) byId[track.videoId] = track;
    NSMutableSet<NSString *> *remaining = [NSMutableSet setWithArray:byId.allKeys];

    self.cancelRequested = NO;
    self.batchCount = total;
    self.batchIndex = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{ [self showBannerForTotal:total]; });
    gYTMUPlayThroughActive = YES;   // Offline Fallback stays out of the way
    YTMU_PLAYLIST_LOG(@"==== Play-through: %lu song(s) into '%@'", (unsigned long)total, playlistName);

    NSUInteger okCount = 0, failCount = 0, processed = 0;
    NSUInteger consecutiveFails = 0, outsidePlaylistStreak = 0, stuckCount = 0;
    NSUInteger burstSize = 3 + arc4random_uniform(5), inBurst = 0;   // 3-7
    NSCountedSet<NSString *> *timesSeen = [NSCountedSet set];
    NSString *previous = nil, *stopReason = nil, *lastError = nil;
    NSUInteger instantSkips = 0;

    while (remaining.count > 0 && !self.cancelRequested) {
        // 1. The song that's playing now.
        NSString *current = [self waitForTrackOtherThan:previous timeout:15];
        if (self.cancelRequested) break;
        if (!current) {
            if (++stuckCount >= 3) { stopReason = @"The player stopped moving to the next song. Make sure music is playing, then try again."; break; }
            YTMU_PLAYLIST_LOG(@"  play-through: still on the same song, skipping again");
            [self skipIfStillOn:previous];
            continue;
        }
        stuckCount = 0;
        previous = current;
        [timesSeen addObject:current];
        if ([timesSeen countForObject:current] > 2) { stopReason = @"The queue started repeating."; break; }

        YTMUTrack *track = byId[current];
        if (!track || ![remaining containsObject:current]) {
            // Nothing to save here (already downloaded, or not in this
            // playlist): skip right away, no waiting and no pacing.
            if (![allIds containsObject:current]) {
                YTMU_PLAYLIST_LOG(@"  play-through: %@ isn't in this playlist", current);
                if (++outsidePlaylistStreak >= 8) { stopReason = @"The queue moved past this playlist."; break; }
            } else {
                instantSkips++;
                [self updateHUDTrackName:@"Skipping songs you already have\u2026"];
            }
            [self skipIfStillOn:current];
            continue;
        }
        outsidePlaylistStreak = 0;

        // 2. Save it from the app's own stream.
        self.batchIndex = processed;
        [self updateHUDForTrack:track index:processed total:total];
        NSString *error = nil;
        YTMUDownloadResult result = YTMUDownloadResultFailed;
        YTMUStreamInfo *info = [self waitForAppStreamForVideoId:current timeout:10];
        NSString *displayTitle = track.title ?: info.title;
        if (displayTitle.length > 0) [self updateHUDTrackName:displayTitle];

        if (!info) {
            error = @"The app didn't load a stream for this song";
        } else {
            YTMU_PLAYLIST_LOG(@"[%lu/%lu] %@ '%@': stream from app (play-through)", (unsigned long)(processed + 1), (unsigned long)total, current, displayTitle ?: @"?");
            result = [self downloadTrack:track info:info playlistName:playlistName error:&error];
        }
        if (result == YTMUDownloadResultCancelled || self.cancelRequested) break;

        [remaining removeObject:current];
        processed++;
        if (result == YTMUDownloadResultOK) {
            okCount++;
            consecutiveFails = 0;
            [self showLastResult:YTMULastResultSaved title:displayTitle];
        } else {
            failCount++;
            consecutiveFails++;
            lastError = error ?: @"Unknown error";
            YTMU_PLAYLIST_LOG(@"  %@ failed: %@", current, lastError);
            [self showLastResult:YTMULastResultSkipped title:displayTitle];
            if (consecutiveFails >= 3) { stopReason = [NSString stringWithFormat:@"Stopped after 3 failed songs in a row (%@).", lastError]; break; }
        }
        if (remaining.count == 0) break;

        // 3. Pace it like a person: short gap, or a longer pause after a burst.
        if (++inBurst >= burstSize) {
            double pause = ytmuRandomBetween(0.1, 5.0);
            YTMU_PLAYLIST_LOG(@"  play-through: pausing %.1fs after %lu songs", pause, (unsigned long)inBurst);
            if (![self waitSeconds:pause countdown:@"Pausing \u00B7 %lds"]) break;
            inBurst = 0;
            burstSize = 3 + arc4random_uniform(5);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setProgressTitle:[NSString stringWithFormat:@"Downloading %lu of %lu", (unsigned long)MIN(processed + 1, total), (unsigned long)total]];
            });
        } else if (![self waitSeconds:ytmuRandomBetween(0.1, 1.0) countdown:nil]) {
            break;
        }
        [self skipIfStillOn:current];
    }

    gYTMUPlayThroughActive = NO;
    BOOL cancelled = self.cancelRequested;
    NSUInteger notReached = remaining.count;
    YTMU_PLAYLIST_LOG(@"==== Play-through done: %lu saved, %lu failed, %lu not reached, %lu already-saved songs skipped instantly, cancelled=%@, reason=%@",
        (unsigned long)okCount, (unsigned long)failCount, (unsigned long)notReached, (unsigned long)instantSkips, cancelled ? @"yes" : @"no", stopReason ?: @"finished");

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];

        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        [lines addObject:[NSString stringWithFormat:@"Saved %lu songs to '%@'.", (unsigned long)okCount, playlistName]];
        if (alreadyHad > 0) [lines addObject:[NSString stringWithFormat:@"%lu were already downloaded.", (unsigned long)alreadyHad]];
        if (failCount > 0) [lines addObject:[NSString stringWithFormat:@"%lu skipped after errors.", (unsigned long)failCount]];
        if (notReached > 0 && !cancelled) [lines addObject:[NSString stringWithFormat:@"%lu not reached; tap Download again to continue.", (unsigned long)notReached]];
        if (stopReason) [lines addObject:stopReason];
        if (partial) [lines addObject:@"The end of the list may not have loaded, so some songs could be missing."];

        YTMUBannerResult result = (cancelled || stopReason.length > 0 || failCount > 0 || notReached > 0) ? YTMUBannerResultSkipped : YTMUBannerResultSaved;
        NSString *title = cancelled ? @"Download paused" : (stopReason ? @"Download stopped" : (failCount ? @"Playlist downloaded with skips" : @"Playlist downloaded"));
        [self finishProgressWithResult:result title:title detail:[lines componentsJoinedByString:@" "]];
    });
}

#pragma mark Native prefetch (playlists)

// Playlists without playing them. For each song, the app's own prefetch
// service (the one that loads the next song in the queue ahead of time)
// fetches the player response; the app builds and signs that request
// itself. The song is then saved from that response's stream with the same
// downloadTrack: used everywhere else. One song at a time, paced like
// play-through. Nothing is played and the queue isn't touched.
//
// When the app can't do this (service not found, switched off by its
// config, or responses without a downloadable stream), the run stops and
// offers play-through instead. No other lookup method is tried.

typedef NS_ENUM(NSInteger, YTMUNativeOutcome) {
    YTMUNativeOutcomeStream,        // got a downloadable stream
    YTMUNativeOutcomeNoStream,      // the app answered, but without a stream for this song
    YTMUNativeOutcomeRetryable,     // request failed or timed out
    YTMUNativeOutcomeUnavailable,   // prefetching isn't possible right now; stop the run
    YTMUNativeOutcomeCancelled
};

// "status=0, reason='...', streamingData=no" for the log.
static NSString *ytmuPlayabilitySummary(id playerData) {
    id playability = callObjectSelector(playerData, NSSelectorFromString(@"playabilityStatus"));
    id streamingData = callObjectSelector(playerData, NSSelectorFromString(@"streamingData"));
    NSString *reason = ytmuStringOrNil(callObjectSelector(playability, NSSelectorFromString(@"reason")));
    return [NSString stringWithFormat:@"playability status=%lld%@, streamingData=%@",
        playability ? callIntegerSelector(playability, NSSelectorFromString(@"status")) : -1LL,
        reason ? [NSString stringWithFormat:@" reason='%@'", reason] : @"",
        streamingData ? @"yes" : @"no"];
}

// The stream for one song via the app's prefetch service. Unless `fresh`,
// a stream the app already loaded by itself (e.g. the song was just played)
// is reused.
- (YTMUStreamInfo *)nativeStreamForTrack:(YTMUTrack *)track fresh:(BOOL)fresh outcome:(YTMUNativeOutcome *)outOutcome detail:(NSString **)outDetail {
    if (!fresh) {
        YTMUStreamInfo *cached = [[YTMUStreamResolver shared] freshCachedInfoForVideoId:track.videoId];
        if ([cached.source isEqualToString:@"app"] && [cached hasStream]) {
            *outOutcome = YTMUNativeOutcomeStream;
            *outDetail = @"already loaded by the app";
            return cached;
        }
    }

    YTMUNativePrefetchStatus status = YTMUNativePrefetchStatusUnavailable;
    NSString *detail = nil;
    id response = [[YTMUNativePrefetcher shared] playerResponseForVideoId:track.videoId
                                                                   timeout:YTMU_NATIVE_PREFETCH_TIMEOUT
                                                                 cancelled:^BOOL { return self.cancelRequested; }
                                                                    status:&status
                                                                    detail:&detail];
    if (!response) {
        switch (status) {
            case YTMUNativePrefetchStatusCancelled: *outOutcome = YTMUNativeOutcomeCancelled; break;
            case YTMUNativePrefetchStatusFailed:
            case YTMUNativePrefetchStatusTimedOut: *outOutcome = YTMUNativeOutcomeRetryable; break;
            default: *outOutcome = YTMUNativeOutcomeUnavailable; break;
        }
        *outDetail = [NSString stringWithFormat:@"%@: %@", YTMUNativePrefetchStatusName(status), detail ?: @"?"];
        return nil;
    }

    // Read the response the same way as the player's (YTIPlayerResponse).
    __block YTMUStreamInfo *info = nil;
    __block NSString *summary = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        id playerData = [response respondsToSelector:@selector(playerData)] ? callObjectSelector(response, @selector(playerData)) : response;
        info = ytmuStreamInfoFromPlayerData(playerData);
        summary = ytmuPlayabilitySummary(playerData);
    });

    if (![info hasStream]) {
        *outOutcome = YTMUNativeOutcomeNoStream;
        *outDetail = [NSString stringWithFormat:@"no downloadable stream in the app's response (%@; %@)", summary, detail];
        return nil;
    }
    if (info.videoId.length > 0 && ![info.videoId isEqualToString:track.videoId]) {
        YTMU_PLAYLIST_LOG(@"  [native] note: asked for %@, response is for %@", track.videoId, info.videoId);
    }
    *outOutcome = YTMUNativeOutcomeStream;
    *outDetail = [NSString stringWithFormat:@"%@; %@", detail, summary];
    return info;
}

- (void)startNativePrefetchForTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self startNativePrefetchForTracks:tracks playlistName:playlistName partial:partial]; });
        return;
    }
    if (playlistName.length == 0) playlistName = @"Downloaded Playlist";

    YTMUNativePrefetcher *prefetcher = [YTMUNativePrefetcher shared];
    YTMU_PLAYLIST_LOG(@"[native] '%@': %lu tracks; %@", playlistName, (unsigned long)tracks.count, [prefetcher diagnostics]);

    NSString *why = nil;
    if (![prefetcher isAvailable:&why]) {
        YTMU_PLAYLIST_LOG(@"[native] unavailable: %@", why);
        [self offerPlayThroughForTracks:tracks playlistName:playlistName partial:partial
                                  title:@"Native Download Unavailable"
                                message:[NSString stringWithFormat:@"YouTube Music can't load songs in the background right now (%@).\n\nDownload by playing through the playlist instead?", why]];
        return;
    }

    [YTMDownloadMetadata createPlaylistNamed:playlistName];

    // Songs already on the phone just join the playlist (same as play-through).
    NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *folderURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];
    NSMutableArray<YTMUTrack *> *pending = [NSMutableArray array];
    NSMutableSet<NSString *> *allIds = [NSMutableSet set];
    NSUInteger alreadyHad = 0;
    for (YTMUTrack *track in tracks) {
        if (track.videoId.length == 0 || [allIds containsObject:track.videoId]) continue;
        [allIds addObject:track.videoId];
        NSString *existing = [YTMDownloadMetadata fileNameForVideoId:track.videoId];
        if (existing.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:[folderURL URLByAppendingPathComponent:existing].path]) {
            [YTMDownloadMetadata addTrack:existing toPlaylist:playlistName];
            alreadyHad++;
        } else {
            [pending addObject:track];
        }
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];
    YTMU_PLAYLIST_LOG(@"[native] '%@': %lu songs, %lu already downloaded, %lu to go", playlistName, (unsigned long)allIds.count, (unsigned long)alreadyHad, (unsigned long)pending.count);

    if (pending.count == 0) {
        [self showOneShotResult:YTMUBannerResultAlreadyHad title:@"Playlist already saved"
                         detail:[NSString stringWithFormat:@"All %lu songs are in %@.", (unsigned long)allIds.count, playlistName]];
        return;
    }

    if (_queue.operationCount > 0) {
        MBProgressHUD *toast = [MBProgressHUD showHUDAddedTo:[UIApplication sharedApplication].keyWindow animated:YES];
        toast.mode = MBProgressHUDModeText;
        toast.label.text = @"Added to downloads";
        toast.detailsLabel.text = @"It will start when the current download finishes.";
        [toast hideAnimated:YES afterDelay:2.0];
    }

    NSArray<YTMUTrack *> *batch = [pending copy];
    NSArray<YTMUTrack *> *everything = [tracks copy];
    [_queue addOperationWithBlock:^{
        [self runNativePrefetch:batch allTracks:everything playlistName:playlistName alreadyHad:alreadyHad partial:partial];
    }];
}

// Offers play-through (the existing playlist downloader) for the whole
// list; it skips songs that are already saved.
- (void)offerPlayThroughForTracks:(NSArray<YTMUTrack *> *)tracks playlistName:(NSString *)playlistName partial:(BOOL)partial title:(NSString *)title message:(NSString *)message {
    YTAlertView *confirm = [NSClassFromString(@"YTAlertView") confirmationDialogWithAction:^{
        [self startPlayThroughForTracks:tracks playlistName:playlistName partial:partial];
    } actionTitle:@"Use Play-Through"];
    confirm.title = title;
    confirm.subtitle = message;
    [confirm show];
}

- (void)runNativePrefetch:(NSArray<YTMUTrack *> *)pending allTracks:(NSArray<YTMUTrack *> *)allTracks playlistName:(NSString *)playlistName alreadyHad:(NSUInteger)alreadyHad partial:(BOOL)partial {
    NSUInteger total = pending.count;
    self.cancelRequested = NO;
    self.batchCount = total;
    self.batchIndex = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{ [self showBannerForTotal:total]; });
    YTMU_PLAYLIST_LOG(@"==== Native prefetch: %lu song(s) into '%@'", (unsigned long)total, playlistName);

    NSUInteger okCount = 0, failCount = 0, noStreamCount = 0, consecutiveFails = 0, processed = 0;
    NSUInteger burstSize = 3 + arc4random_uniform(5), inBurst = 0;   // 3-7, as in play-through
    NSString *stopReason = nil, *lastError = nil;
    BOOL offerFallback = NO;
    NSDate *runStarted = [NSDate date];

    for (NSUInteger i = 0; i < total; i++) {
        if (self.cancelRequested) break;
        YTMUTrack *track = pending[i];
        self.batchIndex = i;
        [self updateHUDForTrack:track index:i total:total];
        NSString *displayTitle = track.title;
        NSString *error = nil;
        YTMUDownloadResult result = YTMUDownloadResultFailed;
        BOOL noStream = NO, stopRun = NO;

        // 1. The player response, from the app's prefetch service. A failed
        // or slow request is retried once.
        YTMUStreamInfo *info = nil;
        for (int attempt = 0; attempt < 2; attempt++) {
            if (attempt > 0 && ![self waitSeconds:ytmuRandomBetween(1.0, 2.0) countdown:nil]) break;
            YTMUNativeOutcome outcome = YTMUNativeOutcomeUnavailable;
            NSString *detail = nil;
            info = [self nativeStreamForTrack:track fresh:(attempt > 0) outcome:&outcome detail:&detail];
            YTMU_PLAYLIST_LOG(@"[%lu/%lu] %@ [native] attempt %d: %@", (unsigned long)(i + 1), (unsigned long)total, track.videoId, attempt + 1, detail ?: @"?");
            if (info || outcome == YTMUNativeOutcomeCancelled) break;
            error = detail;
            if (outcome == YTMUNativeOutcomeNoStream) { noStream = YES; break; }
            if (outcome == YTMUNativeOutcomeUnavailable) { stopRun = YES; break; }
        }
        if (self.cancelRequested) break;
        if (stopRun) {
            stopReason = [NSString stringWithFormat:@"The app stopped loading songs in the background (%@).", error ?: @"unknown"];
            offerFallback = YES;
            break;
        }

        // 2. Save it, exactly as play-through does.
        if (info) {
            if (displayTitle.length == 0 && info.title.length > 0) {
                displayTitle = info.title;
                [self updateHUDTrackName:displayTitle];
            }
            if (info.durationSeconds <= 0 && track.durationSeconds > 0) info.durationSeconds = track.durationSeconds;
            YTMU_PLAYLIST_LOG(@"[%lu/%lu] %@ '%@': stream from app (native prefetch)", (unsigned long)(i + 1), (unsigned long)total, track.videoId, displayTitle ?: @"?");
            result = [self downloadTrack:track info:info playlistName:playlistName error:&error];

            // The link was refused: ask the app for a fresh response, once.
            if (result == YTMUDownloadResultStreamExpired && !self.cancelRequested) {
                YTMU_PLAYLIST_LOG(@"  %@ [native] link refused (%@); asking the app for a fresh response", track.videoId, error ?: @"?");
                [[YTMUStreamResolver shared] invalidateVideoId:track.videoId];
                YTMUNativeOutcome outcome = YTMUNativeOutcomeUnavailable;
                NSString *detail = nil;
                YTMUStreamInfo *fresh = [self nativeStreamForTrack:track fresh:YES outcome:&outcome detail:&detail];
                YTMU_PLAYLIST_LOG(@"  %@ [native] refresh: %@", track.videoId, detail ?: @"?");
                if (fresh) {
                    if (fresh.durationSeconds <= 0 && track.durationSeconds > 0) fresh.durationSeconds = track.durationSeconds;
                    result = [self downloadTrack:track info:fresh playlistName:playlistName error:&error];
                } else if (outcome == YTMUNativeOutcomeNoStream) {
                    noStream = YES;
                    error = detail;
                }
            }
        }

        if (result == YTMUDownloadResultCancelled || self.cancelRequested) break;
        processed++;
        if (result == YTMUDownloadResultOK) {
            okCount++;
            consecutiveFails = 0;
            [self showLastResult:YTMULastResultSaved title:displayTitle];
        } else {
            failCount++;
            consecutiveFails++;
            if (noStream) noStreamCount++;
            lastError = error ?: @"Unknown error";
            YTMU_PLAYLIST_LOG(@"  %@ failed: %@", track.videoId, lastError);
            [self showLastResult:YTMULastResultSkipped title:displayTitle];
            if (consecutiveFails >= 3) {
                stopReason = okCount == 0
                    ? @"The first 3 songs couldn't be downloaded this way."
                    : [NSString stringWithFormat:@"Stopped after 3 failed songs in a row (%@).", lastError];
                offerFallback = YES;
                break;
            }
        }
        if (i + 1 >= total) break;

        // 3. Same pacing as play-through: a short gap, or a longer pause
        // after a burst of 3-7 songs.
        if (++inBurst >= burstSize) {
            double pause = ytmuRandomBetween(0.1, 5.0);
            YTMU_PLAYLIST_LOG(@"  [native] pausing %.1fs after %lu songs", pause, (unsigned long)inBurst);
            if (![self waitSeconds:pause countdown:@"Pausing \u00B7 %lds"]) break;
            inBurst = 0;
            burstSize = 3 + arc4random_uniform(5);
            NSUInteger next = i + 2;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setProgressTitle:[NSString stringWithFormat:@"Downloading %lu of %lu", (unsigned long)MIN(next, total), (unsigned long)total]];
            });
        } else if (![self waitSeconds:ytmuRandomBetween(0.1, 1.0) countdown:nil]) {
            break;
        }
    }

    BOOL cancelled = self.cancelRequested;
    NSUInteger notReached = total - MIN(total, processed);
    YTMU_PLAYLIST_LOG(@"==== Native prefetch done in %.0fs: %lu saved, %lu failed (%lu without a stream), %lu not reached, cancelled=%@, reason=%@",
        -[runStarted timeIntervalSinceNow], (unsigned long)okCount, (unsigned long)failCount, (unsigned long)noStreamCount, (unsigned long)notReached,
        cancelled ? @"yes" : @"no", stopReason ?: @"finished");

    BOOL canFallBack = !cancelled && (offerFallback || failCount > 0);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];

        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        [lines addObject:[NSString stringWithFormat:@"Saved %lu songs to '%@'.", (unsigned long)okCount, playlistName]];
        if (alreadyHad > 0) [lines addObject:[NSString stringWithFormat:@"%lu were already downloaded.", (unsigned long)alreadyHad]];
        if (failCount > 0) [lines addObject:[NSString stringWithFormat:@"%lu skipped after errors.", (unsigned long)failCount]];
        if (notReached > 0 && !cancelled) [lines addObject:[NSString stringWithFormat:@"%lu not reached.", (unsigned long)notReached]];
        if (stopReason) [lines addObject:stopReason];
        if (partial) [lines addObject:@"The end of the list may not have loaded, so some songs could be missing."];

        NSString *title = cancelled ? @"Download Cancelled" : (stopReason ? @"Download Stopped" : @"Playlist Download Complete");
        if (canFallBack) {
            [lines addObject:@"\n\nDownload the rest by playing through the playlist? Songs already saved are skipped."];
            [self hideProgressUI];
            [self offerPlayThroughForTracks:allTracks playlistName:playlistName partial:partial title:title message:[lines componentsJoinedByString:@" "]];
            return;
        }
        YTMUBannerResult result = (cancelled || stopReason.length > 0 || failCount > 0 || notReached > 0) ? YTMUBannerResultSkipped : YTMUBannerResultSaved;
        NSString *bannerTitle = cancelled ? @"Download paused" : (stopReason ? @"Download stopped" : (failCount ? @"Playlist downloaded with skips" : @"Playlist downloaded"));
        [self finishProgressWithResult:result title:bannerTitle detail:[lines componentsJoinedByString:@" "]];
    });
}

#pragma mark One track

- (YTMUDownloadResult)downloadTrack:(YTMUTrack *)track info:(YTMUStreamInfo *)info playlistName:(NSString *)playlistName error:(NSString **)error {
    // 1. Pick the URL FFmpeg will read.
    NSString *mediaURL = nil;
    if (info.hlsManifestURL.length > 0) {
        NSInteger status = 0;
        mediaURL = ytmuAudioURLFromHLSManifest(info.hlsManifestURL, info.userAgent, &status);
        if (!mediaURL && (status == 403 || status == 410)) {
            if (error) *error = [NSString stringWithFormat:@"HLS manifest rejected (HTTP %ld)", (long)status];
            return YTMUDownloadResultStreamExpired;
        }
    }
    if (mediaURL.length == 0) mediaURL = info.directAudioURL;
    if (mediaURL.length == 0) {
        if (error) *error = @"No audio rendition in the stream";
        return YTMUDownloadResultFailed;
    }

    // 2. File names. Playlist metadata wins; the player response fills gaps.
    NSString *title = sanitizeFileNameString(track.title.length ? track.title : (info.title ?: @"Downloaded Track"));
    NSString *artist = sanitizeFileNameString(track.artist.length ? track.artist : (info.author ?: @"YouTube Music"));
    NSString *mediaName = [NSString stringWithFormat:@"%@ - %@", artist, title];
    NSString *fileName = [mediaName stringByAppendingString:@".m4a"];

    NSURL *documentsURL = [[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] lastObject];
    NSURL *folderURL = [documentsURL URLByAppendingPathComponent:@"YTMusicUltimate"];
    [[NSFileManager defaultManager] createDirectoryAtURL:folderURL withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *tempURL = [documentsURL URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.m4a", track.videoId]];
    NSURL *outputURL = [folderURL URLByAppendingPathComponent:fileName];
    [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];

    // 3. Download: stream copy first, re-encode if that fails.
    self.currentDuration = track.durationSeconds > 0 ? track.durationSeconds : info.durationSeconds;
    [MobileFFmpegConfig resetStatistics];
    [MobileFFmpegConfig setStatisticsDelegate:self];

    // Our own links only work when the download identifies itself as the
    // same app that asked for them, so FFmpeg sends that app's User-Agent.
    NSMutableArray<NSString *> *inputArgs = [NSMutableArray array];
    if (info.userAgent.length > 0) [inputArgs addObjectsFromArray:@[@"-user_agent", info.userAgent]];
    [inputArgs addObjectsFromArray:@[@"-i", mediaURL, @"-y", @"-vn"]];

    int returnCode = [MobileFFmpeg executeWithArguments:[inputArgs arrayByAddingObjectsFromArray:@[@"-c", @"copy", tempURL.path]]];
    if (returnCode == RETURN_CODE_CANCEL || self.cancelRequested) {
        [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
        return YTMUDownloadResultCancelled;
    }
    if (returnCode != RETURN_CODE_SUCCESS) {
        NSString *output = [MobileFFmpegConfig getLastCommandOutput];
        if (ytmuOutputLooksLikeExpiredURL(output)) {
            [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
            if (error) *error = @"Stream URL rejected (HTTP 403)";
            return YTMUDownloadResultStreamExpired;
        }
        returnCode = [MobileFFmpeg executeWithArguments:[inputArgs arrayByAddingObjectsFromArray:@[@"-c:a", @"aac", @"-b:a", @"192k", tempURL.path]]];
        if (returnCode == RETURN_CODE_CANCEL || self.cancelRequested) {
            [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
            return YTMUDownloadResultCancelled;
        }
    }
    if (returnCode != RETURN_CODE_SUCCESS) {
        NSString *output = [MobileFFmpegConfig getLastCommandOutput];
        if (output.length > 1500) output = [output substringFromIndex:output.length - 1500];
        ytmuAppendLog(@"error_log.txt", [NSString stringWithFormat:@"FFmpeg failed for %@ (rc=%d):\n%@", track.videoId, returnCode, output]);
        [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
        if (error) *error = [NSString stringWithFormat:@"FFmpeg failed (rc=%d)", returnCode];
        return ytmuOutputLooksLikeExpiredURL(output) ? YTMUDownloadResultStreamExpired : YTMUDownloadResultFailed;
    }

    // 4. Move into place.
    [[NSFileManager defaultManager] removeItemAtURL:outputURL error:nil];
    NSError *moveError = nil;
    BOOL saved = [[NSFileManager defaultManager] moveItemAtURL:tempURL toURL:outputURL error:&moveError];
    if (!saved) {
        saved = [[NSFileManager defaultManager] copyItemAtURL:tempURL toURL:outputURL error:&moveError];
        [[NSFileManager defaultManager] removeItemAtURL:tempURL error:nil];
    }
    if (!saved) {
        if (error) *error = [NSString stringWithFormat:@"Could not save the file (%@)", moveError.localizedDescription ?: @"unknown"];
        return YTMUDownloadResultFailed;
    }

    // 5. Metadata and playlist membership. metadata.json is read-modify-write,
    // so all changes go through the main thread.
    dispatch_sync(dispatch_get_main_queue(), ^{
        [YTMDownloadMetadata saveMetadataForFileName:fileName videoId:track.videoId title:title author:artist];
        if (playlistName.length > 0) [YTMDownloadMetadata addTrack:fileName toPlaylist:playlistName];
    });

    // 6. Cover art (best effort).
    NSString *coverURL = track.thumbnailURL.length ? track.thumbnailURL : info.thumbnailURL;
    if (coverURL.length > 0) {
        NSData *imageData = ytmuGetData(coverURL, 15, nil, NULL);
        if (imageData) {
            [imageData writeToURL:[folderURL URLByAppendingPathComponent:[mediaName stringByAppendingString:@".png"]] atomically:YES];
        }
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"ReloadDataNotification" object:nil];
    });
    return YTMUDownloadResultOK;
}
@end

%hook ELMTouchCommandPropertiesHandler
- (void)handleTap {
    // Logos self is unretained: blocks must capture a strong reference.
    ELMTouchCommandPropertiesHandler *keptSelf = (ELMTouchCommandPropertiesHandler *)self;

    if (class_getInstanceVariable([keptSelf class], "_controller") == NULL) {
        return %orig;
    }

    if (class_getInstanceVariable([keptSelf class], "_tapRecognizer") == NULL) {
        return %orig;
    }

    ELMNodeController *node = [keptSelf valueForKey:@"_controller"];
    gLastDownloadTapContext = self;
    gLastDownloadTapELMContext = nil;
    gLastDownloadTapNode = node;
    Ivar contextIvar = class_getInstanceVariable([keptSelf class], "_context");
    if (contextIvar) {
        const char *contextType = ivar_getTypeEncoding(contextIvar);
        if (contextType && contextType[0] == '@') gLastDownloadTapELMContext = object_getIvar(self, contextIvar);
    }
    if (!gLastDownloadTapELMContext) gLastDownloadTapELMContext = callObjectSelector(self, NSSelectorFromString(@"context"));
    YTMU_PLAYLIST_LOG(@"ELM context captured: %@", gLastDownloadTapELMContext ? NSStringFromClass([gLastDownloadTapELMContext class]) : @"(nil)");
    UIGestureRecognizer *tapRecognizer = [keptSelf valueForKey:@"_tapRecognizer"];

    BOOL isDownloadNode = NO;
    if (node && node.key) {
        NSString *k = [node.key lowercaseString];
        if ([k containsString:@"download"] || [k containsString:@"offline"] || [k containsString:@"save"]) {
            isDownloadNode = YES;
        }
    }
    if (!isDownloadNode) {
        for (NSString *selName in @[@"offlinePlaylistEndpoint", @"offlineEndpoint", @"downloadCommand"]) {
            if ([keptSelf respondsToSelector:NSSelectorFromString(selName)] || (node && [node respondsToSelector:NSSelectorFromString(selName)])) {
                isDownloadNode = YES;
                break;
            }
        }
    }
    
    if (!isDownloadNode) {
        return %orig;
    }

    UIView *tapView = tapRecognizer.view;
    UIViewController *presentingVC = [tapView respondsToSelector:@selector(_viewControllerForAncestor)] ? [tapView _viewControllerForAncestor] : nil;
    if (!presentingVC) {
        presentingVC = [UIApplication sharedApplication].keyWindow.rootViewController;
    }

    BOOL isPlaylistDownload = NO;
    if (node && node.key) {
        NSString *k = [node.key lowercaseString];
        if ([k containsString:@"playlist"] || [k containsString:@"header"] || [k containsString:@"browse"] || [k containsString:@"shelf"]) {
            isPlaylistDownload = YES;
        }
    }
    if (!isPlaylistDownload && presentingVC) {
        NSString *vcCls = NSStringFromClass([presentingVC class]);
        if ([vcCls containsString:@"Browse"] || [vcCls containsString:@"Playlist"] || [vcCls containsString:@"Section"]) {
            isPlaylistDownload = YES;
        }
    }
    
    YTMU_PLAYLIST_LOG(@"Download tap: nodeKey=%@ vc=%@ treatedAsPlaylist=%@", node.key ?: @"(nil)", presentingVC ? NSStringFromClass([presentingVC class]) : @"(nil)", isPlaylistDownload ? @"yes" : @"no");

    if (isPlaylistDownload) {
        [keptSelf downloadPlaylistTracks:(id)tapView];
        return;
    }

    YTPlayerResponse *playerResponse = findActivePlayerResponse(tapView);

    if (playerResponse) {
        YTMActionSheetController *sheetController = [%c(YTMActionSheetController) musicActionSheetController];
        sheetController.sourceView = tapView;
        [sheetController addHeaderWithTitle:LOC(@"SELECT_ACTION") subtitle:nil];

        [sheetController addAction:[%c(YTActionSheetAction) actionWithTitle:@"Download All Playlist Tracks" iconImage:[%c(YTUIResources) downloadOutline] style:0 handler:^ {
            [keptSelf downloadPlaylistTracks:(id)tapView];
        }]];

        [sheetController addAction:[%c(YTActionSheetAction) actionWithTitle:LOC(@"DOWNLOAD_AUDIO") iconImage:[%c(YTUIResources) audioOutline] style:0 handler:^ {
            [keptSelf downloadAudio:(id)tapView];
        }]];

        [sheetController addAction:[%c(YTActionSheetAction) actionWithTitle:LOC(@"DOWNLOAD_COVER") iconImage:[%c(YTUIResources) outlineImageWithColor:[UIColor whiteColor]] style:0 handler:^ {
            [keptSelf downloadCoverImage:(id)tapView];
        }]];

        [sheetController addAction:[%c(YTActionSheetAction) actionWithTitle:LOC(@"DOWNLOAD_PREMIUM") iconImage:[%c(YTUIResources) downloadOutline] secondaryIconImage:[%c(YTUIResources) youtubePremiumBadgeLight] accessibilityIdentifier:nil handler:^ {
            return %orig;
        }]];

        if (YTMU(@"downloadAudio") && YTMU(@"downloadCoverImage")) {
            [sheetController presentFromViewController:presentingVC animated:YES completion:nil];
        } else if (YTMU(@"downloadAudio")) {
            [keptSelf downloadAudio:(id)tapView];
        } else if (YTMU(@"downloadCoverImage")) {
            [keptSelf downloadCoverImage:(id)tapView];
        }
    } else {
        YTAlertView *alertView = [%c(YTAlertView) infoDialog];
        alertView.title = LOC(@"DONT_RUSH");
        alertView.subtitle = LOC(@"DONT_RUSH_DESC");
        [alertView show];
    }
}

%new
- (void)downloadPlaylistTracks:(UIView *)sourceView {
    // Logos self is unretained: blocks must capture a strong reference.
    ELMTouchCommandPropertiesHandler *keptSelf = (ELMTouchCommandPropertiesHandler *)self;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [keptSelf downloadPlaylistTracks:sourceView];
        });
        return;
    }

    NSString *playlistName = getPlaylistTitleFromHierarchy(sourceView);
    YTMU_PLAYLIST_LOG(@"---- Playlist download: name='%@' (finding ID...)", playlistName);
    NSString *playlistId = extractPlaylistIdFromHierarchy(sourceView);
    YTMU_PLAYLIST_LOG(@"Playlist ID: %@", playlistId ?: @"(none found)");
    if (!playlistId) ytmuLogTapContextDiagnostics(gLastDownloadTapELMContext ?: gLastDownloadTapContext);

    MBProgressHUD *hud = [MBProgressHUD showHUDAddedTo:[UIApplication sharedApplication].keyWindow animated:YES];
    hud.mode = MBProgressHUDModeIndeterminate;
    hud.label.text = @"Fetching playlist tracks...";

    void (^useScrolling)(void) = ^{
        ytmuCollectTracksByScrolling(sourceView, hud, ^(NSArray<NSDictionary *> *tracks, BOOL reachedEnd) {
            [keptSelf ytmuDownloadTrackList:tracks playlistName:playlistName hud:hud partial:!reachedEnd];
        });
    };

    // Liked Music needs a signed-in request, which this tweak can't make,
    // so go straight to scrolling. Everything else tries the API first.
    if (playlistId.length == 0 || isLikedMusicPlaylistId(playlistId)) {
        useScrolling();
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSArray<NSDictionary *> *apiTracks = fetchPlaylistTracksFromAPI(playlistId);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (apiTracks.count > 0) {
                [keptSelf ytmuDownloadTrackList:apiTracks playlistName:playlistName hud:hud partial:NO];
            } else {
                YTMU_PLAYLIST_LOG(@"API returned no tracks; scrolling the list instead");
                useScrolling();
            }
        });
    });
}

%new
- (void)ytmuDownloadTrackList:(NSArray<NSDictionary *> *)tracks playlistName:(NSString *)playlistName hud:(MBProgressHUD *)hud partial:(BOOL)partial {
    dispatch_async(dispatch_get_main_queue(), ^{
        [hud hideAnimated:YES];

        NSArray<YTMUTrack *> *queueTracks = [YTMUTrack tracksFromDictionaries:tracks];
        if (queueTracks.count == 0) {
            YTMU_PLAYLIST_LOG(@"No tracks found; giving up");
            YTAlertView *alertView = [%c(YTAlertView) infoDialog];
            alertView.title = @"Playlist Not Found";
            alertView.subtitle = @"Could not find the tracks in this playlist. Details are in YTMusicUltimate/playlist_log.txt in the Files app.";
            [alertView show];
            return;
        }

        YTMU_PLAYLIST_LOG(@"Playlist '%@': %lu tracks found", playlistName, (unsigned long)queueTracks.count);
#if YTMU_NATIVE_PLAYLIST_PREFETCH
        [[YTMUDownloadQueue shared] startNativePrefetchForTracks:queueTracks playlistName:playlistName partial:partial];
#else
        [[YTMUDownloadQueue shared] startPlayThroughForTracks:queueTracks playlistName:playlistName partial:partial];
#endif
    });
}

%new
- (void)downloadAudio:(UIView *)sourceView {
    [self downloadAudioInternal:sourceView completion:nil];
}

%new
- (void)downloadAudioInternal:(UIView *)sourceView completion:(void (^)(void))completion {
    // The song that's playing goes through the same queue as a playlist:
    // it's a one-track batch whose stream is already in the resolver cache.
    void (^enqueue)(void) = ^{
        YTPlayerResponse *playerResponse = findActivePlayerResponse(sourceView);
        id playerData = [playerResponse respondsToSelector:@selector(playerData)] ? callObjectSelector(playerResponse, @selector(playerData)) : (id)playerResponse;
        YTMUStreamInfo *info = ytmuStreamInfoFromPlayerData(playerData);

        if (info) {
            if (info.durationSeconds <= 0) info.durationSeconds = (NSInteger)round(getTotalMediaTimeFromHierarchy(sourceView));
            [[YTMUStreamResolver shared] recordStreamInfo:info];
        }

        // Without a stream in the player response, the resolver looks the
        // track up itself, so only a missing video ID is fatal here.
        NSString *videoId = info.videoId ?: getContentVideoIDFromHierarchy(sourceView);
        if (videoId.length == 0) {
            YTAlertView *alertView = [%c(YTAlertView) infoDialog];
            alertView.title = LOC(@"OOPS");
            alertView.subtitle = LOC(@"LINK_NOT_FOUND");
            [alertView show];
            return;
        }

        YTMUTrack *track = [YTMUTrack new];
        track.videoId = videoId;
        track.title = info.title;
        track.artist = info.author;
        track.thumbnailURL = info.thumbnailURL;
        track.durationSeconds = info.durationSeconds;

        YTMU_PLAYLIST_LOG(@"Single download: %@ '%@' (stream in player: %@)", videoId, info.title ?: @"?", [info hasStream] ? @"yes" : @"no");
        ytmuAskDestinationAndEnqueue(track);
    };

    if ([NSThread isMainThread]) {
        enqueue();
    } else {
        dispatch_sync(dispatch_get_main_queue(), enqueue);
    }

    if (completion) completion();
}

%new
- (NSString *)getURLFromManifest:(NSURL *)manifest {
    return ytmuAudioURLFromHLSManifest(manifest.absoluteString, nil, NULL);
}

%new
- (void)downloadCoverImage:(UIView *)sourceView {
    // Logos self is unretained: blocks must capture a strong reference.
    ELMTouchCommandPropertiesHandler *keptSelf = (ELMTouchCommandPropertiesHandler *)self;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [keptSelf downloadCoverImage:sourceView];
        });
        return;
    }
    
    MBProgressHUD *hud = [MBProgressHUD showHUDAddedTo:[UIApplication sharedApplication].keyWindow animated:YES];
    hud.mode = MBProgressHUDModeIndeterminate;

    YTPlayerResponse *playerResponse = findActivePlayerResponse(sourceView);
    if (!playerResponse) {
        [hud hideAnimated:YES];
        return;
    }

    YTIPlayerResponse *playerData = nil;
    if ([playerResponse respondsToSelector:@selector(playerData)]) {
        playerData = callObjectSelector(playerResponse, @selector(playerData));
    } else {
        playerData = (id)playerResponse;
    }
    
    YTIVideoDetails *videoDetails = callObjectSelector(playerData, NSSelectorFromString(@"videoDetails"));

    NSString *thumbnailURL = nil;
    if ([videoDetails respondsToSelector:@selector(thumbnail)]) {
        YTIThumbnailDetails *thumbnailDetails = videoDetails.thumbnail;
        if ([thumbnailDetails respondsToSelector:@selector(thumbnailsArray)]) {
            NSMutableArray *thumbnailsArray = [thumbnailDetails performSelector:@selector(thumbnailsArray)];
            YTIThumbnailDetails_Thumbnail *thumbnail = [thumbnailsArray lastObject];
            if (thumbnail && thumbnail.URL) {
                thumbnailURL = [thumbnail.URL stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"w%u-h%u-", thumbnail.width, thumbnail.width] withString:@"w2048-h2048-"];
            }
        }
    }

    if (thumbnailURL.length > 0) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            FFMpegDownloader *ffmpeg = [[FFMpegDownloader alloc] init];
            [ffmpeg downloadImage:[NSURL URLWithString:thumbnailURL]];
            dispatch_async(dispatch_get_main_queue(), ^{
                [hud hideAnimated:YES];
            });
        });
    } else {
        [hud hideAnimated:YES];
    }
}
%end

