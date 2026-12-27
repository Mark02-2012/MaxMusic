#import "DownloadBanner.h"
#import "Headers/Localization.h"

static const CGFloat kExpandedHeight = 72.0;
static const CGFloat kExpandedMaxWidth = 420.0;
static const CGFloat kCollapsedHeight = 40.0;
static const CGFloat kCollapsedRing = 26.0;

static UIColor *YTMUBannerAccent(void) {
    return [UIColor colorWithRed:1.0 green:0.18 blue:0.27 alpha:1.0];
}

#pragma mark - Progress ring

@interface YTMUProgressRing : UIView
@property (nonatomic) CGFloat lineWidth;
- (void)setProgress:(float)progress animated:(BOOL)animated;
@end

@implementation YTMUProgressRing {
    CAShapeLayer *_track;
    CAShapeLayer *_fill;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _lineWidth = 3.0;
        _track = [CAShapeLayer layer];
        _track.fillColor = UIColor.clearColor.CGColor;
        _track.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        [self.layer addSublayer:_track];

        _fill = [CAShapeLayer layer];
        _fill.fillColor = UIColor.clearColor.CGColor;
        _fill.strokeColor = YTMUBannerAccent().CGColor;
        _fill.lineCap = kCALineCapRound;
        _fill.strokeEnd = 0;
        [self.layer addSublayer:_fill];
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat inset = self.lineWidth / 2.0;
    CGRect box = CGRectInset(self.bounds, inset, inset);
    CGPoint center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:center radius:MIN(box.size.width, box.size.height) / 2.0
                                                    startAngle:-M_PI_2 endAngle:-M_PI_2 + 2 * M_PI clockwise:YES];
    for (CAShapeLayer *layer in @[_track, _fill]) {
        layer.frame = self.bounds;
        layer.path = path.CGPath;
        layer.lineWidth = self.lineWidth;
    }
}

- (void)setProgress:(float)progress animated:(BOOL)animated {
    progress = MAX(0.0f, MIN(1.0f, progress));
    [CATransaction begin];
    if (!animated) [CATransaction setDisableActions:YES];
    else [CATransaction setAnimationDuration:0.25];
    _fill.strokeEnd = progress;
    [CATransaction commit];
}
@end

#pragma mark - Banner

@implementation YTMUDownloadBanner {
    UIVisualEffectView *_background;
    YTMUProgressRing *_ring;
    UIImageView *_icon;
    UILabel *_titleLabel;
    UILabel *_trackLabel;
    UILabel *_resultLabel;
    UILabel *_compactLabel;
    UIButton *_closeButton;
    BOOL _collapsed;
    BOOL _dismissing;
    BOOL _cancelling;
    BOOL _finished;
}

+ (instancetype)presentInWindow:(UIWindow *)window {
    if (!window) return nil;
    YTMUDownloadBanner *banner = [[YTMUDownloadBanner alloc] initWithFrame:CGRectZero];
    [window addSubview:banner];
    banner.frame = [banner targetFrame];
    [banner layoutIfNeeded];

    // Slide down from above the screen.
    banner.transform = CGAffineTransformMakeTranslation(0, -(CGRectGetMaxY(banner.frame) + 20));
    banner.alpha = 0;
    [UIView animateWithDuration:0.55 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.4 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        banner.transform = CGAffineTransformIdentity;
        banner.alpha = 1;
    } completion:nil];
    return banner;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.35;
        self.layer.shadowRadius = 18;
        self.layer.shadowOffset = CGSizeMake(0, 8);
        self.accessibilityTraits = UIAccessibilityTraitUpdatesFrequently;

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterialDark];
        _background = [[UIVisualEffectView alloc] initWithEffect:blur];
        _background.clipsToBounds = YES;
        if (@available(iOS 13.0, *)) _background.layer.cornerCurve = kCACornerCurveContinuous;
        _background.layer.borderWidth = 0.5;
        _background.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
        [self addSubview:_background];
        UIView *content = _background.contentView;

        _ring = [[YTMUProgressRing alloc] initWithFrame:CGRectZero];
        [content addSubview:_ring];

        UIImageSymbolConfiguration *iconConfig = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightBold];
        _icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.down" withConfiguration:iconConfig]];
        _icon.tintColor = UIColor.whiteColor;
        _icon.contentMode = UIViewContentModeCenter;
        [content addSubview:_icon];

        _titleLabel = [UILabel new];
        _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        _titleLabel.textColor = UIColor.whiteColor;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [content addSubview:_titleLabel];

        _trackLabel = [UILabel new];
        _trackLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        _trackLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.62];
        _trackLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [content addSubview:_trackLabel];

        _resultLabel = [UILabel new];
        _resultLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        _resultLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [content addSubview:_resultLabel];

        _compactLabel = [UILabel new];
        _compactLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
        _compactLabel.textColor = UIColor.whiteColor;
        _compactLabel.alpha = 0;
        [content addSubview:_compactLabel];

        _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
        [_closeButton setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:closeConfig] forState:UIControlStateNormal];
        _closeButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.85];
        _closeButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        _closeButton.accessibilityLabel = LOC(@"MM_STOP_DOWNLOADING");
        [_closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
        [content addSubview:_closeButton];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];
    }
    return self;
}

