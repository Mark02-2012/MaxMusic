#import "MaxMusicGlassEffect.h"
#import <objc/message.h>
#import <objc/runtime.h>
static const void *MaxMusicGlassEffectViewKey = &MaxMusicGlassEffectViewKey;
static const void *MaxMusicGlassOriginalBackgroundKey = &MaxMusicGlassOriginalBackgroundKey;
BOOL MaxMusicNativeGlassAvailable(void) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    return glassClass && [glassClass respondsToSelector:NSSelectorFromString(@"effectWithStyle:")];
}
BOOL MaxMusicLiquidGlassIsEnabled(void) {
    NSDictionary *preferences = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [preferences[@"YTMUltimateIsEnabled"] boolValue] && [preferences[@"liquidGlass"] boolValue] && MaxMusicNativeGlassAvailable();
}
UIVisualEffect *MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyle style, UIColor *tintColor, BOOL interactive) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    SEL factory = NSSelectorFromString(@"effectWithStyle:");
    if (!glassClass || ![glassClass respondsToSelector:factory]) return nil;
    typedef id (*MaxMusicGlassFactory)(id, SEL, NSInteger);
    UIVisualEffect *effect = ((MaxMusicGlassFactory)objc_msgSend)(glassClass, factory, (NSInteger)style);
    if (!effect) return nil;
    if (tintColor) {
        SEL setter = NSSelectorFromString(@"setTintColor:");
        if ([effect respondsToSelector:setter]) {
            typedef void (*MaxMusicGlassTintSetter)(id, SEL, id);
            ((MaxMusicGlassTintSetter)objc_msgSend)(effect, setter, tintColor);
        }
    }
    SEL interactiveSetter = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactiveSetter]) {
        typedef void (*MaxMusicGlassInteractiveSetter)(id, SEL, BOOL);
        ((MaxMusicGlassInteractiveSetter)objc_msgSend)(effect, interactiveSetter, interactive);
    }
    return effect;
}
void MaxMusicApplyNativeGlassToView(UIView *view, CGFloat cornerRadius, UIColor *tintColor, BOOL clearBackground) {
    if (!view) return;
    UIVisualEffectView *glassView = objc_getAssociatedObject(view, MaxMusicGlassEffectViewKey);
    if (!MaxMusicLiquidGlassIsEnabled()) {
        [glassView removeFromSuperview];
        objc_setAssociatedObject(view, MaxMusicGlassEffectViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id saved = objc_getAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey);
        if (saved) {
            view.backgroundColor = saved == [NSNull null] ? nil : saved;
            objc_setAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    if (!glassView) {
        UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, tintColor, YES);
        if (!effect) return;
        if (clearBackground && !objc_getAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey)) {
            UIColor *original = view.backgroundColor;
            objc_setAssociatedObject(view, MaxMusicGlassOriginalBackgroundKey, original ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            view.backgroundColor = UIColor.clearColor;
        }
        glassView = [[UIVisualEffectView alloc] initWithEffect:effect];
        glassView.translatesAutoresizingMaskIntoConstraints = NO;
        glassView.userInteractionEnabled = NO;
        glassView.clipsToBounds = YES;
        glassView.layer.borderWidth = 0.5;
        glassView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
        [view insertSubview:glassView atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [glassView.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
            [glassView.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
            [glassView.topAnchor constraintEqualToAnchor:view.topAnchor],
            [glassView.bottomAnchor constraintEqualToAnchor:view.bottomAnchor]
        ]];
        objc_setAssociatedObject(view, MaxMusicGlassEffectViewKey, glassView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGFloat radius = cornerRadius > 0 ? cornerRadius : view.layer.cornerRadius;
    if (radius <= 0) radius = MIN(CGRectGetHeight(view.bounds) * 0.45, 24.0);
    glassView.layer.cornerRadius = radius;
    glassView.layer.cornerCurve = kCACornerCurveContinuous;
}
