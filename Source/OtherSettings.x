#import "Headers/YTPivotBarItemView.h"
#import "Headers/YTPivotBarView.h"
#import <objc/runtime.h>
#import "Headers/YTIPivotBarRenderer.h"
#import "Headers/YTMWatchViewController.h"
#import "Headers/YTPivotBarViewController.h"
#import "Headers/YTPlayabilityResolutionUserActionUIController.h"

@interface YTPlayabilityResolutionUserActionUIControllerImpl : NSObject
- (void)confirmAlertDidPressConfirm;
@end

static BOOL YTMU(NSString *key) {
    NSDictionary *YTMUltimateDict = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [YTMUltimateDict[key] boolValue];
}

static const void *MaxMusicOriginalTabTitlesKey = &MaxMusicOriginalTabTitlesKey;
static const void *MaxMusicOriginalTabLabelStateKey = &MaxMusicOriginalTabLabelStateKey;

static void MaxMusicUpdateTabBarLabels(UIView *view, BOOL hideLabels) {
    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        NSArray<NSNumber *> *states = @[@(UIControlStateNormal), @(UIControlStateSelected), @(UIControlStateHighlighted), @(UIControlStateDisabled)];
        NSMutableDictionary *savedTitles = [objc_getAssociatedObject(button, MaxMusicOriginalTabTitlesKey) mutableCopy];
        if (hideLabels) {
            if (!savedTitles) {
                savedTitles = [NSMutableDictionary dictionary];
                for (NSNumber *state in states) {
                    NSString *title = [button titleForState:state.unsignedIntegerValue];
                    NSAttributedString *attributedTitle = [button attributedTitleForState:state.unsignedIntegerValue];
                    savedTitles[state] = title ?: [NSNull null];
                    savedTitles[[NSString stringWithFormat:@"attributed-%@", state]] = attributedTitle ?: [NSNull null];
                }
            } else if (button.currentTitle.length > 0) {
                savedTitles[@(UIControlStateNormal)] = button.currentTitle;
            }
            objc_setAssociatedObject(button, MaxMusicOriginalTabTitlesKey, savedTitles, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            BOOL changedTitle = NO;
            for (NSNumber *state in states) {
                NSString *currentTitle = [button titleForState:state.unsignedIntegerValue];
                NSAttributedString *currentAttributedTitle = [button attributedTitleForState:state.unsignedIntegerValue];
                if (currentTitle.length > 0) {
                    [button setTitle:@"" forState:state.unsignedIntegerValue];
                    changedTitle = YES;
                }
                if (currentAttributedTitle.length > 0) {
                    [button setAttributedTitle:nil forState:state.unsignedIntegerValue];
                    changedTitle = YES;
                }
            }
            if (changedTitle) {
                SEL sizeSelector = @selector(setSizeWithPaddingAndInsets:);
                if ([button respondsToSelector:sizeSelector]) {
                    [(YTQTMButton *)button setSizeWithPaddingAndInsets:NO];
                }
                [button invalidateIntrinsicContentSize];
                [button setNeedsLayout];
            }
        } else if (savedTitles) {
            for (NSNumber *state in states) {
                id title = savedTitles[state];
                id attributedTitle = savedTitles[[NSString stringWithFormat:@"attributed-%@", state]];
                [button setTitle:(title == [NSNull null] ? nil : title) forState:state.unsignedIntegerValue];
                [button setAttributedTitle:(attributedTitle == [NSNull null] ? nil : attributedTitle) forState:state.unsignedIntegerValue];
            }
            objc_setAssociatedObject(button, MaxMusicOriginalTabTitlesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        NSDictionary *savedState = objc_getAssociatedObject(label, MaxMusicOriginalTabLabelStateKey);
        if (hideLabels) {
            if (!savedState) {
                savedState = @{ @"hidden": @(label.hidden), @"alpha": @(label.alpha) };
                objc_setAssociatedObject(label, MaxMusicOriginalTabLabelStateKey, savedState, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            label.hidden = YES;
            label.alpha = 0;
        } else if (savedState) {
            label.hidden = [savedState[@"hidden"] boolValue];
            label.alpha = [savedState[@"alpha"] doubleValue];
            objc_setAssociatedObject(label, MaxMusicOriginalTabLabelStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    for (UIView *subview in view.subviews) {
        MaxMusicUpdateTabBarLabels(subview, hideLabels);
    }
}

static void MaxMusicRefreshTabBars(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTPivotBarView"]) {
        MaxMusicUpdateTabBarLabels(view, YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noTabBarLabels"));
    }
    for (UIView *subview in view.subviews) {
        MaxMusicRefreshTabBars(subview);
    }
}

// Headers stuff
%hook YTLightweightCollectionController
- (void)setUseStickyHeaders:(BOOL)arg1 {
	YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noStickyHeaders") ? %orig(NO) : %orig;
}
%end

%hook YTMSearchTabViewController
- (BOOL)shouldUseStickyHeaders {
	return YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noStickyHeaders") ? NO : %orig;
}
%end

%hook YTMTabViewController
- (BOOL)shouldUseStickyHeaders {
	return YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noStickyHeaders") ? NO : %orig;
}
%end

// Make chip clouds (aka headers) background transparent
%hook YTMChipCloudView
- (void)setBackgroundColor:(UIColor *)backgroundColor {
    YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noStickyHeaders") ? %orig([UIColor clearColor]) : %orig;
}
%end

// Tab bar stuff
%hook YTPivotBarItemView
- (void)setRenderer:(YTIPivotBarRenderer *)renderer {
    %orig;
    MaxMusicUpdateTabBarLabels(self, YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noTabBarLabels"));
}
- (void)layoutSubviews {
    %orig;
    MaxMusicUpdateTabBarLabels(self, YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noTabBarLabels"));
}
%end

// Remove tabs
%hook YTPivotBarView
- (void)layoutSubviews {
    %orig;
    MaxMusicUpdateTabBarLabels(self, YTMU(@"YTMUltimateIsEnabled") && YTMU(@"noTabBarLabels"));
}
- (void)setRenderer:(YTIPivotBarRenderer *)renderer {
    NSMutableArray <YTIPivotBarSupportedRenderers *> *items = [renderer itemsArray];
    NSDictionary *identifiersToRemove = @{
        @"FEmusic_home": @(YTMU(@"hideHomeTab")),
        @"FEmusic_immersive": @(YTMU(@"hideSamplesTab")),
        @"FEmusic_explore": @(YTMU(@"hideExploreTab")),
        @"FEmusic_library_landing": @(YTMU(@"hideLibraryTab"))
    };
    for (NSString *identifier in identifiersToRemove) {
        BOOL shouldRemoveItem = [identifiersToRemove[identifier] boolValue];
        NSUInteger index = [items indexOfObjectPassingTest:^BOOL(YTIPivotBarSupportedRenderers *renderers, NSUInteger idx, BOOL *stop) {
            return shouldRemoveItem && [[[renderers pivotBarItemRenderer] pivotIdentifier] isEqualToString:identifier];
        }];
        if (index != NSNotFound) {
            [items removeObjectAtIndex:index];
        }
    }
    %orig;
}
%end

%ctor {
    [[NSNotificationCenter defaultCenter] addObserverForName:@"MaxMusicTabBarLabelsChanged" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *note) {
        for (UIWindow *window in [[UIApplication sharedApplication] windows]) {
            MaxMusicRefreshTabBars(window);
        }
    }];
}

// Startup bar
BOOL isTabSelected = NO;

%hook YTPivotBarViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (!isTabSelected) {
        NSArray *pivotIdentifiers = @[@"FEmusic_home", @"FEmusic_immersive", @"FEmusic_explore", @"FEmusic_library_landing", @"BHdownloadsVC"];
        NSDictionary *YTMUltimateDict = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
        [self selectItemWithPivotIdentifier:pivotIdentifiers[[YTMUltimateDict[@"startupPage"] integerValue]]];
        isTabSelected = YES;
    }
}
%end

%hook YTPlayabilityResolutionUserActionUIController
- (void)showConfirmAlert {
    YTMU(@"YTMUltimateIsEnabled") && YTMU(@"skipWarning") ? [self confirmAlertDidPressConfirm] : %orig;
}
%end

%hook YTPlayabilityResolutionUserActionUIControllerImpl
- (void)showConfirmAlert {
    YTMU(@"YTMUltimateIsEnabled") && YTMU(@"skipWarning") ? [self confirmAlertDidPressConfirm] : %orig;
}
%end

%hook YTMWatchViewController
- (void)playbackControllerStateDidChange {
    %orig;
    // Reset all miniplayer restrictions
    if ([self respondsToSelector:@selector(resetMiniplayerRestrictions)]) {
        [self resetMiniplayerRestrictions];
    }
    // Disable auto-pause when player minimized to miniplayer
    [self setValue:@(NO) forKey:@"_pauseOnMinimize"];
}
%end

%hook YTColdConfig
- (BOOL)cxClientEnableIosLocalNetworkPermissionWifiFixes { return YES; }
- (BOOL)cxClientEnableIosLocalNetworkPermissionUsingSockets { return NO; }
- (BOOL)cxClientEnableIosLocalNetworkPermissionReliabilityFixes { return YES; }
- (BOOL)cxClientEnableIosLocalNetworkPermissionPageDelayFix { return YES; }
%end

%hook YTHotConfig
- (BOOL)isPromptForLocalNetworkPermissionsEnabled { return NO; }
%end

// Stub for server-side request (Search results)
%hook YTMLightweightOfflineTrackingSectionController
%new
- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return 1;
}
%end