#pragma mark Layout

// Collapsed pill: just wide enough for the ring and the count, so it stays
// centered with even padding.
- (CGFloat)collapsedWidth {
    CGFloat inset = (kCollapsedHeight - kCollapsedRing) / 2.0;
    NSString *text = _compactLabel.text.length > 0 ? _compactLabel.text : @"0/0";
    CGFloat textWidth = ceil([text sizeWithAttributes:@{ NSFontAttributeName: _compactLabel.font }].width);
    return inset + kCollapsedRing + 8.0 + textWidth + 14.0;
}

- (CGRect)targetFrame {
    UIView *host = self.superview;
    if (!host) return CGRectZero;
    CGFloat width = host.bounds.size.width;
    CGFloat top = MAX(host.safeAreaInsets.top, 20.0) + 6.0;
    if (_collapsed) {
        CGFloat pillWidth = [self collapsedWidth];
        return CGRectMake(round((width - pillWidth) / 2.0), top, pillWidth, kCollapsedHeight);
    }
    CGFloat cardWidth = MIN(width - 24.0, kExpandedMaxWidth);
    return CGRectMake(round((width - cardWidth) / 2.0), top, cardWidth, kExpandedHeight);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat radius = _collapsed ? bounds.size.height / 2.0 : 22.0;
    _background.frame = bounds;
    _background.layer.cornerRadius = radius;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;

    if (_collapsed) {
        CGFloat inset = (bounds.size.height - kCollapsedRing) / 2.0;
        _ring.lineWidth = 2.5;
        _ring.frame = CGRectMake(inset, inset, kCollapsedRing, kCollapsedRing);
        _icon.frame = _ring.frame;
        CGFloat labelX = CGRectGetMaxX(_ring.frame) + 8;
        _compactLabel.frame = CGRectMake(labelX, 0, MAX(0, bounds.size.width - labelX - 14), bounds.size.height);
        return;
    }

    CGFloat ring = 40.0;
    _ring.lineWidth = 3.0;
    _ring.frame = CGRectMake(14, (bounds.size.height - ring) / 2.0, ring, ring);
    _icon.frame = _ring.frame;

    CGFloat close = 28.0;
    _closeButton.frame = CGRectMake(bounds.size.width - close - 14, (bounds.size.height - close) / 2.0, close, close);
    _closeButton.layer.cornerRadius = close / 2.0;

    CGFloat textX = CGRectGetMaxX(_ring.frame) + 12;
    CGFloat textRight = _closeButton.hidden ? (bounds.size.width - 16.0) : (CGRectGetMinX(_closeButton.frame) - 10.0);
    CGFloat textWidth = textRight - textX;
    BOOL hasResult = _resultLabel.attributedText.length > 0;
    CGFloat lines = hasResult ? 54.0 : 38.0;
    CGFloat y = (bounds.size.height - lines) / 2.0;
    _titleLabel.frame = CGRectMake(textX, y, textWidth, 20);
    _trackLabel.frame = CGRectMake(textX, y + 20, textWidth, 18);
    _resultLabel.frame = CGRectMake(textX, y + 38, textWidth, 16);
    _resultLabel.hidden = !hasResult;
}

- (void)applyCollapsed:(BOOL)collapsed {
    if (_collapsed == collapsed || _dismissing) return;
    _collapsed = collapsed;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.3 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.frame = [self targetFrame];
        CGFloat expandedAlpha = collapsed ? 0 : 1;
        self->_titleLabel.alpha = expandedAlpha;
        self->_trackLabel.alpha = expandedAlpha;
        self->_resultLabel.alpha = expandedAlpha;
        self->_closeButton.alpha = expandedAlpha;
        self->_compactLabel.alpha = collapsed ? 1 : 0;
        [self layoutIfNeeded];
    } completion:nil];
}

// Stays above anything the app presents later (the player, sheets).
- (void)bringToFront {
    if (self.superview) [self.superview bringSubviewToFront:self];
}

#pragma mark Gestures

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    CGFloat dy = [pan translationInView:self].y;
    if (pan.state == UIGestureRecognizerStateChanged) {
        // Rubber-band follow.
        CGFloat follow = dy < 0 ? dy * 0.5 : dy * 0.25;
        self.transform = CGAffineTransformMakeTranslation(0, follow);
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat velocity = [pan velocityInView:self].y;
        [UIView animateWithDuration:0.3 animations:^{ self.transform = CGAffineTransformIdentity; }];
        if (dy < -18 || velocity < -300) [self applyCollapsed:YES];
        else if (dy > 18 || velocity > 300) [self applyCollapsed:NO];
    }
}

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (_collapsed) [self applyCollapsed:NO];
}

