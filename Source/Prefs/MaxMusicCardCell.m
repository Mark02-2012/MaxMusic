#import "MaxMusicCardCell.h"

@implementation MaxMusicCardCell

- (void)layoutSubviews {
    [super layoutSubviews];

    // Keep both normal and selected card backgrounds on the full row bounds.
    self.backgroundView.frame = self.bounds;
    self.selectedBackgroundView.frame = self.bounds;

    UIImageView *artworkView = self.imageView;
    UIImage *image = artworkView.image;
    if (image && image.size.width >= 64.0 && image.size.height >= 64.0) {
        CGFloat contentHeight = CGRectGetHeight(self.contentView.bounds);
        CGFloat side = MAX(0.0, contentHeight - 12.0);
        CGRect frame = artworkView.frame;
        side = MIN(side, MIN(frame.size.width, frame.size.height));
        frame.size = CGSizeMake(side, side);
        frame.origin.y = (contentHeight - side) * 0.5;
        artworkView.frame = frame;
        artworkView.contentMode = UIViewContentModeScaleAspectFill;
        artworkView.clipsToBounds = YES;
        artworkView.layer.cornerRadius = 10.0;
        artworkView.layer.cornerCurve = kCACornerCurveContinuous;
    }
}

@end
