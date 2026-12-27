#import <objc/runtime.h>
#import <objc/message.h>
#import <math.h>
#import <UIKit/UIKit.h>
#import "Headers/YTPivotBarView.h"
#import "Headers/YTPivotBarItemView.h"
#import "Player/YTMOfflineMiniPlayerView.h"
#import "Utils/MaxMusicGlassEffect.h"

// MaxMusic keeps the native Liquid Glass treatment limited to navigation chrome:
// the bottom tab bar, compact players and small buttons in the navigation header.
static const void *MaxMusicTabBarGlassKey = &MaxMusicTabBarGlassKey;
static const void *MaxMusicTabBarSelectionPillKey = &MaxMusicTabBarSelectionPillKey;
static const void *MaxMusicTabBarOriginalBackgroundKey = &MaxMusicTabBarOriginalBackgroundKey;
static const void *MaxMusicTabBarOriginalBlurHiddenKey = &MaxMusicTabBarOriginalBlurHiddenKey;
static const void *MaxMusicTabItemBranchOriginalBackgroundKey = &MaxMusicTabItemBranchOriginalBackgroundKey;
static const void *MaxMusicTabItemBranchOriginalOpaqueKey = &MaxMusicTabItemBranchOriginalOpaqueKey;
static const void *MaxMusicTabItemSelectedKey = &MaxMusicTabItemSelectedKey;


// Tab-bar interaction follows the YTMACE approach (itzzace/ytmace):
// a zero-duration long press observes the whole bar, native tab touches are
// always cancelled to suppress YouTube's circular highlight, and navigation
// happens once on release through YouTube's pivot-bar controller.
static const void *MaxMusicTabBarGestureKey = &MaxMusicTabBarGestureKey;
static const void *MaxMusicTabBarGestureHandlerKey = &MaxMusicTabBarGestureHandlerKey;
static const void *MaxMusicTabBarFlexInteractionKey = &MaxMusicTabBarFlexInteractionKey;
static const void *MaxMusicTabItemOriginalFrameKey = &MaxMusicTabItemOriginalFrameKey;
static const void *MaxMusicNavigationRowGlassKey = &MaxMusicNavigationRowGlassKey;
static const void *MaxMusicNavigationRowOriginalBackgroundKey = &MaxMusicNavigationRowOriginalBackgroundKey;
static const void *MaxMusicNavigationControlQuietKey = &MaxMusicNavigationControlQuietKey;
static const void *MaxMusicNavigationControlOriginalBackgroundKey = &MaxMusicNavigationControlOriginalBackgroundKey;
static const void *MaxMusicNavigationControlOriginalLayerBackgroundKey = &MaxMusicNavigationControlOriginalLayerBackgroundKey;
static const void *MaxMusicNavigationControlOriginalEnabledBackgroundKey = &MaxMusicNavigationControlOriginalEnabledBackgroundKey;
static const void *MaxMusicNavigationFeedbackOriginalHiddenKey = &MaxMusicNavigationFeedbackOriginalHiddenKey;
static const void *MaxMusicNavigationFeedbackOriginalAlphaKey = &MaxMusicNavigationFeedbackOriginalAlphaKey;

// Per-button glass for the header icon buttons (notifications, account...), ported from the
// "glass inside button" treatment of YTMACE's top bar.
static const void *MaxMusicHeaderButtonGlassKey = &MaxMusicHeaderButtonGlassKey;
static const void *MaxMusicHeaderButtonFlexKey = &MaxMusicHeaderButtonFlexKey;
static const void *MaxMusicHeaderButtonClipKey = &MaxMusicHeaderButtonClipKey;
static const void *MaxMusicHeaderButtonFlagKey = &MaxMusicHeaderButtonFlagKey;

@interface YTMNavigationBarView : UIView
@end

static void MaxMusicRefreshGlassTree(UIView *view);
static void MaxMusicSilenceButtonInk(UIView *button);
static void MaxMusicRestoreButtonInk(UIView *button);
static void MaxMusicApplyTabBarGlass(UIView *tabBar);
static void MaxMusicRestoreNavigationFeedback(UIView *view);
static YTPivotBarItemView *MaxMusicSelectedTabItem(UIView *tabBar);

static void MaxMusicCollectTabItems(UIView *view, NSMutableArray<YTPivotBarItemView *> *items) {
    Class itemClass = NSClassFromString(@"YTPivotBarItemView");
    if (itemClass && [view isKindOfClass:itemClass]) {
        [items addObject:(YTPivotBarItemView *)view];
        return;
    }
    for (UIView *child in view.subviews) MaxMusicCollectTabItems(child, items);
}

static NSArray<YTPivotBarItemView *> *MaxMusicSortedTabItems(UIView *tabBar) {
    NSMutableArray<YTPivotBarItemView *> *items = [NSMutableArray array];
    MaxMusicCollectTabItems(tabBar, items);
    NSIndexSet *hidden = [items indexesOfObjectsPassingTest:^BOOL(YTPivotBarItemView *item, NSUInteger idx, BOOL *stop) {
        return item.hidden || CGRectGetWidth(item.bounds) <= 0.0;
    }];
    [items removeObjectsAtIndexes:hidden];
    [items sortUsingComparator:^NSComparisonResult(YTPivotBarItemView *left, YTPivotBarItemView *right) {
        CGFloat a = CGRectGetMinX([left convertRect:left.bounds toView:tabBar]);
        CGFloat b = CGRectGetMinX([right convertRect:right.bounds toView:tabBar]);
        return a < b ? NSOrderedAscending : (a > b ? NSOrderedDescending : NSOrderedSame);
    }];
    return items;
}

// YTMACE's measured tab geometry: 94pt buttons on an 86pt pitch, with a
// proportional compact layout when all tabs cannot fit inside the glass.
static void MaxMusicTabGeometry(CGRect glass, NSUInteger count, CGFloat *start, CGFloat *step, CGFloat *overlap) {
    CGFloat room = CGRectGetWidth(glass) - 8.0;
    CGFloat pitch = 86.0;
    CGFloat spill = 8.0;
    if (count > 1 && 86.0 * (CGFloat)(count - 1) + 94.0 > room + 0.5) {
        pitch = room / ((CGFloat)count - 1.0 + 1.12);
        spill = pitch * 0.12;
    } else if (count > 0 && 86.0 * (CGFloat)(count - 1) + 94.0 < room - 0.5) {
        pitch = (room - 8.0) / (CGFloat)count;
    }
    if (start) *start = CGRectGetMinX(glass) + 4.0;
    if (step) *step = pitch;
    if (overlap) *overlap = spill;
}

static YTPivotBarItemView *MaxMusicTabItemNearX(UIView *tabBar, CGFloat x) {
    NSArray<YTPivotBarItemView *> *items = MaxMusicSortedTabItems(tabBar);
    UIView *glass = objc_getAssociatedObject(tabBar, MaxMusicTabBarGlassKey);
    if (items.count == 0 || glass == nil) return nil;
    CGFloat start = 0.0, step = 0.0, overlap = 0.0;
    MaxMusicTabGeometry(glass.frame, items.count, &start, &step, &overlap);
    NSInteger index = step > 0.0 ? (NSInteger)floor((x - start - overlap * 0.5) / step) : 0;
    index = MAX(0, MIN((NSInteger)items.count - 1, index));
    return items[(NSUInteger)index];
}

static CGRect MaxMusicPillFrameForItem(UIView *tabBar, UIView *glass, UIView *item) {
    NSArray<YTPivotBarItemView *> *items = MaxMusicSortedTabItems(tabBar);
    NSUInteger index = [items indexOfObject:(id)item];
    CGFloat left = CGRectGetMinX([item convertRect:item.bounds toView:tabBar]) + 2.0;
    CGFloat right = CGRectGetMaxX([item convertRect:item.bounds toView:tabBar]) - 2.0;
    if (index != NSNotFound) {
        CGFloat start = 0.0, step = 0.0, overlap = 0.0;
        MaxMusicTabGeometry(glass.frame, items.count, &start, &step, &overlap);
        left = start + step * (CGFloat)index;
        right = left + step + overlap;
    }
    left = MAX(left, CGRectGetMinX(glass.frame) + 4.0);
    right = MIN(right, CGRectGetMaxX(glass.frame) - 4.0);
    return CGRectMake(left, CGRectGetMinY(glass.frame) + 4.0,
                      MAX(right - left, 20.0), CGRectGetHeight(glass.frame) - 8.0);
}

