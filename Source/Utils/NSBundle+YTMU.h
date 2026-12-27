#import <Foundation/Foundation.h>
#import <rootless.h>

NS_ASSUME_NONNULL_BEGIN

@interface NSBundle (YTMusicUltimate)

@property (class, nonatomic, readonly) NSBundle *ytmu_defaultBundle;

// Localized string in the user's language when MaxMusic supports it; otherwise (or when a key is
// missing in that language) the English base string. Never returns an empty string for a known key.
- (NSString *)ytmu_localizedStringForKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END
