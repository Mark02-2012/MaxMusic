#import <UIKit/UIKit.h>
@interface MaxMusicCardCell : UITableViewCell
+ (UIView *)cardBackgroundViewWithInsets:(UIEdgeInsets)insets cornerRadius:(CGFloat)cornerRadius fallbackColor:(UIColor *)fallbackColor glassTintColor:(UIColor *)glassTintColor borderColor:(UIColor *)borderColor;
@end