#pragma mark Content

- (void)setTitle:(NSString *)title {
    _title = [title copy];
    _titleLabel.text = title;
    [self updateAccessibility];
    [self bringToFront];
}

- (void)setTrackName:(NSString *)trackName {
    _trackName = [trackName copy];
    _trackLabel.text = trackName;
    [self updateAccessibility];
}

- (void)setCountText:(NSString *)countText {
    if ([countText isEqualToString:_countText]) return;
    _countText = [countText copy];
    _compactLabel.text = countText;
    if (_collapsed && !_dismissing) {
        CGRect target = [self targetFrame];
        if (fabs(target.size.width - self.frame.size.width) > 0.5) {
            [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{
                self.frame = target;
                [self layoutIfNeeded];
            } completion:nil];
        }
    }
}

- (void)setProgress:(float)progress animated:(BOOL)animated {
    [_ring setProgress:progress animated:animated];
}

- (void)showResult:(YTMUBannerResult)result title:(NSString *)title {
    NSString *symbol, *verb;
    UIColor *color;
    switch (result) {
        case YTMUBannerResultSaved:
            symbol = @"checkmark.circle.fill"; verb = LOC(@"MM_SAVED");
            color = [UIColor colorWithRed:0.20 green:0.84 blue:0.42 alpha:1.0];
            break;
        case YTMUBannerResultAlreadyHad:
            symbol = @"checkmark.circle"; verb = LOC(@"MM_ALREADY_DOWNLOADED");
            color = [UIColor colorWithWhite:1.0 alpha:0.55];
            break;
        default:
            symbol = @"exclamationmark.circle.fill"; verb = LOC(@"MM_SKIPPED");
            color = [UIColor colorWithRed:1.0 green:0.42 blue:0.38 alpha:1.0];
            break;
    }
    NSString *text = title.length > 0 ? [NSString stringWithFormat:@" %@ · %@", verb, title] : [@" " stringByAppendingString:verb];

    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
    NSTextAttachment *attachment = [NSTextAttachment new];
    attachment.image = [[UIImage systemImageNamed:symbol withConfiguration:config] imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
    NSMutableAttributedString *line = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
    [line appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:@{
        NSForegroundColorAttributeName: color,
        NSFontAttributeName: _resultLabel.font
    }]];

    BOOL wasEmpty = _resultLabel.attributedText.length == 0;
    _resultLabel.attributedText = line;
    if (wasEmpty) {
        [UIView animateWithDuration:0.25 animations:^{ [self setNeedsLayout]; [self layoutIfNeeded]; }];
    }
}

- (void)showCompletionWithResult:(YTMUBannerResult)result title:(NSString *)title detail:(NSString *)detail {
    _finished = YES;
    _cancelling = NO;
    _closeButton.hidden = YES;
    _closeButton.enabled = NO;
    self.title = title.length > 0 ? title : LOC(@"MM_DOWNLOAD_COMPLETE");
    self.trackName = detail;
    [self setProgress:1.0 animated:YES];

    NSString *symbol = result == YTMUBannerResultSkipped ? @"exclamationmark.circle.fill" : @"checkmark";
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightBold];
    _icon.image = [UIImage systemImageNamed:symbol withConfiguration:config];
    _icon.tintColor = result == YTMUBannerResultSkipped ? [UIColor colorWithRed:1.0 green:0.42 blue:0.38 alpha:1.0] : [UIColor colorWithRed:0.20 green:0.84 blue:0.42 alpha:1.0];
    [self showResult:result title:nil];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self bringToFront];
    if (_collapsed) [self applyCollapsed:NO];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self_ = weakSelf;
        if (self_ && self_->_finished) [self_ dismiss];
    });
}

- (void)showCancelling {
    _cancelling = YES;
    self.title = LOC(@"MM_STOPPING");
    _trackLabel.text = nil;
    _closeButton.enabled = NO;
}

- (void)updateAccessibility {
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = [NSString stringWithFormat:@"%@. %@", _title ?: @"", _trackName ?: @""];
}

#pragma mark Actions

- (UIViewController *)topViewController {
    UIViewController *vc = self.window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)closeTapped {
    if (_cancelling) return;
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LOC(@"MM_STOP_DOWNLOADING_TITLE")
                                                                     message:LOC(@"MM_STOP_DOWNLOADING_MESSAGE")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LOC(@"MM_KEEP_DOWNLOADING") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LOC(@"MM_STOP") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) self_ = weakSelf;
        if (!self_ || self_->_cancelling) return;
        [self_ showCancelling];
        if (self_.cancelHandler) self_.cancelHandler();
    }]];
    [[self topViewController] presentViewController:confirm animated:YES completion:nil];
}

- (void)dismiss {
    if (_dismissing) return;
    _dismissing = YES;
    [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.transform = CGAffineTransformMakeTranslation(0, -(CGRectGetMaxY(self.frame) + 20));
        self.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

@end

