#import <objc/runtime.h>
#import <objc/message.h>
#import "Headers/YTPivotBarView.h"
#import "Headers/YTPivotBarItemView.h"
#import "Headers/YTMPlayerControlsView.h"
#import "Player/YTMOfflineMiniPlayerView.h"

static const void *MaxMusicGlassViewKey = &MaxMusicGlassViewKey;

static BOOL MaxMusicNativeGlassAvailable(void) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    return glassClass && [glassClass instancesRespondToSelector:NSSelectorFromString(@"initWithStyle:")];
}

static BOOL MaxMusicLiquidGlassEnabled(void) {
    NSDictionary *preferences = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [preferences[@"YTMUltimateIsEnabled"] boolValue] &&
        [preferences[@"liquidGlass"] boolValue] &&
        MaxMusicNativeGlassAvailable();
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

static NSUInteger MaxMusicGlassInsertionIndex(UIView *surface, UIVisualEffectView *glassView) {
    NSUInteger insertionIndex = 0;
    for (UIView *subview in [surface.subviews copy]) {
        if (subview == glassView) continue;
        NSString *className = NSStringFromClass(subview.class).lowercaseString;
        if ([className containsString:@"background"] ||
            [className containsString:@"backdrop"] ||
            [className containsString:@"materialview"]) {
            NSUInteger index = [surface.subviews indexOfObjectIdenticalTo:subview];
            if (index != NSNotFound) insertionIndex = MAX(insertionIndex, index + 1);
        }
    }
    return MIN(insertionIndex, surface.subviews.count);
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
        [surface insertSubview:glassView atIndex:MaxMusicGlassInsertionIndex(surface, glassView)];
        [NSLayoutConstraint activateConstraints:@[
            [glassView.leadingAnchor constraintEqualToAnchor:surface.leadingAnchor],
            [glassView.trailingAnchor constraintEqualToAnchor:surface.trailingAnchor],
            [glassView.topAnchor constraintEqualToAnchor:surface.topAnchor],
            [glassView.bottomAnchor constraintEqualToAnchor:surface.bottomAnchor]
        ]];
        objc_setAssociatedObject(surface, MaxMusicGlassViewKey, glassView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        NSUInteger desiredIndex = MaxMusicGlassInsertionIndex(surface, glassView);
        NSUInteger currentIndex = [surface.subviews indexOfObjectIdenticalTo:glassView];
        if (currentIndex != NSNotFound && currentIndex != desiredIndex) {
            [surface insertSubview:glassView atIndex:desiredIndex];
        }
    }

    CGFloat height = CGRectGetHeight(surface.bounds);
    glassView.layer.cornerRadius = surface.layer.cornerRadius > 0 ? surface.layer.cornerRadius : MIN(height * 0.45, 24.0);
    glassView.layer.cornerCurve = kCACornerCurveContinuous;
}

static void MaxMusicRefreshGlassTree(UIView *view) {
    NSString *className = NSStringFromClass(view.class);
    if ([className isEqualToString:@"YTPivotBarView"] ||
        [className isEqualToString:@"YTPivotBarItemView"] ||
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

%hook YTPivotBarItemView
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
