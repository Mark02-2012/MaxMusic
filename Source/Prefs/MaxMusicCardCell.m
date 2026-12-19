#import "MaxMusicCardCell.h"
#import "../Utils/MaxMusicGlassEffect.h"
@implementation MaxMusicCardCell
+ (UIView *)cardBackgroundViewWithInsets:(UIEdgeInsets)insets cornerRadius:(CGFloat)cornerRadius fallbackColor:(UIColor *)fallbackColor glassTintColor:(UIColor *)glassTintColor borderColor:(UIColor *)borderColor {
    UIView *container = [UIView new];
    container.backgroundColor = UIColor.clearColor;
    container.userInteractionEnabled = NO;
    UIVisualEffect *effect = MaxMusicLiquidGlassIsEnabled() ? MaxMusicCreateNativeGlassEffect(MaxMusicGlassStyleRegular, glassTintColor, YES) : nil;
    UIView *card = effect ? [[UIVisualEffectView alloc] initWithEffect:effect] : [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = effect ? UIColor.clearColor : fallbackColor;
    card.clipsToBounds = YES;
    card.layer.cornerRadius = cornerRadius;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = borderColor.CGColor;
    [container addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [card.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:insets.left],
        [card.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-insets.right],
        [card.topAnchor constraintEqualToAnchor:container.topAnchor constant:insets.top],
        [card.bottomAnchor constraintEqualToAnchor:container.bottomAnchor constant:-insets.bottom]
    ]];
    return container;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.backgroundView.frame = self.bounds;
    self.selectedBackgroundView.frame = self.bounds;
    UIImageView *artworkView = self.imageView;
    UIImage *image = artworkView.image;
    if (!image || image.size.width < 64.0 || image.size.height < 64.0) return;
    CGFloat contentHeight = CGRectGetHeight(self.contentView.bounds);
    CGFloat side = MAX(0.0, contentHeight - 12.0);
    CGRect artworkFrame = artworkView.frame;
    artworkFrame.origin.x = 16.0;
    artworkFrame.origin.y = (contentHeight - side) * 0.5;
    artworkFrame.size = CGSizeMake(side, side);
    artworkView.frame = artworkFrame;
    artworkView.contentMode = UIViewContentModeScaleAspectFill;
    artworkView.clipsToBounds = YES;
    artworkView.layer.cornerRadius = 10.0;
    artworkView.layer.cornerCurve = kCACornerCurveContinuous;
    CGFloat textLeading = CGRectGetMaxX(artworkFrame) + 24.0;
    CGFloat textTrailing = CGRectGetWidth(self.contentView.bounds) - 16.0;
    if (self.accessoryView && self.accessoryView.superview) {
        CGRect accessoryFrame = [self.contentView convertRect:self.accessoryView.frame fromView:self.accessoryView.superview];
        if (CGRectGetMinX(accessoryFrame) < CGRectGetWidth(self.contentView.bounds) && CGRectGetMaxX(accessoryFrame) > textLeading) textTrailing = MIN(textTrailing, CGRectGetMinX(accessoryFrame) - 12.0);
    } else if (self.accessoryType != UITableViewCellAccessoryNone) {
        textTrailing = MIN(textTrailing, CGRectGetWidth(self.contentView.bounds) - 34.0);
    }
    if (!self.textLabel) return;
    CGFloat titleHeight = ceil(self.textLabel.font.lineHeight);
    CGFloat detailHeight = self.detailTextLabel.text.length ? ceil(self.detailTextLabel.font.lineHeight) : 0.0;
    CGFloat spacing = detailHeight > 0 ? 3.0 : 0.0;
    CGFloat labelY = MAX(0.0, (contentHeight - titleHeight - detailHeight - spacing) * 0.5);
    CGFloat labelWidth = MAX(0.0, textTrailing - textLeading);
    self.textLabel.frame = CGRectMake(textLeading, labelY, labelWidth, titleHeight);
    self.textLabel.numberOfLines = 1;
    self.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    if (detailHeight > 0) {
        self.detailTextLabel.frame = CGRectMake(textLeading, labelY + titleHeight + spacing, labelWidth, detailHeight);
        self.detailTextLabel.numberOfLines = 1;
        self.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    }
}
@end
