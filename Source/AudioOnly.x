#import <Foundation/Foundation.h>

// "Audio-only mode": always start in the song version, like the Premium option.
static BOOL MMAudioOnly(void) {
    NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"YTMUltimate"];
    return [prefs[@"YTMUltimateIsEnabled"] boolValue] && [prefs[@"audioOnlyMode"] boolValue];
}

%hook YTUserDefaults
- (BOOL)noVideoModeEnabled { return MMAudioOnly() ? YES : %orig; }
%end

%hook YTMSettings
- (BOOL)noVideoModeEnabled { return MMAudioOnly() ? YES : %orig; }
- (BOOL)initialFormatAudioOnly { return MMAudioOnly() ? YES : %orig; }
%end

%hook YTMSettingsImpl
- (BOOL)noVideoModeEnabled { return MMAudioOnly() ? YES : %orig; }
- (BOOL)initialFormatAudioOnly { return MMAudioOnly() ? YES : %orig; }
%end

%hook YTIAudioConfig
- (BOOL)hasPlayAudioOnly { return MMAudioOnly() ? YES : %orig; }
- (BOOL)playAudioOnly { return MMAudioOnly() ? YES : %orig; }
%end
