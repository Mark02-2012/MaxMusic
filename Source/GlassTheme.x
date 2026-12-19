#import <objc/runtime.h>
#import <UIKit/UIKit.h>
#import "Headers/YTPivotBarView.h"
#import "Headers/YTPivotBarItemView.h"
#import "Headers/YTMPlayerControlsView.h"
#import "Player/YTMOfflineMiniPlayerView.h"
#import "Utils/MaxMusicGlassEffect.h"

static const void *MaxMusicTabBarGestureKey = &MaxMusicTabBarGestureKey;
static const void *MaxMusicTabBarGestureTargetKey = &MaxMusicTabBarGestureTargetKey;
static const void *MaxMusicTabBarInitialItemKey = &MaxMusicTabBarInitialItemKey;
static const void *MaxMusicTabBarCurrentItemKey = &MaxMusicTabBarCurrentItemKey;
static const void *MaxMusicTabBarDidSwitchKey = &MaxMusicTabBarDidSwitchKey;
static const void *MaxMusicOriginalTabTransformKey = &MaxMusicOriginalTabTransformKey;
static const void *MaxMusicOriginalTabZPositionKey = &MaxMusicOriginalTabZPositionKey;

static void MaxMusicHandleTabBarLongPress(UILongPressGestureRecognizer *recognizer);

@interface MaxMusicTabBarGestureTarget : NSObject
- (void)handleGesture:(UILongPressGestureRecognizer *)recognizer;
@end
@implementation MaxMusicTabBarGestureTarget
- (void)handleGesture:(UILongPressGestureRecognizer *)recognizer { MaxMusicHandleTabBarLongPress(recognizer); }
@end

