// Effects button in the full player and in the mini player.
#import <UIKit/UIKit.h>
#import "Prefs/MaxMusicAudioController.h"
#import "Headers/Localization.h"
#import "AudioButton.h"

@interface YTMWatchView : UIView
@property (readonly, nonatomic) BOOL isExpanded;
@property (nonatomic, strong) UIView *tabView;
@end
@interface YTMMiniPlayerView : UIView
@end

@implementation MMAudioButton
+ (instancetype)effectsButton {
    MMAudioButton *button = [MMAudioButton buttonWithType:UIButtonTypeCustom];
    [button setImage:[UIImage systemImageNamed:@"slider.horizontal.3"] forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    button.accessibilityLabel = LOC(@"MM_AUDIO_SETTINGS");
    [button addTarget:button action:@selector(mm_openPanel) forControlEvents:UIControlEventTouchUpInside];
    return button;
}
- (void)mm_openPanel {
    UIViewController *presenter = nil;
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (window.isKeyWindow) presenter = window.rootViewController;
    }
    while (presenter.presentedViewController != nil) presenter = presenter.presentedViewController;
    if (presenter == nil) return;
    UINavigationController *nav = [[UINavigationController alloc]
        initWithRootViewController:[[MaxMusicAudioController alloc] init]];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    // Sheet style is iOS 15+. No @available here: the Linux toolchain cannot link it.
    if ([nav respondsToSelector:@selector(sheetPresentationController)]) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
        sheet.prefersGrabberVisible = YES;
    }
    [presenter presentViewController:nav animated:YES completion:nil];
}
@end

static BOOL MMButtonEnabled(void) {
    return [[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"][@"YTMUltimateIsEnabled"] boolValue];
}

// Two tags: the mini player sits inside the watch view, so one tag would make their buttons collide.
static const NSInteger MMAudioButtonTag = 0x4D4D4658;
static const NSInteger MMPlayerButtonTag = 0x4D4D4659;

static MMAudioButton *MMButtonIn(UIView *view) {
    MMAudioButton *button = (MMAudioButton *)[view viewWithTag:MMAudioButtonTag];
    if (button == nil || button.superview != view) {
        button = [MMAudioButton effectsButton];
        button.tag = MMAudioButtonTag;
        [view addSubview:button];
    }
    [view bringSubviewToFront:button];
    return button;
}

// Left-most x of the controls in the right half of the strip (cast, play/pause).
static void MMFindControls(UIView *root, UIView *view, CGFloat *minX, NSUInteger depth) {
    for (UIView *child in view.subviews) {
        if (child.hidden || child.alpha < 0.05 || child.tag == MMAudioButtonTag || child.tag == MMPlayerButtonTag) continue;
        if ([child isKindOfClass:UIControl.class] && CGRectGetWidth(child.bounds) <= 80.0) {
            CGRect frame = [root convertRect:child.bounds fromView:child];
            if (CGRectGetMidX(frame) > CGRectGetWidth(root.bounds) * 0.5) *minX = MIN(*minX, CGRectGetMinX(frame));
        } else if (depth < 4) {
            MMFindControls(root, child, minX, depth + 1);
        }
    }
}

%hook YTMMiniPlayerView
- (void)layoutSubviews {
    %orig;
    UIView *strip = (UIView *)self;
    if (!MMButtonEnabled() || CGRectGetWidth(strip.bounds) < 200.0) return;
    CGFloat minX = CGRectGetWidth(strip.bounds) - 88.0;
    MMFindControls(strip, strip, &minX, 0);
    MMButtonIn(strip).frame = CGRectMake(minX - 36.0, (CGRectGetHeight(strip.bounds) - 36.0) * 0.5, 36.0, 36.0);
}
%end

static void MMLayoutPlayerButton(YTMWatchView *watch) {
    if (![watch respondsToSelector:@selector(isExpanded)] || ![watch respondsToSelector:@selector(tabView)]) return;
    UIView *existing = [watch viewWithTag:MMPlayerButtonTag];
    if (!MMButtonEnabled() || !watch.isExpanded || watch.tabView == nil) {
        existing.hidden = YES;
        return;
    }
    MMAudioButton *button = (MMAudioButton *)existing;
    if (button == nil) {
        button = [MMAudioButton effectsButton];
        button.tag = MMPlayerButtonTag;
        button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        button.layer.cornerRadius = 18.0;
        [watch addSubview:button];
    }
    button.hidden = NO;
    [watch bringSubviewToFront:button];
    button.frame = CGRectMake(CGRectGetWidth(watch.bounds) - 48.0, CGRectGetMinY(watch.tabView.frame) - 40.0, 36.0, 36.0);
}

%hook YTMWatchView
- (void)layoutSubviews {
    %orig;
    MMLayoutPlayerButton((YTMWatchView *)self);
}
- (void)updateColorsAfterLayoutChangeTo:(long long)layout {
    %orig;
    __weak YTMWatchView *weakSelf = (YTMWatchView *)self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        YTMWatchView *watch = weakSelf;
        if (watch != nil) MMLayoutPlayerButton(watch);
    });
}
%end
