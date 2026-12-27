#ifndef YOUMUSICPIP_H_
#define YOUMUSICPIP_H_

// YouMusicPiP (PoomSmart) integrated into MaxMusic.
// AVKit-Header.h is the private AVKit interface header that YouMusicPiP took from YouPiP.
#import "AVKit-Header.h"
#import "../MaxMusicIntegrated.h"

#define CompatibilityModeKey @"CompatibilityModeKey"
#define PiPActivationMethodKey @"PiPActivationMethodKey"
// #define SampleBufferWorkKey @"SampleBufferWorkKey"

// Every integrated hook asks this first, so the MaxMusic switch turns PiP support off at runtime.
static inline BOOL MMYMPEnabled(void) {
    return MMIntegratedEnabled(MMIntegratedYouMusicPiPKey);
}

#endif
