#import "YTVolumeHUD.h"
#import "../MaxMusicIntegrated.h"
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL IsVolumeBoostYTEnabled() {
  return MMIntegratedEnabled(MMIntegratedVolumeBoostKey);
}

// -----------------------------------------------------
// CONFIGURATION: Set to 1 to remember volume across app restarts, 0 to reset to
// 100% on launch.
// -----------------------------------------------------
#define ENABLE_VOLUME_PERSISTENCE 0

#if ENABLE_VOLUME_PERSISTENCE
static NSString *const kCustomYouTubeVolumeScalarKey =
    @"CustomYouTubeVolumeScalar";
#else
static float currentVolumeMultiplier = 1.0f;
#endif

static NSHashTable *activeRenderers = nil;

static void RegisterRenderer(id renderer) {
  if (!activeRenderers) {
    activeRenderers = [NSHashTable weakObjectsHashTable];
  }
  if (renderer) {
    [activeRenderers addObject:renderer];
  }
}

// Helper to get current volume multiplier
static float GetCustomVolumeMultiplier() {
#if ENABLE_VOLUME_PERSISTENCE
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  if ([defaults objectForKey:kCustomYouTubeVolumeScalarKey] == nil) {
    return 1.0f; // Default to 100% volume
  }
  return [defaults floatForKey:kCustomYouTubeVolumeScalarKey];
#else
  return currentVolumeMultiplier;
#endif
}

static float GetLogarithmicAudioMultiplier() {
  float m = GetCustomVolumeMultiplier();
  if (m <= 1.0f) {
    return m;
  }
  // m goes from 1.0 to 20.0 in the UI (2000%).
  // We map this linearly to an exponent to achieve 200.0x physical amplitude
  // max. powf(200.0f, (m - 1.0f) / 19.0f) ensures m=20 gives 200^1 = 200x.
  return powf(200.0f, (m - 1.0f) / 19.0f);
}

static void NotifyVolumeChange() {
  for (id renderer in [activeRenderers allObjects]) {
    if ([renderer respondsToSelector:@selector(setVolume:)]) {
      // Re-apply base volume 1.0, which then gets intercepted by our hook to
      // apply the multiplier
      [renderer setVolume:1.0f];
    }
  }
}

static void SetCustomVolumeMultiplier(float multiplier) {
  if (multiplier < 0.0f)
    multiplier = 0.0f;
  if (multiplier > 20.0f)
    multiplier = 20.0f;

#if ENABLE_VOLUME_PERSISTENCE
  [[NSUserDefaults standardUserDefaults]
      setFloat:multiplier
        forKey:kCustomYouTubeVolumeScalarKey];
  [[NSUserDefaults standardUserDefaults] synchronize];
#else
  currentVolumeMultiplier = multiplier;
#endif

  NotifyVolumeChange();
}

// -----------------------------------------------------
// High level AVFoundation / MediaPlayer Hooks
// -----------------------------------------------------

%hook AVPlayer
- (instancetype)init {
  id orig = %orig;
  RegisterRenderer(orig);
  return orig;
}
- (void)setVolume:(float)volume {
  RegisterRenderer(self);
  if (IsVolumeBoostYTEnabled()) {
    volume = volume * GetLogarithmicAudioMultiplier();
  }
  %orig(volume);
}
%end

%hook AVAudioPlayerNode
- (instancetype)init {
  id orig = %orig;
  RegisterRenderer(orig);
  return orig;
}
- (void)setVolume:(float)volume {
  RegisterRenderer(self);
  if (IsVolumeBoostYTEnabled()) {
    volume = volume * GetLogarithmicAudioMultiplier();
  }
  %orig(volume);
}
%end

%hook AVAudioPlayer
- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)outError {
  id orig = %orig;
  RegisterRenderer(orig);
  return orig;
}
- (instancetype)initWithData:(NSData *)data error:(NSError **)outError {
  id orig = %orig;
  RegisterRenderer(orig);
  return orig;
}
- (void)setVolume:(float)volume {
  RegisterRenderer(self);
  if (IsVolumeBoostYTEnabled()) {
    volume = volume * GetLogarithmicAudioMultiplier();
  }
  %orig(volume);
}
%end