static void MaxMusicCollectTabItems(UIView *view, NSMutableArray<YTPivotBarItemView *> *items) {
    Class itemClass = NSClassFromString(@"YTPivotBarItemView");
    if (itemClass && [view isKindOfClass:itemClass]) {
        [items addObject:(YTPivotBarItemView *)view];
        return;
    }
    for (UIView *subview in [view.subviews copy]) MaxMusicCollectTabItems(subview, items);
}
static YTPivotBarItemView *MaxMusicTabItemAtPoint(UIView *tabBar, CGPoint point) {
    NSMutableArray<YTPivotBarItemView *> *items = [NSMutableArray array];
    MaxMusicCollectTabItems(tabBar, items);
    for (YTPivotBarItemView *item in items) {
        if (CGRectContainsPoint([item convertRect:item.bounds toView:tabBar], point)) return item;
    }
    return nil;
}
static CGAffineTransform MaxMusicOriginalTabTransform(UIView *item) {
    NSValue *stored = objc_getAssociatedObject(item, MaxMusicOriginalTabTransformKey);
    if (!stored) {
        stored = [NSValue valueWithCGAffineTransform:item.transform];
        objc_setAssociatedObject(item, MaxMusicOriginalTabTransformKey, stored, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, MaxMusicOriginalTabZPositionKey, @(item.layer.zPosition), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return stored.CGAffineTransformValue;
}
static void MaxMusicAnimateTabBarSelection(UIView *tabBar, YTPivotBarItemView *selectedItem) {
    NSMutableArray<YTPivotBarItemView *> *items = [NSMutableArray array];
    MaxMusicCollectTabItems(tabBar, items);
    for (YTPivotBarItemView *item in items) {
        CGAffineTransform original = MaxMusicOriginalTabTransform(item);
        CGFloat originalZ = [objc_getAssociatedObject(item, MaxMusicOriginalTabZPositionKey) doubleValue];
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.62 initialSpringVelocity:0.75
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            item.transform = CGAffineTransformScale(original, item == selectedItem ? 1.13 : 1.0, item == selectedItem ? 1.13 : 1.0);
            item.layer.zPosition = item == selectedItem ? originalZ + 1.0 : originalZ;
        } completion:nil];
    }
}
static void MaxMusicResetTabBarSelection(UIView *tabBar) {
    NSMutableArray<YTPivotBarItemView *> *items = [NSMutableArray array];
    MaxMusicCollectTabItems(tabBar, items);
    for (YTPivotBarItemView *item in items) {
        CGAffineTransform original = MaxMusicOriginalTabTransform(item);
        CGFloat originalZ = [objc_getAssociatedObject(item, MaxMusicOriginalTabZPositionKey) doubleValue];
        [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.45
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            item.transform = original;
            item.layer.zPosition = originalZ;
        } completion:nil];
    }
}
static void MaxMusicSendTabSelection(YTPivotBarItemView *item) {
    UIButton *button = item.navigationButton;
    if (button.enabled) [button sendActionsForControlEvents:UIControlEventTouchUpInside];
}
static void MaxMusicHandleTabBarLongPress(UILongPressGestureRecognizer *recognizer) {
    UIView *tabBar = recognizer.view;
    if (!tabBar) return;
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        YTPivotBarItemView *item = MaxMusicTabItemAtPoint(tabBar, [recognizer locationInView:tabBar]);
        if (!item) return;
        objc_setAssociatedObject(tabBar, MaxMusicTabBarInitialItemKey, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(tabBar, MaxMusicTabBarCurrentItemKey, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(tabBar, MaxMusicTabBarDidSwitchKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MaxMusicAnimateTabBarSelection(tabBar, item);
        return;
    }
    if (recognizer.state == UIGestureRecognizerStateChanged) {
        YTPivotBarItemView *item = MaxMusicTabItemAtPoint(tabBar, [recognizer locationInView:tabBar]);
        YTPivotBarItemView *current = objc_getAssociatedObject(tabBar, MaxMusicTabBarCurrentItemKey);
        if (item && item != current) {
            objc_setAssociatedObject(tabBar, MaxMusicTabBarCurrentItemKey, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(tabBar, MaxMusicTabBarDidSwitchKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            MaxMusicAnimateTabBarSelection(tabBar, item);
            UISelectionFeedbackGenerator *feedback = [UISelectionFeedbackGenerator new];
            [feedback selectionChanged];
            MaxMusicSendTabSelection(item);
        }
        return;
    }
    if (recognizer.state == UIGestureRecognizerStateEnded) {
        YTPivotBarItemView *initialItem = objc_getAssociatedObject(tabBar, MaxMusicTabBarInitialItemKey);
        BOOL didSwitch = [objc_getAssociatedObject(tabBar, MaxMusicTabBarDidSwitchKey) boolValue];
        if (initialItem && !didSwitch) MaxMusicSendTabSelection(initialItem);
    }
    MaxMusicResetTabBarSelection(tabBar);
    objc_setAssociatedObject(tabBar, MaxMusicTabBarInitialItemKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tabBar, MaxMusicTabBarCurrentItemKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tabBar, MaxMusicTabBarDidSwitchKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void MaxMusicConfigureTabBarGesture(UIView *tabBar) {
    UILongPressGestureRecognizer *recognizer = objc_getAssociatedObject(tabBar, MaxMusicTabBarGestureKey);
    if (!recognizer) {
        recognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:nil action:nil];
        MaxMusicTabBarGestureTarget *target = [MaxMusicTabBarGestureTarget new];
        [recognizer addTarget:target action:@selector(handleGesture:)];
        objc_setAssociatedObject(tabBar, MaxMusicTabBarGestureTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        recognizer.minimumPressDuration = 0.36;
        recognizer.allowableMovement = 28.0;
        recognizer.cancelsTouchesInView = YES;
        recognizer.delaysTouchesBegan = NO;
        recognizer.enabled = NO;
        objc_setAssociatedObject(tabBar, MaxMusicTabBarGestureKey, recognizer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tabBar addGestureRecognizer:recognizer];
    }
    recognizer.enabled = MaxMusicLiquidGlassIsEnabled();
}
static BOOL MaxMusicViewHasAncestorNamed(UIView *view, NSString *className) {
    UIView *ancestor = view.superview;
    while (ancestor) {
        if ([NSStringFromClass(ancestor.class) isEqualToString:className]) return YES;
        ancestor = ancestor.superview;
    }
    return NO;
}
static void MaxMusicApplyGlassToButton(UIButton *button) {
    CGFloat radius = button.layer.cornerRadius;
    if (radius <= 0) radius = MIN(CGRectGetHeight(button.bounds) * 0.5, 22.0);
    MaxMusicApplyNativeGlassToView(button, radius, nil, YES);
}
static void MaxMusicRefreshGlassTree(UIView *view) {
    NSString *className = NSStringFromClass(view.class);
    if ([className isEqualToString:@"YTPivotBarView"]) {
        MaxMusicConfigureTabBarGesture(view);
    } else if ([className isEqualToString:@"YTPivotBarItemView"]) {
        YTPivotBarItemView *item = (YTPivotBarItemView *)view;
        if (item.navigationButton) MaxMusicApplyGlassToButton(item.navigationButton);
    } else if ([className isEqualToString:@"YTMOfflineMiniPlayerView"]) {
        MaxMusicApplyNativeGlassToView(view, view.layer.cornerRadius, nil, YES);
    } else if ([view isKindOfClass:[UIButton class]] &&
               (MaxMusicViewHasAncestorNamed(view, @"YTMPlayerControlsView") ||
                MaxMusicViewHasAncestorNamed(view, @"YTMOfflinePlayerViewController") ||
                MaxMusicViewHasAncestorNamed(view, @"YTMOfflineMiniPlayerView"))) {
        MaxMusicApplyGlassToButton((UIButton *)view);
    } else if ([view isKindOfClass:[UITextField class]] && MaxMusicViewHasAncestorNamed(view, @"YTMDownloads")) {
        MaxMusicApplyNativeGlassToView(view, 14.0, nil, YES);
    }
    for (UIView *subview in [view.subviews copy]) MaxMusicRefreshGlassTree(subview);
}
%hook YTPivotBarView
- (void)layoutSubviews { %orig; MaxMusicRefreshGlassTree(self); }
%end
%hook YTMPlayerControlsView
- (void)layoutSubviews { %orig; MaxMusicRefreshGlassTree(self); }
%end
%hook YTMOfflineMiniPlayerView
- (void)layoutSubviews { %orig; MaxMusicRefreshGlassTree(self); }
%end
%ctor {
    [[NSNotificationCenter defaultCenter] addObserverForName:@"MaxMusicLiquidGlassChanged" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        for (UIWindow *window in [[UIApplication sharedApplication] windows]) MaxMusicRefreshGlassTree(window);
    }];
}