static void MaxMusicLayoutItemsInGlass(UIView *tabBar, CGRect glassFrame) {
    NSArray<YTPivotBarItemView *> *items = MaxMusicSortedTabItems(tabBar);
    if (items.count == 0) return;
    CGFloat start = 0.0, step = 0.0, overlap = 0.0;
    MaxMusicTabGeometry(glassFrame, items.count, &start, &step, &overlap);
    for (NSUInteger index = 0; index < items.count; index++) {
        YTPivotBarItemView *item = items[index];
        if (!objc_getAssociatedObject(item, MaxMusicTabItemOriginalFrameKey)) {
            objc_setAssociatedObject(item, MaxMusicTabItemOriginalFrameKey,
                                     [NSValue valueWithCGRect:item.frame], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CGRect current = [item convertRect:item.bounds toView:tabBar];
        CGRect target = CGRectMake(start + overlap * 0.5 + step * (CGFloat)index,
                                   CGRectGetMidY(glassFrame) - CGRectGetHeight(current) * 0.5,
                                   step, CGRectGetHeight(current));
        CGRect local = [tabBar convertRect:target toView:item.superview];
        if (!CGRectEqualToRect(CGRectIntegral(item.frame), CGRectIntegral(local))) item.frame = local;
    }
}

static void MaxMusicSetLensLifted(UIView *lens, BOOL lifted, BOOL animated,
                                  dispatch_block_t alongside, void (^completion)(BOOL)) {
    SEL selector = NSSelectorFromString(@"setLifted:animated:alongsideAnimations:completion:");
    if ([lens respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL, BOOL, id, id))objc_msgSend)(lens, selector, lifted, animated, alongside, completion);
    } else {
        [UIView animateWithDuration:animated ? 0.25 : 0.0 animations:alongside completion:completion];
    }
}

static BOOL MaxMusicViewContainsTabItem(UIView *view) {
    NSMutableArray<YTPivotBarItemView *> *items = [NSMutableArray array];
    MaxMusicCollectTabItems(view, items);
    return items.count > 0;
}

static void MaxMusicPrepareTabItemBranches(UIView *tabBar, UIView *glass, UIView *pill) {
    for (UIView *branch in tabBar.subviews.copy) {
        if (branch == glass || branch == pill || !MaxMusicViewContainsTabItem(branch)) continue;
        if (!objc_getAssociatedObject(branch, MaxMusicTabItemBranchOriginalBackgroundKey)) {
            objc_setAssociatedObject(branch, MaxMusicTabItemBranchOriginalBackgroundKey,
                                     branch.backgroundColor ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(branch, MaxMusicTabItemBranchOriginalOpaqueKey,
                                     @(branch.opaque), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        branch.backgroundColor = UIColor.clearColor;
        branch.opaque = NO;
    }
}

static void MaxMusicRestoreTabItemBranches(UIView *tabBar) {
    for (UIView *branch in tabBar.subviews.copy) {
        id background = objc_getAssociatedObject(branch, MaxMusicTabItemBranchOriginalBackgroundKey);
        NSNumber *opaque = objc_getAssociatedObject(branch, MaxMusicTabItemBranchOriginalOpaqueKey);
        if (background == nil) continue;
        branch.backgroundColor = background == [NSNull null] ? nil : background;
        if (opaque != nil) branch.opaque = opaque.boolValue;
        objc_setAssociatedObject(branch, MaxMusicTabItemBranchOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(branch, MaxMusicTabItemBranchOriginalOpaqueKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static YTPivotBarItemView *MaxMusicSelectedTabItem(UIView *tabBar) {
    NSArray<YTPivotBarItemView *> *items = MaxMusicSortedTabItems(tabBar);
    for (YTPivotBarItemView *item in items) {
        if ([objc_getAssociatedObject(item, MaxMusicTabItemSelectedKey) boolValue]) return item;
    }
    for (YTPivotBarItemView *item in items) {
        if (item.navigationButton.selected) return item;
    }
    return nil;
}

static UIVisualEffectView *MaxMusicCreateTabBarGlass(void) {
    UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, nil, NO);
    SEL interactive = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactive]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactive, YES);
    }
    if (effect == nil) return nil;
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    glass.backgroundColor = UIColor.clearColor;
    glass.clipsToBounds = NO;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    return glass;
}

static UIView *MaxMusicCreateSelectionPill(UIView *tabBar) {
    Class lensClass = NSClassFromString(@"_UILiquidLensView");
    SEL initSelector = NSSelectorFromString(@"initWithRestingBackground:");
    Class selectionClass = NSClassFromString(@"_UITabSelectionView");
    UIView *resting = selectionClass != Nil ? [selectionClass new] : [UIView new];
    if (lensClass == Nil || ![lensClass instancesRespondToSelector:initSelector]) {
        resting.layer.cornerCurve = kCACornerCurveContinuous;
        resting.userInteractionEnabled = NO;
        return resting;
    }
    UIView *lens = ((id (*)(id, SEL, id))objc_msgSend)([lensClass alloc], initSelector, resting);
    if (![lens isKindOfClass:UIView.class]) return resting;
    SEL liftedContainer = NSSelectorFromString(@"setLiftedContainerView:");
    if ([lens respondsToSelector:liftedContainer]) ((void (*)(id, SEL, id))objc_msgSend)(lens, liftedContainer, tabBar);
    SEL contentMode = NSSelectorFromString(@"setLiftedContentMode:");
    if ([lens respondsToSelector:contentMode]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(lens, contentMode, 1);
    SEL style = NSSelectorFromString(@"setStyle:");
    if ([lens respondsToSelector:style]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(lens, style, 1);
    SEL warps = NSSelectorFromString(@"setWarpsContentBelow:");
    if ([lens respondsToSelector:warps]) ((void (*)(id, SEL, BOOL))objc_msgSend)(lens, warps, YES);
    lens.userInteractionEnabled = YES;
    lens.layer.cornerCurve = kCACornerCurveContinuous;
    return lens;
}

static void (*MaxMusicOriginalFlexShowGlow)(id, SEL, CGPoint);
static BOOL MaxMusicViewUsesUnifiedGlass(UIView *view) {
    for (UIView *node = view; node != nil; node = node.superview) {
        if ([objc_getAssociatedObject(node, MaxMusicHeaderButtonFlagKey) boolValue]) return YES;
        NSString *name = NSStringFromClass(node.class);
        if ([name isEqualToString:@"YTPivotBarView"] ||
            [name isEqualToString:@"YTInlinePlayerBarContainerView"] ||
            [name isEqualToString:@"YTMOfflineMiniPlayerView"] ||
            [name isEqualToString:@"YTRightNavigationButtons"] ||
            [name isEqualToString:@"YTLeftNavigationButtons"]) return YES;
    }
    return NO;
}

static void MaxMusicFlexShowGlow(id interaction, SEL selector, CGPoint point) {
    UIView *view = [(id<UIInteraction>)interaction view];
    // The glass itself supplies the press response; suppress UIKit's extra
    // per-control circular glow on tabs, the compact player and header buttons.
    if (MaxMusicViewUsesUnifiedGlass(view)) return;
    if (MaxMusicOriginalFlexShowGlow != NULL) MaxMusicOriginalFlexShowGlow(interaction, selector, point);
}

static void MaxMusicSkipTabBarFlexGlow(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class flexClass = NSClassFromString(@"_UIFlexInteraction");
        Method method = flexClass ? class_getInstanceMethod(flexClass, NSSelectorFromString(@"showGlowAt:")) : NULL;
        if (method == NULL) return;
        MaxMusicOriginalFlexShowGlow = (void (*)(id, SEL, CGPoint))method_getImplementation(method);
        method_setImplementation(method, (IMP)MaxMusicFlexShowGlow);
    });
}

static void MaxMusicMoveFlexInteractionToBar(UIView *bar, UIVisualEffectView *glass) {
    __weak UIView *weakBar = bar;
    __weak UIVisualEffectView *weakGlass = glass;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *strongBar = weakBar;
        UIVisualEffectView *strongGlass = weakGlass;
        if (strongBar == nil || strongGlass == nil || !MaxMusicLiquidGlassIsEnabled() ||
            strongGlass.superview != strongBar) return;
        for (id<UIInteraction> interaction in strongGlass.interactions.copy) {
            if (![NSStringFromClass([(NSObject *)interaction class]) containsString:@"Flex"]) continue;
            // Not moved to the bar: when the press gesture cancels its touches, the native flex
            // interaction can stay enlarged. MaxMusicAnimateTabBarPress does the stretch instead.
            [strongGlass removeInteraction:interaction];
        }
    });
}

static void MaxMusicRestoreFlexInteraction(UIView *bar, UIVisualEffectView *glass) {
    id<UIInteraction> interaction = objc_getAssociatedObject(bar, MaxMusicTabBarFlexInteractionKey);
    if (interaction != nil) {
        [bar removeInteraction:interaction];
        if (glass != nil) [glass addInteraction:interaction];
        objc_setAssociatedObject(bar, MaxMusicTabBarFlexInteractionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void MaxMusicSelectPivotItem(YTPivotBarItemView *item) {
    if (item == nil) return;
    id controller = nil;
    id renderer = nil;
    @try { controller = [item valueForKey:@"delegate"]; } @catch (__unused NSException *exception) {}
    @try { renderer = [item valueForKey:@"renderer"]; } @catch (__unused NSException *exception) {}
    NSString *identifier = nil;
    @try { identifier = [renderer valueForKey:@"pivotIdentifier"]; } @catch (__unused NSException *exception) {}
    SEL didTap = NSSelectorFromString(@"didTapItemWithRenderer:");
    if (renderer != nil && [controller respondsToSelector:didTap]) {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, didTap, renderer);
        return;
    }
    UIResponder *responder = item;
    while (responder != nil) {
        SEL lookup = NSSelectorFromString(@"pivotBarItemForIdentifier:");
        if ([responder respondsToSelector:lookup] && [identifier isKindOfClass:NSString.class]) {
            id resolved = ((id (*)(id, SEL, id))objc_msgSend)(responder, lookup, identifier);
            if (resolved != nil && [responder respondsToSelector:didTap]) {
                ((void (*)(id, SEL, id))objc_msgSend)(responder, didTap, resolved);
                return;
            }
            SEL select = NSSelectorFromString(@"selectItemWithPivotIdentifier:");
            if ([responder respondsToSelector:select]) {
                ((void (*)(id, SEL, id))objc_msgSend)(responder, select, identifier);
                return;
            }
        }
        responder = responder.nextResponder;
    }
    if (item.navigationButton.enabled) [item.navigationButton sendActionsForControlEvents:UIControlEventTouchUpInside];
}

@interface MaxMusicTabBarGestureHandler : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) YTPivotBarItemView *touchedItem;
@property (nonatomic, assign) CGFloat startX;
@property (nonatomic, assign) CGFloat anchorX;
@property (nonatomic, assign) CGSize pillSize;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) NSUInteger pressGeneration;
@property (nonatomic, assign) BOOL lensAnimating;
- (void)handlePress:(UILongPressGestureRecognizer *)gesture;
@end

// Grow on press, bounce back on release. Only the layer's sublayerTransform is animated: the bar's
// frame and transform stay untouched, so YouTube's own layout cannot produce odd jumps.
static const void *MaxMusicTabBarPressedKey = &MaxMusicTabBarPressedKey;

static void MaxMusicAnimateTabBarPress(UIView *bar, BOOL pressed) {
    if ([objc_getAssociatedObject(bar, MaxMusicTabBarPressedKey) boolValue] == pressed) return;
    objc_setAssociatedObject(bar, MaxMusicTabBarPressedKey, @(pressed), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    CALayer *layer = bar.layer;
    CALayer *shown = layer.presentationLayer ?: layer;
    CATransform3D target = pressed ? CATransform3DMakeScale(1.03, 1.03, 1.0) : CATransform3DIdentity;
    CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:@"sublayerTransform"];
    spring.fromValue = [NSValue valueWithCATransform3D:shown.sublayerTransform];
    spring.toValue = [NSValue valueWithCATransform3D:target];
    spring.damping = pressed ? 22.0 : 14.0;
    spring.stiffness = 300.0;
    spring.duration = spring.settlingDuration;
    layer.sublayerTransform = target;
    [layer addAnimation:spring forKey:@"maxmusicPress"];
}

@implementation MaxMusicTabBarGestureHandler

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    UIView *bar = gesture.view;
    UIView *glass = objc_getAssociatedObject(bar, MaxMusicTabBarGlassKey);
    if (glass == nil) return NO;
    CGPoint point = [gesture locationInView:bar];
    if (!CGRectContainsPoint(glass.frame, point)) return NO;
    for (UIView *child in bar.subviews) {
        if (![NSStringFromClass(child.class) isEqualToString:@"YTInlinePlayerBarContainerView"] || child.hidden) continue;
        CGPoint local = [bar convertPoint:point toView:child];
        if (CGRectContainsPoint(child.bounds, local)) return NO;
    }
    YTPivotBarItemView *touched = MaxMusicTabItemNearX(bar, point.x);
    // Always consume the native tab-button touch. We perform selection ourselves
    // on release, so YouTube cannot draw its own circular touch highlight.
    gesture.cancelsTouchesInView = YES;
    return touched != nil;
}

