#import <Foundation/Foundation.h>

// Preference keys for the "INTEGRATED TWEAKS" section of the MaxMusic settings.
// They live in the same "YTMUltimate" dictionary as every other MaxMusic option.
// Integrated tweaks default to ON until the user switches them off.
#define MMIntegratedVolumeBoostKey @"integratedVolumeBoost"
#define MMIntegratedYouMusicPiPKey @"integratedYouMusicPiP"

static inline BOOL MMIntegratedEnabled(NSString *key) {
    NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    id master = prefs[@"YTMUltimateIsEnabled"];
    if (master != nil && ![master boolValue]) return NO;
    id value = prefs[key];
    return value == nil ? YES : [value boolValue];
}
