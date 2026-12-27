#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, MaxMusicGlassStyle) {
    MaxMusicGlassStyleRegular = 0
};

BOOL MaxMusicNativeGlassAvailable(void);
BOOL MaxMusicLiquidGlassIsEnabled(void);
UIVisualEffect *MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyle style, UIColor *tintColor, BOOL interactive);
void MaxMusicApplyNativeGlassToView(UIView *view, CGFloat cornerRadius, UIColor *tintColor, BOOL clearBackground);
UIVisualEffectView * _Nullable MaxMusicNativeGlassViewForView(UIView *view);