%hook AVSampleBufferAudioRenderer
- (instancetype)init {
  id orig = %orig;
  RegisterRenderer(orig);
  return orig;
}
- (void)setVolume:(float)volume {
  RegisterRenderer(self);
  if (IsVolumeBoostYTEnabled()) {
    volume = volume * GetLogarithmicAudioMultiplier();
  }
  %orig(volume);
}
%end

    // -----------------------------------------------------
    // UI Hooks for Configuration (Native Touch Tracking via sendEvent:)
    // -----------------------------------------------------

    static float gestureStartMultiplier = 1.0f;
static BOOL possibleVolumeGesture = NO;
static BOOL isTrackingVolumeGesture = NO;
static CGPoint initialTouchPoint;

%hook UIWindow
- (void)sendEvent:(UIEvent *)event {
  // Escape early if tweak is globally disabled in YouTube settings
  if (!IsVolumeBoostYTEnabled()) {
    %orig(event);
    return;
  }

  // Only track touches from the main screen
  if (self.screen != [UIScreen mainScreen]) {
    %orig(event);
    return;
  }

  NSSet<UITouch *> *touches = [event allTouches];
  if (touches.count == 0) {
    %orig(event);
    return;
  }

  UITouch *touch = [touches anyObject];
  CGPoint location = [touch locationInView:self];

  switch (touch.phase) {
  case UITouchPhaseBegan: {
    // Check if the touch is within 25 points of the right edge
    CGFloat screenWidth = self.bounds.size.width;
    if (location.x >= screenWidth - 25.0f) {
      possibleVolumeGesture = YES;
      isTrackingVolumeGesture = NO;
      initialTouchPoint = location;
      return; // Swallow the touch, start evaluating gesture
    }
    break;
  }
  case UITouchPhaseMoved: {
    if (possibleVolumeGesture) {
      CGFloat dx = initialTouchPoint.x - location.x; // Positive if moving left
      CGFloat dy = fabs(location.y - initialTouchPoint.y);

      // Require moving left (inwards) by at least 15 points before locking in
      if (dx > 15.0f && dx > dy) {
        isTrackingVolumeGesture = YES;
        possibleVolumeGesture = NO;

        // Lock in! Now calculate relative vertical drag from this exact point
        initialTouchPoint = location;
        gestureStartMultiplier = GetCustomVolumeMultiplier();
        [[YTVolumeHUD sharedHUD] showWithValue:gestureStartMultiplier];
        return; // Swallow
      } else if (dy > 20.0f || dx < -10.0f) {
        // Failed gesture (moved up/down too early, or moved further right off
        // screen)
        possibleVolumeGesture = NO;
      } else {
        return; // Still evaluating, swallow touch
      }
    }

    if (isTrackingVolumeGesture) {
      CGFloat translationY = location.y - initialTouchPoint.y;

      // Sweeping vertically up (negative Y) increases volume
      // A full 570-point swipe upward reaches the 20x multiplier
      float deltaMultiplier = -translationY / 30.0f;
      float newMultiplier = gestureStartMultiplier + deltaMultiplier;

      if (newMultiplier < 0.0f)
        newMultiplier = 0.0f;
      if (newMultiplier > 20.0f)
        newMultiplier = 20.0f;

      SetCustomVolumeMultiplier(newMultiplier);
      [[YTVolumeHUD sharedHUD] showWithValue:newMultiplier];
      return; // Swallow the touch
    }
    break;
  }
  case UITouchPhaseEnded:
  case UITouchPhaseCancelled: {
    if (possibleVolumeGesture) {
      possibleVolumeGesture = NO;
      return; // Swallowed aborted tap
    }
    if (isTrackingVolumeGesture) {
      isTrackingVolumeGesture = NO;
      [[YTVolumeHUD sharedHUD] performSelector:@selector(hide)
                                    withObject:nil
                                    afterDelay:1.0];
      return; // Swallow the touch
    }
    break;
  }
  default:
    break;
  }

  // Pass the event to the app if we are not tracking our custom gesture
  %orig(event);
}
%end

// -----------------------------------------------------
// Called by the MaxMusic settings screen when the switch changes.
// -----------------------------------------------------
void MaxMusicVolumeBoostDidChangeEnabled(BOOL enabled) {
  if (!enabled) {
    // Back to the untouched system volume immediately.
    SetCustomVolumeMultiplier(1.0f);
  }
  NotifyVolumeChange();
}
