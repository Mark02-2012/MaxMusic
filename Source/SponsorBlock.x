#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import "Headers/Localization.h"
#import "Headers/YTPlayerViewController.h"

#define ytmuBool(key) [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"][key] boolValue]
#define ytmuInt(key) [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"][key] integerValue]

// Own banner instead of YouTube's private toast/HUD classes: those selectors change between app
// versions and crashed the app exactly when a segment had to be skipped.
@interface MMSkipBanner : UIButton
@property (nonatomic, copy) void (^tapHandler)(void);
@end

@implementation MMSkipBanner
- (void)mm_tapped {
    if (self.tapHandler) self.tapHandler();
    [self removeFromSuperview];
}
@end

static void MMShowSkipBanner(NSString *message, NSString *actionTitle, void (^action)(void)) {
    UIWindow *window = nil;
    for (UIWindow *candidate in UIApplication.sharedApplication.windows) {
        if (candidate.isKeyWindow) { window = candidate; break; }
    }
    if (window == nil) return;
    static __weak MMSkipBanner *current = nil;
    [current removeFromSuperview];

    MMSkipBanner *banner = [MMSkipBanner buttonWithType:UIButtonTypeCustom];
    banner.tapHandler = action;
    banner.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.95];
    banner.layer.cornerRadius = 22;
    banner.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    banner.titleLabel.adjustsFontSizeToFitWidth = YES;
    [banner setTitle:[NSString stringWithFormat:@"%@ · %@", message, actionTitle] forState:UIControlStateNormal];
    [banner addTarget:banner action:@selector(mm_tapped) forControlEvents:UIControlEventTouchUpInside];
    CGFloat width = MIN(window.bounds.size.width - 32, 420);
    banner.frame = CGRectMake((window.bounds.size.width - width) / 2,
                              window.bounds.size.height - window.safeAreaInsets.bottom - 180, width, 44);
    [window addSubview:banner];
    current = banner;

    NSInteger seconds = MAX(2, ytmuInt(@"sbDuration"));
    __weak MMSkipBanner *weakBanner = banner;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [weakBanner removeFromSuperview];
    });
}

%hook YTPlayerViewController
%property (nonatomic, strong) NSMutableDictionary *sponsorBlockValues;

- (void)playbackController:(id)arg1 didActivateVideo:(id)arg2 withPlaybackData:(id)arg3 {
    %orig;

    self.sponsorBlockValues = nil;
    if (!ytmuBool(@"sponsorBlock") || ![self respondsToSelector:@selector(currentVideoID)]) return;

    NSString *videoID = [self.currentVideoID copy];
    if (videoID.length == 0) return;

    NSArray *categories = ytmuBool(@"sponsorBlockPodcasts")
        ? @[@"music_offtopic", @"sponsor", @"selfpromo", @"interaction", @"intro", @"outro"]
        : @[@"music_offtopic"];
    NSData *json = [NSJSONSerialization dataWithJSONObject:categories options:0 error:nil];
    NSString *encoded = [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]
        stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://sponsor.ajay.app/api/skipSegments?videoID=%@&categories=%@", videoID, encoded]];
    if (url == nil) return;

    __weak YTPlayerViewController *weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error != nil || data.length == 0) return;
        id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![result isKindOfClass:NSArray.class]) return;

        NSMutableArray *segments = [NSMutableArray array];
        for (id entry in (NSArray *)result) {
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            NSArray *range = entry[@"segment"];
            if (![range isKindOfClass:NSArray.class] || range.count < 2) continue;
            [segments addObject:[NSMutableDictionary dictionaryWithDictionary:
                @{@"start": range[0], @"end": range[1]}]];
        }
        // Everything is touched on the main thread only.
        dispatch_async(dispatch_get_main_queue(), ^{
            YTPlayerViewController *strongSelf = weakSelf;
            if (strongSelf == nil || ![strongSelf.currentVideoID isEqualToString:videoID]) return;
            strongSelf.sponsorBlockValues = [@{@"videoID": videoID, @"segments": segments} mutableCopy];
        });
    }] resume];
}

- (void)singleVideo:(id)video currentVideoTimeDidChange:(id)time {
    %orig;
    [self skipSegment];
}

- (void)potentiallyMutatedSingleVideo:(id)video currentVideoTimeDidChange:(id)time {
    %orig;
    [self skipSegment];
}

%new
- (void)skipSegment {
    if (!NSThread.isMainThread || self.sponsorBlockValues == nil || !ytmuBool(@"sponsorBlock")) return;
    if (![self respondsToSelector:@selector(currentVideoMediaTime)] || ![self respondsToSelector:@selector(seekToTime:)]) return;
    if (![self.sponsorBlockValues[@"videoID"] isEqualToString:self.currentVideoID]) return;

    CGFloat now = self.currentVideoMediaTime;
    for (NSMutableDictionary *segment in [self.sponsorBlockValues[@"segments"] copy]) {
        CGFloat start = [segment[@"start"] doubleValue];
        CGFloat end = [segment[@"end"] doubleValue];
        if ([segment[@"handled"] boolValue] || now < start || now > end - 1) continue;
        segment[@"handled"] = @YES;

        __weak YTPlayerViewController *weakSelf = self;
        if (ytmuInt(@"sbSkipMode") == 0) {
            [self seekToTime:end];
            MMShowSkipBanner(LOC(@"SEGMENT_SKIPPED"), LOC(@"UNSKIP"), ^{ [weakSelf seekToTime:start]; });
        } else {
            MMShowSkipBanner(LOC(@"FOUND_SEGMENT"), LOC(@"SKIP"), ^{ [weakSelf seekToTime:end]; });
        }
        break;
    }
}
%end

%ctor {
    NSMutableDictionary *mutableDict = [NSMutableDictionary dictionaryWithDictionary:[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"]];
    if (mutableDict[@"sbSkipMode"] == nil) mutableDict[@"sbSkipMode"] = @(0);
    if (mutableDict[@"sbDuration"] == nil) mutableDict[@"sbDuration"] = @(10);
    [[NSUserDefaults standardUserDefaults] setObject:mutableDict forKey:@"YTMUltimate"];
}
