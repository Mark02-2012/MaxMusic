#import <UIKit/UIKit.h>

// Progress banner for playlist downloads: a fixed-size card pinned under the
// status bar, in the style of an iOS notification. It only covers its own
// area, so the rest of the app stays usable. Swipe it up to shrink it to a
// small pill at the top center; tap the pill (or swipe down) to bring it back.
//
// Main thread only.

typedef NS_ENUM(NSInteger, YTMUBannerResult) {
    YTMUBannerResultSaved,
    YTMUBannerResultAlreadyHad,
    YTMUBannerResultSkipped
};

@interface YTMUDownloadBanner : UIView

+ (instancetype)presentInWindow:(UIWindow *)window;

// Called after the user taps the X and confirms.
@property (nonatomic, copy) void (^cancelHandler)(void);

@property (nonatomic, copy) NSString *title;       // "Downloading 7 of 325"
@property (nonatomic, copy) NSString *trackName;   // current song
@property (nonatomic, copy) NSString *countText;   // "7/325", shown when collapsed

- (void)setProgress:(float)progress animated:(BOOL)animated;
- (void)showResult:(YTMUBannerResult)result title:(NSString *)title;
- (void)showCompletionWithResult:(YTMUBannerResult)result title:(NSString *)title detail:(NSString *)detail;
- (void)showCancelling;
- (void)dismiss;

@end

