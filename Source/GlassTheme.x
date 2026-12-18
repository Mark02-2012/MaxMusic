#import <objc/runtime.h>
#import "Headers/YTPivotBarView.h"
#import "Headers/YTMPlayerControlsView.h"
#import "Player/YTMOfflineMiniPlayerView.h"

static const void *MaxMusicGlassViewKey = &MaxMusicGlassViewKey;
static const void *MaxMusicGlassGradientKey = &MaxMusicGlassGradientKey;
static const void *MaxMusicGlassOriginalLayerKey = &MaxMusicGlassOriginalLayerKey;

static BOOL MaxMusicLiquidGlassEnabled(void) {
    NSDictionary *preferences = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [preferences[@"YTMUltimateIsEnabled"] boolValue] && [preferences[@"liquidGlass"] boolValue];
}

static void MaxMusicApplyLiquidGlass(UIView *surface) {
    if (!surface) return;

    UIVisualEffectView *glass = objc_getAssociatedObject(surface, MaxMusicGlassViewKey);
    if (!MaxMusicLiquidGlassEnabled()) {
        if (glass) {
            [glass removeFromSuperview];
            NSDictionary *originalLayer = objc_getAssociatedObject(surface, MaxMusicGlassOriginalLayerKey);
            surface.layer.cornerRadius = [originalLayer[@"cornerRadius"] doubleValue];
            surface.layer.borderWidth = [originalLayer[@"borderWidth"] doubleValue];
            id originalBorderColor = originalLayer[@"borderColor"];
            surface.layer.borderColor = originalBorderColor == [NSNull null] ? nil : [originalBorderColor CGColor];
            objc_setAssociatedObject(surface, MaxMusicGlassViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(surface, MaxMusicGlassGradientKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(surface, MaxMusicGlassOriginalLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    if (!glass) {
        id originalBorderColor = surface.layer.borderColor ? (id)[UIColor colorWithCGColor:surface.layer.borderColor] : [NSNull null];
        NSDictionary *originalLayer = @{
            @"cornerRadius": @(surface.layer.cornerRadius),
            @"borderWidth": @(surface.layer.borderWidth),
            @"borderColor": originalBorderColor
        };
        objc_setAssociatedObject(surface, MaxMusicGlassOriginalLayerKey, originalLayer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark];
        glass = [[UIVisualEffectView alloc] initWithEffect:blur];
        glass.translatesAutoresizingMaskIntoConstraints = NO;
        glass.userInteractionEnabled = NO;
        glass.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.035];
        glass.clipsToBounds = YES;
        [surface insertSubview:glass atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [glass.leadingAnchor constraintEqualToAnchor:surface.leadingAnchor],
            [glass.trailingAnchor constraintEqualToAnchor:surface.trailingAnchor],
            [glass.topAnchor constraintEqualToAnchor:surface.topAnchor],
            [glass.bottomAnchor constraintEqualToAnchor:surface.bottomAnchor]
        ]];

        CAGradientLayer *sheen = [CAGradientLayer layer];
        sheen.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:0.13].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.015].CGColor
        ];
        sheen.startPoint = CGPointMake(0.08, 0.0);
        sheen.endPoint = CGPointMake(0.92, 1.0);
        [glass.contentView.layer addSublayer:sheen];
        objc_setAssociatedObject(surface, MaxMusicGlassViewKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(surface, MaxMusicGlassGradientKey, sheen, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat radius = MAX(surface.layer.cornerRadius, 16.0);
    surface.layer.cornerRadius = radius;
    surface.layer.borderWidth = MAX(surface.layer.borderWidth, 0.65);
    surface.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
    glass.layer.cornerRadius = radius;
    ((CAGradientLayer *)objc_getAssociatedObject(surface, MaxMusicGlassGradientKey)).frame = glass.contentView.bounds;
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