- (void)handlePress:(UILongPressGestureRecognizer *)gesture {
    UIView *bar = gesture.view;
    UIVisualEffectView *glass = objc_getAssociatedObject(bar, MaxMusicTabBarGlassKey);
    UIView *lens = objc_getAssociatedObject(bar, MaxMusicTabBarSelectionPillKey);
    if (bar == nil || glass == nil || lens == nil) return;
    CGPoint point = [gesture locationInView:bar];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.touchedItem = MaxMusicTabItemNearX(bar, point.x);
        if (self.touchedItem == nil) return;
        MaxMusicAnimateTabBarPress(bar, YES);
        self.startX = point.x;
        self.dragging = NO;
        CGRect resting = MaxMusicPillFrameForItem(bar, glass, self.touchedItem);
        self.anchorX = CGRectGetWidth(resting) > 0.0
            ? MAX(0.0, MIN(1.0, (point.x - CGRectGetMinX(resting)) / CGRectGetWidth(resting))) : 0.5;
        UIView *host = lens.superview ?: glass.contentView;
        CGRect local = [bar convertRect:resting toView:host];
        self.pillSize = local.size;
        NSUInteger generation = ++self.pressGeneration;
        CGSize liftedSize = CGSizeMake(self.pillSize.width + 16.0, self.pillSize.height + 16.0);
        self.lensAnimating = YES;
        lens.hidden = NO;
        lens.bounds = CGRectMake(0, 0, self.pillSize.width, self.pillSize.height);
        lens.center = CGPointMake(CGRectGetMidX(local), CGRectGetMidY(local));
        MaxMusicSetLensLifted(lens, YES, YES, ^{
            if (self.pressGeneration == generation) {
                lens.bounds = CGRectMake(0, 0, liftedSize.width, liftedSize.height);
            }
        }, nil);
        return;
    }
    if (gesture.state == UIGestureRecognizerStateChanged) {
        if (!self.dragging && fabs(point.x - self.startX) > 4.0) self.dragging = YES;
        CGFloat width = MAX(20.0, self.pillSize.width);
        CGFloat clamped = MAX(CGRectGetMinX(glass.frame) + width * self.anchorX,
                              MIN(point.x, CGRectGetMaxX(glass.frame) - width * (1.0 - self.anchorX)));
        CGFloat centerX = clamped - width * self.anchorX + width * 0.5;
        CGPoint center = [bar convertPoint:CGPointMake(centerX, CGRectGetMidY(glass.frame)) toView:lens.superview ?: bar];
        [UIView animateWithDuration:0.12 delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut
                         animations:^{ lens.center = center; } completion:nil];
        return;
    }
    if (gesture.state != UIGestureRecognizerStateEnded && gesture.state != UIGestureRecognizerStateCancelled &&
        gesture.state != UIGestureRecognizerStateFailed) return;
    MaxMusicAnimateTabBarPress(bar, NO);
    YTPivotBarItemView *target = self.dragging ? MaxMusicTabItemNearX(bar, point.x) : self.touchedItem;
    if (gesture.state == UIGestureRecognizerStateCancelled) target = MaxMusicSelectedTabItem(bar);
    CGRect targetFrame = target != nil ? MaxMusicPillFrameForItem(bar, glass, target) : CGRectZero;
    UIView *host = lens.superview ?: glass.contentView;
    CGRect localTarget = target != nil ? [bar convertRect:targetFrame toView:host] : lens.frame;
    CGSize restingSize = localTarget.size;
    CGPoint restingCenter = CGPointMake(CGRectGetMidX(localTarget), CGRectGetMidY(localTarget));
    NSUInteger generation = self.pressGeneration;
    MaxMusicSetLensLifted(lens, NO, YES, ^{
        if (self.pressGeneration != generation) return;
        lens.bounds = CGRectMake(0, 0, restingSize.width, restingSize.height);
        lens.center = restingCenter;
    }, ^(__unused BOOL finished) {
        // Only the latest press may commit its resting geometry. This prevents a
        // late completion from an older gesture from restoring stale dimensions.
        if (self.pressGeneration != generation) return;
        lens.bounds = CGRectMake(0, 0, restingSize.width, restingSize.height);
        lens.center = restingCenter;
        self.lensAnimating = NO;
    });
    if (target != nil && gesture.state == UIGestureRecognizerStateEnded) {
        // Forward even a tap on the already-selected tab: YouTube uses that
        // path for its native reselect behavior (for example, returning to top).
        MaxMusicSelectPivotItem(target);
    }
    self.touchedItem = nil;
    self.dragging = NO;
}

@end

