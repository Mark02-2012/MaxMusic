#import <objc/runtime.h>
#import <objc/message.h>
#import "Headers/YTPivotBarView.h"
#import "Headers/YTMPlayerControlsView.h"
#import "Player/YTMOfflineMiniPlayerView.h"

static const void *MaxMusicGlassViewKey = &MaxMusicGlassViewKey;

static BOOL MaxMusicLiquidGlassEnabled(void) {
    NSDictionary *preferences = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [preferences[@"YTMUltimateIsEnabled"] boolValue] &&
        [preferences[@"liquidGlass"] boolValue] &&
        NSClassFromString(@"UIGlassEffect") != Nil;
}

static UIVisualEffect *MaxMusicCreateNativeGlassEffect(void) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    SEL initializer = NSSelectorFromString(@"initWithStyle:");
    if (!glassClass || ![glassClass instancesRespondToSelector:initializer]) return nil;

    // UIGlassEffect.Style.regular is the native UIKit Liquid Glass material.
    typedef id (*MaxMusicGlassInitializer)(id, SEL, NSInteger);
    UIVisualEffect *effect = ((MaxMusicGlassInitializer)objc_msgSend)([glassClass alloc], initializer, 0);
    if (!effect) return nil;

    SEL interactiveSetter = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactiveSetter]) {
        typedef void (*MaxMusicGlassInteractiveSetter)(id, SEL, BOOL);
        ((MaxMusicGlassInteractiveSetter)objc_msgSend)(effect, interactiveSetter, YES);
    }
    return effect;
}

static void MaxMusicApplyLiquidGlass(UIView *surface) {
    if (!surface) return;

    UIVisualEffectView *glassView = objc_getAssociatedObject(surface, MaxMusicGlassViewKey);
    if (!MaxMusicLiquidGlassEnabled()) {
        [glassView removeFromSuperview];
        objc_setAssociatedObject(surface, MaxMusicGlassViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (!glassView) {
        UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect();
        if (!effect) return;

        glassView = [[UIVisualEffectView alloc] initWithEffect:effect];
        glassView.translatesAutoresizingMaskIntoConstraints = NO;
        glassView.userInteractionEnabled = NO;
        glassView.clipsToBounds = YES;
        [surface insertSubview:glassView atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [glassView.leadingAnchor constraintEqualToAnchor:surface.leadingAnchor],
            [glassView.trailingAnchor constraintEqualToAnchor:surface.trailingAnchor],
            [glassView.topAnchor constraintEqualToAnchor:surface.topAnchor],
            [glassView.bottomAnchor constraintEqualToAnchor:surface.bottomAnchor]
        ]];
        objc_setAssociatedObject(surface, MaxMusicGlassViewKey, glassView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // Match the existing control shape without replacing its native styling.
    glassView.layer.cornerRadius = surface.layer.cornerRadius;
}

static void MaxMusicRefreshGlassTree(UIView *view) {
    NSString *className = NSStringFromClass(view.class);
    if ([className isEqualToString:@"YTPivotBarView"] ||
        [className isEqualToString:@"YTMPlayerControlsView"] ||
        [className isEqualToString:@"YTMOfflineMiniPlayerView"]) {
        MaxMusicApplyLiquidGlass(view);
    }
    for (UIView *subview in view.subviews) {
        MaxMusicRefreshGlassTree(subview);
    }
}

%hook YTPivotBarView
- (void)layoutSubviews {
    %orig;
    MaxMusicApplyLiquidGlass(self);
}
%end

%hook YTMPlayerControlsView
- (void)layoutSubviews {
    %orig;
    MaxMusicApplyLiquidGlass(self);
}
%end

%hook YTMOfflineMiniPlayerView
- (void)layoutSubviews {
    %orig;
    MaxMusicApplyLiquidGlass(self);
}
%end

%ctor {
    [[NSNotificationCenter defaultCenter] addObserverForName:@"MaxMusicLiquidGlassChanged" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        for (UIWindow *window in [[UIApplication sharedApplication] windows]) {
            MaxMusicRefreshGlassTree(window);
        }
    }];
}

