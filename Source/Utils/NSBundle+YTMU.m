#import "NSBundle+YTMU.h"

@implementation NSBundle (YTMusicUltimate)

+ (NSBundle *)ytmu_defaultBundle {
    static NSBundle *bundle = nil;
    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
        NSString *tweakBundlePath = [[NSBundle mainBundle] pathForResource:@"MaxMusic" ofType:@"bundle"];
        NSString *rootlessBundlePath = ROOT_PATH_NS(@"/Library/Application Support/MaxMusic.bundle");

        bundle = [NSBundle bundleWithPath:tweakBundlePath ?: rootlessBundlePath];
    });

    return bundle;
}

- (NSString *)ytmu_localizedStringForKey:(NSString *)key {
    // The sentinel lets us tell "missing in this language" apart from a real translation.
    static NSString *const missing = @"\x01<missing>\x01";
    NSString *value = [self localizedStringForKey:key value:missing table:nil];
    if (value.length > 0 && ![value isEqualToString:missing]) return value;

    // Language not supported (or key not translated there): fall back to the English base strings.
    static NSBundle *englishBundle = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *path = [self pathForResource:@"en" ofType:@"lproj"];
        englishBundle = path ? [NSBundle bundleWithPath:path] : nil;
    });
    NSString *english = [englishBundle localizedStringForKey:key value:missing table:nil];
    if (english.length > 0 && ![english isEqualToString:missing]) return english;
    return key;
}

@end