static void MaxMusicConfigureTabBarGesture(UIView *tabBar) {
    UILongPressGestureRecognizer *recognizer = objc_getAssociatedObject(tabBar, MaxMusicTabBarGestureKey);
    MaxMusicTabBarGestureHandler *handler = objc_getAssociatedObject(tabBar, MaxMusicTabBarGestureHandlerKey);
    if (recognizer == nil) {
        handler = [MaxMusicTabBarGestureHandler new];
        recognizer = [[UILongPressGestureRecognizer alloc] initWithTarget:handler action:@selector(handlePress:)];
        recognizer.minimumPressDuration = 0.0;
        recognizer.allowableMovement = CGFLOAT_MAX;
        recognizer.cancelsTouchesInView = YES;
        // With a zero-duration press the recognizer fires one run-loop turn AFTER the tab
        // button has already received touchesBegan, which is what starts YouTube's own
        // circular ripple. Holding back the touch-down means the button never starts it.
        recognizer.delaysTouchesBegan = YES;
        recognizer.delaysTouchesEnded = NO;
        recognizer.delegate = handler;
        [tabBar addGestureRecognizer:recognizer];
        objc_setAssociatedObject(tabBar, MaxMusicTabBarGestureKey, recognizer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(tabBar, MaxMusicTabBarGestureHandlerKey, handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    recognizer.enabled = MaxMusicLiquidGlassIsEnabled();
}

static void MaxMusicRestoreTabBar(UIView *tabBar) {
    UIVisualEffectView *glass = objc_getAssociatedObject(tabBar, MaxMusicTabBarGlassKey);
    UIView *lens = objc_getAssociatedObject(tabBar, MaxMusicTabBarSelectionPillKey);
    MaxMusicRestoreFlexInteraction(tabBar, glass);
    [lens removeFromSuperview];
    [glass removeFromSuperview];
    objc_setAssociatedObject(tabBar, MaxMusicTabBarGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(tabBar, MaxMusicTabBarSelectionPillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (YTPivotBarItemView *item in MaxMusicSortedTabItems(tabBar)) {
        MaxMusicRestoreNavigationFeedback(item.navigationButton);
        NSValue *original = objc_getAssociatedObject(item, MaxMusicTabItemOriginalFrameKey);
        if (original != nil) {
            item.frame = original.CGRectValue;
            objc_setAssociatedObject(item, MaxMusicTabItemOriginalFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    MaxMusicRestoreTabItemBranches(tabBar);
    id originalBackground = objc_getAssociatedObject(tabBar, MaxMusicTabBarOriginalBackgroundKey);
    if (originalBackground != nil) {
        tabBar.backgroundColor = originalBackground == [NSNull null] ? nil : originalBackground;
        tabBar.layer.backgroundColor = tabBar.backgroundColor.CGColor;
        objc_setAssociatedObject(tabBar, MaxMusicTabBarOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *blur = [tabBar respondsToSelector:NSSelectorFromString(@"blurView")]
        ? ((id (*)(id, SEL))objc_msgSend)(tabBar, NSSelectorFromString(@"blurView")) : nil;
    NSNumber *wasHidden = objc_getAssociatedObject(tabBar, MaxMusicTabBarOriginalBlurHiddenKey);
    if (blur != nil && wasHidden != nil) blur.hidden = wasHidden.boolValue;
    objc_setAssociatedObject(tabBar, MaxMusicTabBarOriginalBlurHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void MaxMusicApplyTabBarGlass(UIView *tabBar) {
    if (!tabBar || !MaxMusicLiquidGlassIsEnabled() || CGRectIsEmpty(tabBar.bounds)) {
        if (tabBar) MaxMusicRestoreTabBar(tabBar);
        return;
    }
    UIVisualEffectView *glass = objc_getAssociatedObject(tabBar, MaxMusicTabBarGlassKey);
    if (glass == nil) {
        glass = MaxMusicCreateTabBarGlass();
        if (glass == nil) return;
        objc_setAssociatedObject(tabBar, MaxMusicTabBarGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *blur = [tabBar respondsToSelector:NSSelectorFromString(@"blurView")]
        ? ((id (*)(id, SEL))objc_msgSend)(tabBar, NSSelectorFromString(@"blurView")) : nil;
    if (blur != nil && !objc_getAssociatedObject(tabBar, MaxMusicTabBarOriginalBlurHiddenKey)) {
        objc_setAssociatedObject(tabBar, MaxMusicTabBarOriginalBlurHiddenKey, @(blur.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (blur != nil) blur.hidden = YES;
    if (!objc_getAssociatedObject(tabBar, MaxMusicTabBarOriginalBackgroundKey)) {
        objc_setAssociatedObject(tabBar, MaxMusicTabBarOriginalBackgroundKey,
                                 tabBar.backgroundColor ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    tabBar.backgroundColor = UIColor.clearColor;
    tabBar.layer.backgroundColor = UIColor.clearColor.CGColor;
    tabBar.opaque = NO;
    tabBar.clipsToBounds = NO;
    tabBar.layer.masksToBounds = NO;
    if (glass.superview != tabBar) {
        [glass removeFromSuperview];
        [tabBar insertSubview:glass atIndex:0];
    } else {
        [tabBar sendSubviewToBack:glass];
    }
    MaxMusicMoveFlexInteractionToBar(tabBar, glass);

    NSArray<YTPivotBarItemView *> *items = MaxMusicSortedTabItems(tabBar);
    for (YTPivotBarItemView *tabItem in items) MaxMusicSilenceButtonInk(tabItem.navigationButton);
    MaxMusicPrepareTabItemBranches(tabBar, glass, nil);
    CGFloat safeBottom = MAX(0.0, tabBar.safeAreaInsets.bottom);
    CGFloat barHeight = CGRectGetHeight(tabBar.bounds);
    CGFloat itemHeight = MAX(44.0, barHeight - safeBottom - 2.0);
    CGFloat height = MIN(48.0, itemHeight);
    CGFloat bottom = MIN(barHeight - 1.0, barHeight - safeBottom + 4.0);
    CGFloat width = MAX(0.0, CGRectGetWidth(tabBar.bounds) - 42.0);
    if (items.count > 0 && items.count <= 4) width = MIN(width, 86.0 * (CGFloat)items.count + 16.0);
    CGRect frame = CGRectMake((CGRectGetWidth(tabBar.bounds) - width) * 0.5, bottom - height, width, height);
    glass.frame = frame;
    glass.layer.cornerRadius = height * 0.5;
    MaxMusicLayoutItemsInGlass(tabBar, frame);

    UIView *lens = objc_getAssociatedObject(tabBar, MaxMusicTabBarSelectionPillKey);
    if (lens == nil) {
        lens = MaxMusicCreateSelectionPill(tabBar);
        if (lens == nil) return;
        objc_setAssociatedObject(tabBar, MaxMusicTabBarSelectionPillKey, lens, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    glass.contentView.clipsToBounds = NO;
    if (lens.superview != glass.contentView) {
        [lens removeFromSuperview];
        [glass.contentView addSubview:lens];
    }
    YTPivotBarItemView *selected = MaxMusicSelectedTabItem(tabBar);
    UILongPressGestureRecognizer *gesture = objc_getAssociatedObject(tabBar, MaxMusicTabBarGestureKey);
    MaxMusicTabBarGestureHandler *gestureHandler = objc_getAssociatedObject(tabBar, MaxMusicTabBarGestureHandlerKey);
    BOOL lensBusy = gestureHandler.lensAnimating ||
        (gesture != nil && gesture.state != UIGestureRecognizerStatePossible &&
         gesture.state != UIGestureRecognizerStateFailed);
    if (selected == nil || selected.hidden || CGRectIsEmpty(selected.bounds)) {
        lens.hidden = YES;
    } else if (!lensBusy) {
        CGRect target = MaxMusicPillFrameForItem(tabBar, glass, selected);
        CGRect local = [tabBar convertRect:target toView:glass.contentView];
        lens.hidden = NO;
        lens.bounds = CGRectMake(0, 0, CGRectGetWidth(local), CGRectGetHeight(local));
        lens.center = CGPointMake(CGRectGetMidX(local), CGRectGetMidY(local));
    }
    MaxMusicConfigureTabBarGesture(tabBar);
}

static void MaxMusicCollectNavigationControls(UIView *view, NSMutableArray<UIControl *> *controls) {
    for (UIView *child in view.subviews) {
        if (child.hidden || child.alpha <= 0.01 || CGRectIsEmpty(child.bounds)) continue;
        if ([child isKindOfClass:UIControl.class]) {
            [controls addObject:(UIControl *)child];
            continue;
        }
        MaxMusicCollectNavigationControls(child, controls);
    }
}

static void MaxMusicHideNavigationFeedbackView(UIView *view, BOOL hide) {
    if (view == nil) return;
    if (hide) {
        if (!objc_getAssociatedObject(view, MaxMusicNavigationFeedbackOriginalHiddenKey)) {
            objc_setAssociatedObject(view, MaxMusicNavigationFeedbackOriginalHiddenKey, @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!objc_getAssociatedObject(view, MaxMusicNavigationFeedbackOriginalAlphaKey)) {
            objc_setAssociatedObject(view, MaxMusicNavigationFeedbackOriginalAlphaKey, @(view.alpha),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.alpha = 0.0;
        return;
    }
    NSNumber *wasHidden = objc_getAssociatedObject(view, MaxMusicNavigationFeedbackOriginalHiddenKey);
    NSNumber *wasAlpha = objc_getAssociatedObject(view, MaxMusicNavigationFeedbackOriginalAlphaKey);
    if (wasHidden != nil) view.hidden = wasHidden.boolValue;
    if (wasAlpha != nil) view.alpha = wasAlpha.doubleValue;
    objc_setAssociatedObject(view, MaxMusicNavigationFeedbackOriginalHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, MaxMusicNavigationFeedbackOriginalAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// YouTube Music buttons are Material (MDC) buttons: a tap draws an "ink" ripple circle from the
// touch point, plus a highlight/feedback layer. Both are what the user sees as the native circle.
// Everything changed here is remembered, so turning Liquid Glass off restores the native look.
static const void *MaxMusicButtonOriginalInkColorKey = &MaxMusicButtonOriginalInkColorKey;
static const void *MaxMusicButtonOriginalRippleColorKey = &MaxMusicButtonOriginalRippleColorKey;

static void MaxMusicSilenceButtonInk(UIView *button) {
    if (button == nil) return;
    NSArray *colorProperties = @[@[@"inkColor", @"setInkColor:", [NSValue valueWithPointer:MaxMusicButtonOriginalInkColorKey]],
                                 @[@"rippleColor", @"setRippleColor:", [NSValue valueWithPointer:MaxMusicButtonOriginalRippleColorKey]]];
    for (NSArray *entry in colorProperties) {
        SEL getter = NSSelectorFromString(entry[0]);
        SEL setter = NSSelectorFromString(entry[1]);
        const void *key = [(NSValue *)entry[2] pointerValue];
        if (![button respondsToSelector:setter]) continue;
        if (objc_getAssociatedObject(button, key) == nil) {
            id original = [button respondsToSelector:getter] ? ((id (*)(id, SEL))objc_msgSend)(button, getter) : nil;
            objc_setAssociatedObject(button, key, original ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        ((void (*)(id, SEL, id))objc_msgSend)(button, setter, UIColor.clearColor);
    }
    for (NSString *key in @[@"inkView", @"_inkView", @"rippleView", @"_rippleView", @"_touchFeedbackView", @"_hitTargetBorderView"]) {
        id feedback = nil;
        @try { feedback = [button valueForKey:key]; } @catch (__unused NSException *exception) {}
        if ([feedback isKindOfClass:UIView.class]) MaxMusicHideNavigationFeedbackView(feedback, YES);
    }
    for (UIView *subview in button.subviews) {
        NSString *name = NSStringFromClass(subview.class);
        if ([name containsString:@"Ink"] || [name containsString:@"Ripple"]) MaxMusicHideNavigationFeedbackView(subview, YES);
    }
}

static void MaxMusicRestoreButtonInk(UIView *button) {
    NSArray *colorProperties = @[@[@"setInkColor:", [NSValue valueWithPointer:MaxMusicButtonOriginalInkColorKey]],
                                 @[@"setRippleColor:", [NSValue valueWithPointer:MaxMusicButtonOriginalRippleColorKey]]];
    for (NSArray *entry in colorProperties) {
        const void *key = [(NSValue *)entry[1] pointerValue];
        id original = objc_getAssociatedObject(button, key);
        SEL setter = NSSelectorFromString(entry[0]);
        if (original == nil || ![button respondsToSelector:setter]) continue;
        ((void (*)(id, SEL, id))objc_msgSend)(button, setter, original == [NSNull null] ? nil : original);
        objc_setAssociatedObject(button, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void MaxMusicHideNavigationButtonFeedback(UIView *button) {
    if (button == nil) return;
    MaxMusicSilenceButtonInk(button);
    for (UIView *subview in button.subviews) {
        if ([NSStringFromClass(subview.class) isEqualToString:@"_UISystemBackgroundView"]) {
            for (UIView *fill in subview.subviews) {
                CGFloat alpha = fill.backgroundColor != nil ? CGColorGetAlpha(fill.backgroundColor.CGColor) : 0.0;
                if (alpha > 0.0 || fill.layer.borderWidth > 0.0) {
                    if (!objc_getAssociatedObject(fill, MaxMusicNavigationFeedbackOriginalAlphaKey)) {
                        objc_setAssociatedObject(fill, MaxMusicNavigationFeedbackOriginalAlphaKey, @(fill.alpha),
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    fill.alpha = 0.0;
                }
            }
        }
    }
    for (NSString *key in @[@"_touchFeedbackView", @"_inkView", @"_hitTargetBorderView"]) {
        id feedback = nil;
        @try { feedback = [button valueForKey:key]; } @catch (__unused NSException *exception) {}
        if ([feedback isKindOfClass:UIView.class]) MaxMusicHideNavigationFeedbackView(feedback, YES);
    }
}

static void MaxMusicRestoreNavigationFeedback(UIView *view) {
    MaxMusicHideNavigationFeedbackView(view, NO);
    MaxMusicRestoreButtonInk(view);
    for (UIView *child in view.subviews.copy) MaxMusicRestoreNavigationFeedback(child);
}

static void MaxMusicRestoreNavigationControls(UIView *view) {
    for (UIView *child in view.subviews) {
        if ([objc_getAssociatedObject(child, MaxMusicNavigationControlQuietKey) boolValue]) {
            id background = objc_getAssociatedObject(child, MaxMusicNavigationControlOriginalBackgroundKey);
            id layerBackground = objc_getAssociatedObject(child, MaxMusicNavigationControlOriginalLayerBackgroundKey);
            id enabledBackground = objc_getAssociatedObject(child, MaxMusicNavigationControlOriginalEnabledBackgroundKey);
            objc_setAssociatedObject(child, MaxMusicNavigationControlQuietKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalLayerBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalEnabledBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            child.backgroundColor = background == [NSNull null] ? nil : background;
            child.layer.backgroundColor = layerBackground == [NSNull null] ? nil : ((UIColor *)layerBackground).CGColor;
            MaxMusicRestoreNavigationFeedback(child);
            SEL setter = NSSelectorFromString(@"setEnabledBackgroundColor:");
            if ([child respondsToSelector:setter]) {
                id restoredEnabledBackground = enabledBackground == [NSNull null] ? nil : enabledBackground;
                ((void (*)(id, SEL, id))objc_msgSend)(child, setter, restoredEnabledBackground);
            }
        }
        MaxMusicRestoreNavigationControls(child);
    }
}

static void MaxMusicQuietControl(UIControl *child);
static void MaxMusicRestoreControl(UIView *child);

static void MaxMusicQuietNavigationControls(UIView *view) {
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:UIControl.class]) {
            MaxMusicQuietControl((UIControl *)child);
        }
        MaxMusicQuietNavigationControls(child);
    }
}

static void MaxMusicQuietControl(UIControl *child) {
    if (![objc_getAssociatedObject(child, MaxMusicNavigationControlQuietKey) boolValue]) {
        objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalBackgroundKey,
                                 child.backgroundColor ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id layerColor = child.layer.backgroundColor
            ? [UIColor colorWithCGColor:child.layer.backgroundColor] : [NSNull null];
        objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalLayerBackgroundKey,
                                 layerColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id enabledColor = nil;
        SEL getter = NSSelectorFromString(@"enabledBackgroundColor");
        if ([child respondsToSelector:getter]) enabledColor = ((id (*)(id, SEL))objc_msgSend)(child, getter);
        objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalEnabledBackgroundKey,
                                 enabledColor ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(child, MaxMusicNavigationControlQuietKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    child.backgroundColor = UIColor.clearColor;
    child.layer.backgroundColor = UIColor.clearColor.CGColor;
    if ([child isKindOfClass:UIButton.class]) MaxMusicHideNavigationButtonFeedback(child);
    SEL setter = NSSelectorFromString(@"setEnabledBackgroundColor:");
    if ([child respondsToSelector:setter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(child, setter, UIColor.clearColor);
    }
}

static void MaxMusicRestoreControl(UIView *child) {
    if (![objc_getAssociatedObject(child, MaxMusicNavigationControlQuietKey) boolValue]) return;
    id background = objc_getAssociatedObject(child, MaxMusicNavigationControlOriginalBackgroundKey);
    id layerBackground = objc_getAssociatedObject(child, MaxMusicNavigationControlOriginalLayerBackgroundKey);
    id enabledBackground = objc_getAssociatedObject(child, MaxMusicNavigationControlOriginalEnabledBackgroundKey);
    objc_setAssociatedObject(child, MaxMusicNavigationControlQuietKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalLayerBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(child, MaxMusicNavigationControlOriginalEnabledBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    child.backgroundColor = background == [NSNull null] ? nil : background;
    child.layer.backgroundColor = layerBackground == [NSNull null] ? nil : ((UIColor *)layerBackground).CGColor;
    MaxMusicRestoreNavigationFeedback(child);
    SEL setter = NSSelectorFromString(@"setEnabledBackgroundColor:");
    if ([child respondsToSelector:setter]) {
        id restoredEnabledBackground = enabledBackground == [NSNull null] ? nil : enabledBackground;
        ((void (*)(id, SEL, id))objc_msgSend)(child, setter, restoredEnabledBackground);
    }
}

static void MaxMusicRestoreNavigationRow(UIView *row) {
    UIVisualEffectView *glass = objc_getAssociatedObject(row, MaxMusicNavigationRowGlassKey);
    if (glass.superview == row) {
        for (UIView *child in glass.contentView.subviews.copy) {
            [row addSubview:child];
        }
    }
    [glass removeFromSuperview];
    objc_setAssociatedObject(row, MaxMusicNavigationRowGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    id background = objc_getAssociatedObject(row, MaxMusicNavigationRowOriginalBackgroundKey);
    if (background) {
        row.backgroundColor = background == [NSNull null] ? nil : background;
        objc_setAssociatedObject(row, MaxMusicNavigationRowOriginalBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    MaxMusicRestoreNavigationControls(row);
}

// Port of YTMACE's native grouped-chrome treatment: the row's actual controls
// live inside one interactive UIGlassEffect surface, rather than receiving
// separate glass circles or retaining their old red button backgrounds.
static void MaxMusicApplyGroupedNavigationGlass(UIView *row) {
    if (!row) return;
    if (!MaxMusicLiquidGlassIsEnabled() || row.window == nil || CGRectIsEmpty(row.bounds)) {
        MaxMusicRestoreNavigationRow(row);
        return;
    }
    MaxMusicSkipTabBarFlexGlow();
    NSMutableArray<UIControl *> *controls = [NSMutableArray array];
    MaxMusicCollectNavigationControls(row, controls);
    if (controls.count == 0) {
        MaxMusicRestoreNavigationRow(row);
        return;
    }

    UIVisualEffectView *glass = objc_getAssociatedObject(row, MaxMusicNavigationRowGlassKey);
    if (!glass) {
        UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, nil, YES);
        if (!effect) return;
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            UIVisualEffect *copy = [effect copy];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(copy, interactive, YES);
            effect = copy;
        }
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.userInteractionEnabled = YES;
        glass.backgroundColor = UIColor.clearColor;
        glass.clipsToBounds = NO;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(row, MaxMusicNavigationRowGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!objc_getAssociatedObject(row, MaxMusicNavigationRowOriginalBackgroundKey)) {
        objc_setAssociatedObject(row, MaxMusicNavigationRowOriginalBackgroundKey,
                                 row.backgroundColor ?: [NSNull null], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glass.superview != row) {
        [glass removeFromSuperview];
        [row insertSubview:glass atIndex:0];
    }

    // Preserve the row's coordinate system while placing its controls in the
    // effect's contentView, matching YTMACE's grouped-button implementation.
    for (UIView *child in row.subviews.copy) {
        if (child == glass) continue;
        CGRect frame = child.frame;
        [glass.contentView addSubview:child];
        child.frame = frame;
    }
    glass.frame = row.bounds;
    glass.contentView.bounds = row.bounds;
    glass.layer.cornerRadius = MIN(CGRectGetHeight(row.bounds) * 0.5, 24.0);
    row.backgroundColor = UIColor.clearColor;

    CGFloat rowHeight = CGRectGetHeight(row.bounds);
    for (UIView *child in glass.contentView.subviews) {
        CGRect frame = child.frame;
        if (CGRectGetHeight(frame) > 0.0 && CGRectGetHeight(frame) < rowHeight) {
            frame.origin.y = (rowHeight - CGRectGetHeight(frame)) * 0.5;
            child.frame = frame;
        }
    }
    MaxMusicQuietNavigationControls(glass.contentView);
}

#pragma mark - Header icon buttons (notifications, account...)

static BOOL MaxMusicIsHeaderIconControl(UIView *view) {
    if (![view isKindOfClass:UIControl.class]) return NO;
    if ([view isKindOfClass:UITextField.class] || [view isKindOfClass:UISwitch.class] ||
        [view isKindOfClass:UISegmentedControl.class] || [view isKindOfClass:UISlider.class] ||
        [view isKindOfClass:UIPageControl.class]) return NO;
    CGSize size = view.bounds.size;
    if (size.width < 24.0 || size.height < 24.0 || size.width > 64.0 || size.height > 64.0) return NO;
    if ([view isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)view;
        if (button.currentImage != nil || button.currentBackgroundImage != nil || button.currentTitle.length > 0) return YES;
    }
    // Icon-only buttons draw their image through a subview (avatar, bell, ...).
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIImageView.class] && ((UIImageView *)subview).image != nil) return YES;
        if ([subview isKindOfClass:UILabel.class] && ((UILabel *)subview).text.length > 0) return YES;
    }
    return NO;
}

static BOOL MaxMusicHasGlassAncestor(UIView *view, UIView *stop) {
    for (UIView *current = view.superview; current != nil && current != stop; current = current.superview) {
        if ([current isKindOfClass:UIVisualEffectView.class]) return YES;
    }
    return NO;
}

static void MaxMusicClearHeaderButtonGlass(UIView *button) {
    UIVisualEffectView *glass = objc_getAssociatedObject(button, MaxMusicHeaderButtonGlassKey);
    id<UIInteraction> flex = objc_getAssociatedObject(button, MaxMusicHeaderButtonFlexKey);
    if (glass == nil && flex == nil) return;
    if (flex != nil) [button removeInteraction:flex];
    [glass removeFromSuperview];
    NSNumber *clip = objc_getAssociatedObject(button, MaxMusicHeaderButtonClipKey);
    if (clip != nil) button.clipsToBounds = clip.boolValue;
    objc_setAssociatedObject(button, MaxMusicHeaderButtonGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, MaxMusicHeaderButtonFlexKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, MaxMusicHeaderButtonClipKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, MaxMusicHeaderButtonFlagKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MaxMusicRestoreControl(button);
}

static void MaxMusicApplyHeaderButtonGlass(UIControl *button) {
    if (!MaxMusicLiquidGlassIsEnabled()) {
        MaxMusicClearHeaderButtonGlass(button);
        return;
    }
    UIVisualEffectView *glass = objc_getAssociatedObject(button, MaxMusicHeaderButtonGlassKey);
    if (glass == nil) {
        UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, nil, YES);
        if (effect == nil) return;
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        // Purely visual: touches keep going to the real button, so its action fires exactly once.
        glass.userInteractionEnabled = NO;
        glass.backgroundColor = UIColor.clearColor;
        glass.clipsToBounds = YES;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(button, MaxMusicHeaderButtonGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(button, MaxMusicHeaderButtonClipKey, @(button.clipsToBounds), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(button, MaxMusicHeaderButtonFlagKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MaxMusicSkipTabBarFlexGlow();

    // Same as the tab bar: no per-control backgrounds or ripple, the glass is the only surface.
    MaxMusicQuietControl(button);
    MaxMusicSilenceButtonInk(button);

    button.clipsToBounds = NO;
    if (glass.superview != button) {
        [glass removeFromSuperview];
        [button insertSubview:glass atIndex:0];
    } else {
        [button sendSubviewToBack:glass];
    }
    // The flex interaction (stretch, drag deformation, bounce) may only appear after the glass is
    // on screen, so this is retried on every layout pass until it has been moved to the button.
    if (objc_getAssociatedObject(button, MaxMusicHeaderButtonFlexKey) == nil) {
        __weak UIControl *weakButton = button;
        __weak UIVisualEffectView *weakGlass = glass;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIControl *strongButton = weakButton;
            UIVisualEffectView *strongGlass = weakGlass;
            if (strongButton == nil || strongGlass == nil || strongGlass.superview != strongButton ||
                objc_getAssociatedObject(strongButton, MaxMusicHeaderButtonFlexKey) != nil) return;
            // Interactive glass squashes under the finger through a flex interaction. Move it to the
            // button so the whole button (glass + icon) reacts together, like the tab bar does.
            for (id<UIInteraction> interaction in strongGlass.interactions.copy) {
                if (![NSStringFromClass([(NSObject *)interaction class]) containsString:@"Flex"]) continue;
                [strongGlass removeInteraction:interaction];
                [strongButton addInteraction:interaction];
                objc_setAssociatedObject(strongButton, MaxMusicHeaderButtonFlexKey, interaction,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                break;
            }
        });
    }
    CGFloat side = 36.0;
    CGRect bounds = button.bounds;
    glass.frame = CGRectMake(CGRectGetMidX(bounds) - side * 0.5, CGRectGetMidY(bounds) - side * 0.5, side, side);
    glass.layer.cornerRadius = side * 0.5;
}

static void MaxMusicCollectHeaderIconControls(UIView *view, UIView *root, NSMutableArray<UIControl *> *controls,
                                              NSUInteger *visited) {
    for (UIView *child in view.subviews) {
        if ((*visited)++ > 400) return;
        if (child.hidden || child.alpha <= 0.01 || CGRectIsEmpty(child.bounds)) continue;
        // Controls already inside a grouped glass row are handled by that row.
        if ([child isKindOfClass:UIVisualEffectView.class]) continue;
        if (MaxMusicIsHeaderIconControl(child)) {
            if (!MaxMusicHasGlassAncestor(child, root)) [controls addObject:(UIControl *)child];
            continue;
        }
        MaxMusicCollectHeaderIconControls(child, root, controls, visited);
    }
}

// Applies (or removes, when Liquid Glass is off) the per-button glass for a header/navigation bar.
static void MaxMusicRefreshHeaderIconButtons(UIView *root) {
    if (root == nil) return;
    if (!MaxMusicLiquidGlassIsEnabled() || root.window == nil || CGRectIsEmpty(root.bounds)) {
        // Clean up anything we added earlier.
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
        NSUInteger visited = 0;
        while (queue.count && visited < 400) {
            UIView *node = queue.firstObject;
            [queue removeObjectAtIndex:0];
            visited++;
            if (objc_getAssociatedObject(node, MaxMusicHeaderButtonGlassKey) != nil) MaxMusicClearHeaderButtonGlass(node);
            [queue addObjectsFromArray:node.subviews];
        }
        return;
    }
    NSMutableArray<UIControl *> *controls = [NSMutableArray array];
    NSUInteger visited = 0;
    MaxMusicCollectHeaderIconControls(root, root, controls, &visited);
    for (UIControl *control in controls) MaxMusicApplyHeaderButtonGlass(control);
}

static void MaxMusicRefreshHeaderButtons(UIView *header) {
    // Grouped rows moved native buttons into a new container, which crashed on back navigation.
    // Every button now keeps its place and only gets a glass circle behind it.
    MaxMusicRefreshHeaderIconButtons(header);
}

#pragma mark - Mini player (compact now-playing strip above the tab bar)

static const void *MaxMusicMiniBackdropStateKey = &MaxMusicMiniBackdropStateKey;

// YouTube paints its own opaque/blurred backdrop inside the strip. Left in place it covers the glass,
// so large background-only subviews are made transparent while Liquid Glass is on, and restored after.
static const void *MaxMusicMiniGlassKey = &MaxMusicMiniGlassKey;
static const void *MaxMusicMiniGlassFlagKey = &MaxMusicMiniGlassFlagKey;

static void MaxMusicClearMiniPlayerBackdrops(UIView *bar, UIView *node, NSUInteger depth) {
    if (depth > 3) return;
    UIVisualEffectView *ownGlass = MaxMusicNativeGlassViewForView(bar);
    for (UIView *child in node.subviews) {
        if (child == ownGlass || [objc_getAssociatedObject(child, MaxMusicMiniGlassFlagKey) boolValue]) continue;
        BOOL isContent = [child isKindOfClass:UIControl.class] || [child isKindOfClass:UIImageView.class] ||
                         [child isKindOfClass:UILabel.class] || [child isKindOfClass:UIScrollView.class] ||
                         [child isKindOfClass:UIProgressView.class];
        if (!isContent && !CGRectIsEmpty(bar.bounds)) {
            CGRect frame = [bar convertRect:child.bounds fromView:child];
            BOOL coversBar = CGRectGetWidth(frame) >= CGRectGetWidth(bar.bounds) * 0.7 &&
                             CGRectGetHeight(frame) >= CGRectGetHeight(bar.bounds) * 0.7;
            BOOL isBlur = [child isKindOfClass:UIVisualEffectView.class];
            CGFloat alpha = 0.0;
            if (child.backgroundColor != nil) [child.backgroundColor getRed:NULL green:NULL blue:NULL alpha:&alpha];
            if (coversBar && (isBlur || alpha > 0.05)) {
                if (objc_getAssociatedObject(child, MaxMusicMiniBackdropStateKey) == nil) {
                    objc_setAssociatedObject(child, MaxMusicMiniBackdropStateKey,
                        @{@"bg": child.backgroundColor ?: [NSNull null], @"hidden": @(child.hidden)},
                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (isBlur) child.hidden = YES;
                else child.backgroundColor = UIColor.clearColor;
                continue;
            }
        }
        if (!isContent) MaxMusicClearMiniPlayerBackdrops(bar, child, depth + 1);
    }
}

static void MaxMusicRestoreMiniPlayerBackdrops(UIView *node) {
    for (UIView *child in node.subviews) {
        NSDictionary *state = objc_getAssociatedObject(child, MaxMusicMiniBackdropStateKey);
        if (state != nil) {
            // Drop the state first: the setBackgroundColor: guard forces
            // clearColor while the state is attached, which would eat the
            // restored color.
            objc_setAssociatedObject(child, MaxMusicMiniBackdropStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            id bg = state[@"bg"];
            child.backgroundColor = bg == [NSNull null] ? nil : bg;
            child.hidden = [state[@"hidden"] boolValue];
        }
        MaxMusicRestoreMiniPlayerBackdrops(child);
    }
}

static void MaxMusicApplyMiniPlayerGlass(UIView *bar, CGFloat radius) {
    MaxMusicApplyNativeGlassToView(bar, radius, nil, YES);
    if (MaxMusicLiquidGlassIsEnabled()) {
        bar.layer.backgroundColor = UIColor.clearColor.CGColor;
        MaxMusicClearMiniPlayerBackdrops(bar, bar, 0);
    } else {
        MaxMusicRestoreMiniPlayerBackdrops(bar);
    }
}

// YTMMiniPlayerView: floating glass capsule. The opaque colour may also sit on the strip-sized
// containers around it, so those are cleared too (and restored when Liquid Glass is off).
static void MaxMusicApplyYTMMiniPlayerGlass(UIView *player) {
    UIVisualEffectView *glass = objc_getAssociatedObject(player, MaxMusicMiniGlassKey);
    BOOL enabled = MaxMusicLiquidGlassIsEnabled();
    if (!enabled) {
        [glass removeFromSuperview];
        objc_setAssociatedObject(player, MaxMusicMiniGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        MaxMusicRestoreMiniPlayerBackdrops(player);
    } else {
        if (glass == nil) {
            UIVisualEffect *effect = MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, nil, NO);
            if (effect != nil) {
                glass = [[UIVisualEffectView alloc] initWithEffect:effect];
                glass.userInteractionEnabled = NO;
                glass.clipsToBounds = YES;
                glass.layer.cornerRadius = 22.0;
                glass.layer.cornerCurve = kCACornerCurveContinuous;
                objc_setAssociatedObject(glass, MaxMusicMiniGlassFlagKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(player, MaxMusicMiniGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (glass != nil && glass.superview != player) {
            // Constraints follow the player through any resize; autoresizing left the glass stuck
            // in a corner after the strip had been squeezed by the expand animation.
            glass.translatesAutoresizingMaskIntoConstraints = NO;
            [player insertSubview:glass atIndex:0];
            NSArray<NSLayoutConstraint *> *pins = @[
                [glass.leadingAnchor constraintEqualToAnchor:player.leadingAnchor constant:8.0],
                [glass.trailingAnchor constraintEqualToAnchor:player.trailingAnchor constant:-8.0],
                [glass.topAnchor constraintEqualToAnchor:player.topAnchor constant:2.0],
                [glass.bottomAnchor constraintEqualToAnchor:player.bottomAnchor constant:-2.0],
            ];
            for (NSLayoutConstraint *pin in pins) pin.priority = 999;
            [NSLayoutConstraint activateConstraints:pins];
            // Resolve the new glass frame in this run-loop turn: without it
            // the fresh glass could be committed once with a zero/un-inset
            // frame, which showed as an intermittent one-frame flash.
            [player layoutIfNeeded];
        } else if (glass != nil) {
            [player sendSubviewToBack:glass];
        }
        player.backgroundColor = UIColor.clearColor;
        player.layer.backgroundColor = UIColor.clearColor.CGColor;
        MaxMusicClearMiniPlayerBackdrops(player, player, 0);
    }
    UIView *parent = player.superview;
    for (NSUInteger level = 0; level < 2 && parent != nil; level++, parent = parent.superview) {
        if (CGRectGetHeight(parent.bounds) > CGRectGetHeight(player.bounds) + 24.0) break;
        NSDictionary *state = objc_getAssociatedObject(parent, MaxMusicMiniBackdropStateKey);
        if (MaxMusicLiquidGlassIsEnabled()) {
            if (state == nil) {
                objc_setAssociatedObject(parent, MaxMusicMiniBackdropStateKey,
                    @{@"bg": parent.backgroundColor ?: [NSNull null]}, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            parent.backgroundColor = UIColor.clearColor;
        } else if (state != nil) {
            parent.backgroundColor = state[@"bg"] == [NSNull null] ? nil : state[@"bg"];
            objc_setAssociatedObject(parent, MaxMusicMiniBackdropStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

// A fresh glass view after the player was expanded or hidden: the old one can stop rendering.
static void MaxMusicRebuildMiniGlass(UIView *player) {
    // Insert the replacement before removing the old one so no frame is
    // drawn without glass (that gap showed as a flash right after the
    // interactive miniplayer pan settled back at the bottom).
    UIView *oldGlass = objc_getAssociatedObject(player, MaxMusicMiniGlassKey);
    objc_setAssociatedObject(player, MaxMusicMiniGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    MaxMusicApplyYTMMiniPlayerGlass(player);
    [oldGlass removeFromSuperview];
}

static void MaxMusicRebuildMiniGlassInTree(UIView *view, NSUInteger depth) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTMMiniPlayerView"]) {
        MaxMusicRebuildMiniGlass(view);
        return;
    }
    if (depth > 8) return;
    for (UIView *child in view.subviews.copy) MaxMusicRebuildMiniGlassInTree(child, depth + 1);
}

// Delayed pass: reuse a healthy glass view (just re-apply it) and only rebuild
// when it actually disappeared or was hidden. Recreating a live
// UIVisualEffectView flashes for a frame.
static void MaxMusicRefreshMiniGlassInTree(UIView *view, NSUInteger depth) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTMMiniPlayerView"]) {
        UIVisualEffectView *glass = objc_getAssociatedObject(view, MaxMusicMiniGlassKey);
        if (glass != nil && glass.superview == view && !glass.hidden) {
            MaxMusicApplyYTMMiniPlayerGlass(view);
        } else {
            MaxMusicRebuildMiniGlass(view);
        }
        return;
    }
    if (depth > 8) return;
    for (UIView *child in view.subviews.copy) MaxMusicRefreshMiniGlassInTree(child, depth + 1);
}

static void MaxMusicScheduleMiniGlassRebuild(UIView *root) {
    // Rebuild right now: after an interactive pan the effect view can stop
    // rendering correctly (black) until it is recreated, and waiting for the
    // delayed pass below left a visible flash before the fresh glass appeared.
    if (root != nil && MaxMusicLiquidGlassIsEnabled()) MaxMusicRebuildMiniGlassInTree(root, 0);
    __weak UIView *weakRoot = root;
    for (NSNumber *delay in @[@0.1, @0.6]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *strongRoot = weakRoot;
            if (strongRoot != nil && MaxMusicLiquidGlassIsEnabled()) MaxMusicRefreshMiniGlassInTree(strongRoot, 0);
        });
    }
}

static void MaxMusicRefreshGlassTree(UIView *view) {
    NSString *className = NSStringFromClass(view.class);
    if ([className isEqualToString:@"YTPivotBarView"]) {
        MaxMusicConfigureTabBarGesture(view);
        MaxMusicApplyTabBarGlass(view);
    }
    if ([className isEqualToString:@"YTMMiniPlayerView"]) {
        MaxMusicApplyYTMMiniPlayerGlass(view);
    } else if ([className isEqualToString:@"YTMOfflineMiniPlayerView"]) {
        MaxMusicApplyMiniPlayerGlass(view, view.layer.cornerRadius > 0 ? view.layer.cornerRadius : 18.0);
    } else if ([className isEqualToString:@"YTInlinePlayerBarContainerView"]) {
        // YouTube Music's compact now-playing strip (not the expanded player screen).
        MaxMusicApplyMiniPlayerGlass(view, MIN(CGRectGetHeight(view.bounds) * 0.5, 24.0));
    }
    for (UIView *child in [view.subviews copy]) MaxMusicRefreshGlassTree(child);
}

%hook YTPivotBarView
- (void)layoutSubviews {
    %orig;
    MaxMusicRefreshGlassTree(self);
}
%end

%hook YTPivotBarItemView
- (void)setSelected:(BOOL)selected {
    objc_setAssociatedObject(self, MaxMusicTabItemSelectedKey, @(selected), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
    UIView *bar = self;
    while (bar && ![NSStringFromClass(bar.class) isEqualToString:@"YTPivotBarView"]) bar = bar.superview;
    if (bar) {
        [bar setNeedsLayout];
        dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicApplyTabBarGlass(bar); });
    }
}
%end

%hook YTMOfflineMiniPlayerView
- (void)layoutSubviews {
    %orig;
    MaxMusicApplyMiniPlayerGlass(self, self.layer.cornerRadius > 0 ? self.layer.cornerRadius : 18.0);
}
%end

// YouTube Music's native compact now-playing strip. The glass is a non-interactive
// overlay sized from the existing bounds; it never wraps controls or changes constraints.
// Declare the concrete UIView superclass here: this class is otherwise only forward-
// declared in the Logos header block, so Clang cannot resolve UIView properties.
@interface YTInlinePlayerBarContainerView : UIView
@end

@interface YTMMiniPlayerView : UIView
@end

%hook YTMWatchView
- (void)updateColorsAfterLayoutChangeTo:(long long)layout {
    %orig;
    MaxMusicScheduleMiniGlassRebuild((UIView *)self);
}
%end

%hook YTMMiniPlayerView
- (void)setHidden:(BOOL)hidden {
    BOOL reappearing = ((UIView *)self).hidden && !hidden;
    %orig;
    if (reappearing) MaxMusicScheduleMiniGlassRebuild((UIView *)self);
}
- (void)layoutSubviews {
    %orig;
    MaxMusicApplyYTMMiniPlayerGlass(self);
}
- (void)didMoveToWindow {
    %orig;
    if (self.window != nil) MaxMusicApplyYTMMiniPlayerGlass(self);
}
%end

%hook YTInlinePlayerBarContainerView
- (void)layoutSubviews {
    %orig;
    MaxMusicApplyMiniPlayerGlass(self, MIN(CGRectGetHeight(self.bounds) * 0.5, 24.0));
}
- (void)didMoveToWindow {
    %orig;
    if (self.window != nil) {
        MaxMusicApplyMiniPlayerGlass(self, MIN(CGRectGetHeight(self.bounds) * 0.5, 24.0));
    }
}
%end

// YES when the view is the native miniplayer or lives inside it (queue
// carousel, cells, labels...). YTMWatchView -updateColorsDuringLayoutChangeTo:
// repaints the miniplayer and its queue carousel with the opaque
// miniPlayerColor while the minimize transition is in flight (YTMMiniPlayerView
// -setBackgroundColor: forwards the color to queueCarouselView). That painted
// an opaque piece over the glass -- a seam during the whole morph -- until the
// transition ended and the next layout pass cleared it again (end flash).
static BOOL MaxMusicViewInsideMiniPlayerView(UIView *view) {
    NSUInteger depth = 0;
    for (UIView *node = view; node != nil && depth < 8; node = node.superview, depth++) {
        if ([NSStringFromClass(node.class) isEqualToString:@"YTMMiniPlayerView"]) return YES;
    }
    return NO;
}

%hook UIView
- (void)setBackgroundColor:(UIColor *)color {
    if (MaxMusicLiquidGlassIsEnabled() &&
        ([objc_getAssociatedObject(self, MaxMusicNavigationControlQuietKey) boolValue] ||
         objc_getAssociatedObject(self, MaxMusicMiniBackdropStateKey) != nil ||
         MaxMusicViewInsideMiniPlayerView(self))) {
        color = UIColor.clearColor;
    }
    %orig(color);
}
%end

static BOOL MaxMusicButtonShowsOwnGlass(UIView *button) {
    if (!MaxMusicLiquidGlassIsEnabled()) return NO;
    for (UIView *node = button; node != nil; node = node.superview) {
        if ([objc_getAssociatedObject(node, MaxMusicHeaderButtonFlagKey) boolValue]) return YES;
        NSString *name = NSStringFromClass(node.class);
        if ([name isEqualToString:@"YTPivotBarItemView"] || [name isEqualToString:@"YTPivotBarView"]) return YES;
    }
    return NO;
}

%hook YTQTMButton
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if (MaxMusicButtonShowsOwnGlass(self)) {
        MaxMusicHideNavigationButtonFeedback(self);
        [self setHighlighted:NO];
    }
}
- (void)setHighlighted:(BOOL)highlighted {
    // The glass supplies the press response; no highlighted state means no native circle.
    if (highlighted && MaxMusicButtonShowsOwnGlass(self)) highlighted = NO;
    %orig(highlighted);
}
%end

%hook YTLightweightQTMButton
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    %orig;
    if ([objc_getAssociatedObject(self, MaxMusicNavigationControlQuietKey) boolValue]) {
        MaxMusicHideNavigationButtonFeedback(self);
    }
}
- (void)setEnabledBackgroundColor:(UIColor *)color {
    if (MaxMusicLiquidGlassIsEnabled() &&
        [objc_getAssociatedObject(self, MaxMusicNavigationControlQuietKey) boolValue]) {
        color = UIColor.clearColor;
    }
    %orig(color);
}
%end

%hook YTRightNavigationButtons
- (void)layoutSubviews {
    %orig;
    MaxMusicRefreshHeaderIconButtons(self);
}
- (void)didMoveToWindow {
    %orig;
    UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
}
- (void)didMoveToSuperview {
    %orig;
    UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
}
- (void)didAddSubview:(UIView *)subview {
    %orig;
    if (![subview isKindOfClass:UIVisualEffectView.class]) {
        UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
    }
}
%end

%hook YTLeftNavigationButtons
- (void)layoutSubviews {
    %orig;
    MaxMusicRefreshHeaderIconButtons(self);
}
- (void)didMoveToWindow {
    %orig;
    UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
}
- (void)didMoveToSuperview {
    %orig;
    UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
}
- (void)didAddSubview:(UIView *)subview {
    %orig;
    if (![subview isKindOfClass:UIVisualEffectView.class]) {
        UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
    }
}
%end

%hook YTMNavigationBarView
- (void)layoutSubviews {
    %orig;
    MaxMusicRefreshHeaderIconButtons(self);
}
- (void)didMoveToWindow {
    %orig;
    UIView *keptSelf = (UIView *)self; // Logos self is unretained inside blocks
    dispatch_async(dispatch_get_main_queue(), ^{ MaxMusicRefreshHeaderIconButtons(keptSelf); });
}
%end

%hook YTHeaderView
- (void)layoutSubviews {
    %orig;
    MaxMusicRefreshHeaderButtons(self); // Also removes stale effects when the setting is disabled.
}
%end

%ctor {
    [[NSNotificationCenter defaultCenter] addObserverForName:@"MaxMusicLiquidGlassChanged"
                                                        object:nil
                                                         queue:[NSOperationQueue mainQueue]
                                                    usingBlock:^(__unused NSNotification *note) {
        for (UIWindow *window in UIApplication.sharedApplication.windows) {
            MaxMusicRefreshGlassTree(window);
            NSMutableArray *headers = [NSMutableArray array];
            NSMutableArray *queue = [NSMutableArray arrayWithObject:window];
            while (queue.count) {
                UIView *node = queue.firstObject;
                [queue removeObjectAtIndex:0];
                NSString *nodeClass = NSStringFromClass(node.class);
                if ([nodeClass isEqualToString:@"YTHeaderView"]) [headers addObject:node];
                else if ([nodeClass isEqualToString:@"YTMNavigationBarView"]) {
                    MaxMusicRefreshHeaderIconButtons(node);
                    [queue addObjectsFromArray:node.subviews];
                }
                else [queue addObjectsFromArray:node.subviews];
            }
            for (UIView *header in headers) MaxMusicRefreshHeaderButtons(header);
        }
    }];
}
