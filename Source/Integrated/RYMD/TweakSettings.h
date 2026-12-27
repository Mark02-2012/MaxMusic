#ifndef TWEAK_SETTINGS_H_
#define TWEAK_SETTINGS_H_

#import <objc/objc.h>

BOOL TweakEnabled();
BOOL VoteSubmissionEnabled();
BOOL ExactLikeNumber();
BOOL ExactDislikeNumber();
BOOL UseRawData();
BOOL UseRYDLikeData();
BOOL ForceShowActionBarCounts();

void enableVoteSubmission(BOOL enabled);

#define EnabledKey @"RYD-ENABLED"
#define EnableVoteSubmissionKey @"RYD-VOTE-SUBMISSION"
#define ExactLikeKey @"RYD-EXACT-LIKE-NUMBER"
#define ExactDislikeKey @"RYD-EXACT-NUMBER"
#define UseRawDataKey @"RYD-USE-RAW-DATA"
#define UseRYDLikeDataKey @"RYD-USE-LIKE-DATA"
#define ForceActionBarCountsKey @"RYD-FORCE-ACTION-BAR-COUNTS"

#endif
