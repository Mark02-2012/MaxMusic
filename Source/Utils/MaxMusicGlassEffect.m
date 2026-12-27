#import "MaxMusicGlassEffect.h"
#import <objc/message.h>
#import <objc/runtime.h>

static const void *MaxMusicGlassEffectViewKey = &MaxMusicGlassEffectViewKey;
static const void *MaxMusicGlassOriginalBackgroundKey = &MaxMusicGlassOriginalBackgroundKey;

BOOL MaxMusicNativeGlassAvailable(void) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    return glassClass != Nil && [glassClass respondsToSelector:NSSelectorFromString(@"effectWithStyle:")];
}

BOOL MaxMusicLiquidGlassIsEnabled(void) {
    NSDictionary *preferences = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [preferences[@"YTMUltimateIsEnabled"] boolValue] &&
           [preferences[@"liquidGlass"] boolValue] &&
           MaxMusicNativeGlassAvailable();
}

UIVisualEffect *MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyle style, UIColor *tintColor, BOOL interactive) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    SEL factory = NSSelectorFromString(@"effectWithStyle:");
    if (!glassClass || ![glassClass respondsToSelector:factory]) return nil;

    typedef id (*MaxMusicGlassFactory)(id, SEL, NSInteger);
    UIVisualEffect *effect = ((MaxMusicGlassFactory)objc_msgSend)(glassClass, factory, (NSInteger)style);
    if (!effect) return nil;

    if (tintColor) {
        SEL tintSetter = NSSelectorFromString(@"setTintColor:");
        if ([effect respondsToSelector:tintSetter]) {
            typedef void (*MaxMusicGlassTintSetter)(id, SEL, id);
            ((MaxMusicGlassTintSetter)objc_msgSend)(effect, tintSetter, tintColor);
        }
    }

    SEL interactiveSetter = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactiveSetter]) {
        typedef void (*MaxMusicGlassInteractiveSetter)(id, SEL, BOOL);
        ((MaxMusicGlassInteractiveSetter)objc_msgSend)(effect, interactiveSetter, interactive);
    }
    return effect;
}

UIVisualEffectView *MaxMusicNativeGlassViewForView(UIView *view) {
    return view ? objc_getAssociatedObject(view, MaxMusicGlassEffectViewKey) : nil;
}

void MaxMusicApplyNativeGlassToView(UIView *view, CGFloat cornerRadius, UIColor *tintColor, BOOL clearBackground) {
    if (!view) return;

    UIVisualEffectView *glassView = objc_getAssociatedObject(view, MaxMusicGlassEffectViewKey);
    if (!MaxMusicLiquidGlassIsEnabled()) {
        [glassView removeFromSuperview];
        objc_setAssociatedObject(view, MaxMusicGlassEffectViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        id savedBackground = objc_getAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey);
        if (savedBackground) {
            view.backgroundColor = savedBackground == [NSNull null] ? nil : savedBackground;
            objc_setAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    if (clearBackground && !objc_getAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey)) {
        UIColor *originalBackground = view.backgroundColor;
        objc_setAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey,
                                 originalBackground ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!glassView) {
        UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, tintColor, YES);
        if (!effect) return;
        glassView = [[UIVisualEffectView alloc] initWithEffect:effect];
        // This is a purely visual overlay. It must never participate in the
        // container's Auto Layout or move UIKit's Flex interaction onto the
        // player bar: both can change the native mini-player's layout/position.
        glassView.translatesAutoresizingMaskIntoConstraints = YES;
        glassView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        glassView.userInteractionEnabled = NO;
        glassView.clipsToBounds = YES;
        glassView.layer.borderWidth = 0.5;
        glassView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
        objc_setAssociatedObject(view, MaxMusicGlassEffectViewKey, glassView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (clearBackground) view.backgroundColor = UIColor.clearColor;

    if (glassView.superview != view) {
        [glassView removeFromSuperview];
        glassView.frame = view.bounds;
        [view insertSubview:glassView atIndex:0];
    } else {
        // Track the existing bounds without adding constraints or changing the
        // host view's frame, bounds, transform, or intrinsic content size.
        glassView.frame = view.bounds;
        [view sendSubviewToBack:glassView];
    }

    CGFloat radius = cornerRadius > 0 ? cornerRadius : view.layer.cornerRadius;
    if (radius <= 0) radius = MIN(CGRectGetHeight(view.bounds) * 0.45, 24.0);
    glassView.layer.cornerRadius = radius;
    glassView.layer.cornerCurve = kCACornerCurveContinuous;
}
