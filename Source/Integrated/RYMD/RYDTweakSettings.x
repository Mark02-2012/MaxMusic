#import <Foundation/NSDictionary.h>
#import <Foundation/NSUserDefaults.h>
#import <Foundation/NSValue.h>
#import <dispatch/dispatch.h>
#import "TweakSettings.h"

static void rydRegisterDefaults(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [[NSUserDefaults standardUserDefaults] registerDefaults:@{
            EnabledKey: @YES,
            ForceActionBarCountsKey: @YES,
        }];
    });
}

BOOL TweakEnabled() {
    rydRegisterDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:EnabledKey];
}

BOOL VoteSubmissionEnabled() {
    return [[NSUserDefaults standardUserDefaults] boolForKey:EnableVoteSubmissionKey];
}

BOOL ExactLikeNumber() {
    return [[NSUserDefaults standardUserDefaults] boolForKey:ExactLikeKey];
}

BOOL ExactDislikeNumber() {
    return [[NSUserDefaults standardUserDefaults] boolForKey:ExactDislikeKey];
}

BOOL UseRawData() {
    return [[NSUserDefaults standardUserDefaults] boolForKey:UseRawDataKey];
}

BOOL UseRYDLikeData() {
    return [[NSUserDefaults standardUserDefaults] boolForKey:UseRYDLikeDataKey];
}

BOOL ForceShowActionBarCounts() {
    rydRegisterDefaults();
    return [[NSUserDefaults standardUserDefaults] boolForKey:ForceActionBarCountsKey];
}

void enableVoteSubmission(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:EnableVoteSubmissionKey];
}
