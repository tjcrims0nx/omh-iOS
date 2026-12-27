//
//  OMHStatusOverlayView.m
//  OMH
//

#import "OMHStatusOverlayView.h"

static UIColor *OMHLaunchRGB(unsigned rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 255) / 255.0
                           green:((rgb >> 8) & 255) / 255.0
                            blue:(rgb & 255) / 255.0 alpha:1];
}

static UIFont *OMHScaled(UIFont *font, UIFontTextStyle style) {
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:font];
}

@interface OMHStatusOverlayView ()
@property (nonatomic) NSLayoutConstraint *logHeight;
@property (nonatomic, copy, nullable) NSString *measuredDetail;
@property (nonatomic) UILabel *titleLabel;
@property (nonatomic) UILabel *subtitleLabel;
@property (nonatomic) UILabel *messageLabel;
@property (nonatomic) UILabel *elapsedLabel;
@property (nonatomic) UIActivityIndicatorView *spinner;
@property (nonatomic) UIImageView *staticLoadingIcon;
@property (nonatomic) BOOL loadingVisible;
@property (nonatomic) NSUInteger presentationGeneration;
@property (nonatomic) UITextView *logView;
@property (nonatomic) UIButton *retryButton;
@property (nonatomic) UIButton *terminalButton;
@property (nonatomic) UIButton *logButton;
@property (nonatomic) UIStackView *buttons;
@property (nonatomic, nullable) NSDate *startedAt;
@property (nonatomic, nullable) NSDate *progressStartedAt;
@property (nonatomic) NSTimeInterval expected;
@property (nonatomic) UIProgressView *progress;
@property (nonatomic, nullable) NSTimer *timer;
@property (nonatomic, readwrite, getter=isShowingFailure) BOOL showingFailure;
@end

@implementation OMHStatusOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        self.backgroundColor = OMHLaunchRGB(0x100C17);
        self.tintColor = OMHLaunchRGB(0xC9A1FF);
        self.accessibilityIdentifier = @"omh.overlay";

        UILabel *title = [UILabel new];
        title.text = @"OpenMind Harness";
        title.font = OMHScaled([UIFont systemFontOfSize:36 weight:UIFontWeightBold], UIFontTextStyleLargeTitle);
        title.adjustsFontForContentSizeCategory = YES;
        title.numberOfLines = 0;
        title.accessibilityTraits |= UIAccessibilityTraitHeader;
        title.textColor = OMHLaunchRGB(0xF7F2FC);
        title.textAlignment = NSTextAlignmentCenter;
        self.titleLabel = title;

        UILabel *subtitle = [UILabel new];
        subtitle.text = @"On-device Linux guest";
        subtitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        subtitle.adjustsFontForContentSizeCategory = YES;
        subtitle.numberOfLines = 0;
        subtitle.textColor = OMHLaunchRGB(0xC6B9D2);
        subtitle.textAlignment = NSTextAlignmentCenter;
        self.subtitleLabel = subtitle;

        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.hidesWhenStopped = YES;
        spinner.color = self.tintColor;
        self.spinner = spinner;
        spinner.accessibilityElementsHidden = YES;

        UIImageView *staticLoadingIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"hourglass"]];
        staticLoadingIcon.tintColor = self.tintColor;
        staticLoadingIcon.contentMode = UIViewContentModeScaleAspectFit;
        staticLoadingIcon.isAccessibilityElement = NO;
        staticLoadingIcon.hidden = YES;
        NSLayoutConstraint *iconHeight = [staticLoadingIcon.heightAnchor constraintEqualToConstant:20];
        iconHeight.priority = 999;
        iconHeight.active = YES;
        [staticLoadingIcon.widthAnchor constraintEqualToConstant:20].active = YES;
        self.staticLoadingIcon = staticLoadingIcon;

        UILabel *message = [UILabel new];
        message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        message.adjustsFontForContentSizeCategory = YES;
        message.textColor = UIColor.labelColor;
        message.textAlignment = NSTextAlignmentCenter;
        message.numberOfLines = 0;
        message.accessibilityIdentifier = @"omh.overlay.message";
        [message.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
        self.messageLabel = message;

        UIProgressView *progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        progress.trackTintColor = [UIColor.secondaryLabelColor colorWithAlphaComponent:0.25];
        progress.progressTintColor = self.tintColor;
        progress.layer.cornerRadius = 2;
        progress.clipsToBounds = YES;
        progress.accessibilityIdentifier = @"omh.overlay.progress";
        self.progress = progress;

        UILabel *elapsed = [UILabel new];
        elapsed.font = OMHScaled([UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightRegular], UIFontTextStyleSubheadline);
        elapsed.adjustsFontForContentSizeCategory = YES;
        elapsed.numberOfLines = 0;
        elapsed.textColor = OMHLaunchRGB(0xC6B9D2);
        elapsed.textAlignment = NSTextAlignmentCenter;
        elapsed.accessibilityIdentifier = @"omh.overlay.elapsed";
        self.elapsedLabel = elapsed;

        UITextView *log = [UITextView new];
        log.editable = NO;
        log.selectable = YES;
        log.font = OMHScaled([UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular], UIFontTextStyleBody);
        log.adjustsFontForContentSizeCategory = YES;
        log.accessibilityLabel = @"Recent startup log";
        log.textColor = OMHLaunchRGB(0xE1D6EA);
        log.backgroundColor = OMHLaunchRGB(0x1B1623);
        log.layer.cornerRadius = 12;
        log.layer.borderWidth = 1;
        log.layer.borderColor = [OMHLaunchRGB(0x72F5A7) colorWithAlphaComponent:0.8].CGColor;
        log.textContainerInset = UIEdgeInsetsMake(12, 10, 12, 10);
        log.accessibilityIdentifier = @"omh.overlay.log";
        self.logView = log;

        self.retryButton = [self buttonWithTitle:@"Retry" symbol:@"arrow.clockwise" action:@selector(retryTapped) prominent:YES];
        self.retryButton.accessibilityIdentifier = @"omh.overlay.retry";
        self.terminalButton = [self buttonWithTitle:@"Terminal" symbol:@"terminal" action:@selector(terminalTapped) prominent:NO];
        self.logButton = [self buttonWithTitle:@"Full log" symbol:@"doc.text" action:@selector(logTapped) prominent:NO];

        self.terminalButton.enabled = NO;
        self.retryButton.enabled = NO;
        self.terminalButton.accessibilityIdentifier = @"omh.overlay.terminal";
        self.logButton.accessibilityIdentifier = @"omh.overlay.fullLog";

        UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[self.retryButton, self.terminalButton, self.logButton]];
        buttons.axis = UILayoutConstraintAxisHorizontal;
        buttons.spacing = 12;
        buttons.alignment = UIStackViewAlignmentCenter;
        self.buttons = buttons;

        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle, spinner, staticLoadingIcon, message, progress, elapsed, buttons, log]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 10;
        [stack setCustomSpacing:2 afterView:title];
        [stack setCustomSpacing:28 afterView:subtitle];
        [stack setCustomSpacing:18 afterView:elapsed];
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        // Keep the group centered when it fits. Smaller windows and larger text
        // grow the scroll content rather than clipping the log or its controls.
        UIScrollView *scroll = [UIScrollView new];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        [self addSubview:scroll];
        UIView *canvas = [UIView new];
        canvas.translatesAutoresizingMaskIntoConstraints = NO;
        [scroll addSubview:canvas];
        [canvas addSubview:stack];

        NSLayoutConstraint *stableWidth = [stack.widthAnchor constraintEqualToAnchor:canvas.widthAnchor constant:-32];
        stableWidth.priority = UILayoutPriorityDefaultHigh;
        NSLayoutConstraint *viewport = [canvas.heightAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.heightAnchor];
        viewport.priority = 249;
        self.logHeight = [log.heightAnchor constraintEqualToConstant:208];
        NSLayoutConstraint *progressHeight = [progress.heightAnchor constraintEqualToConstant:4];
        progressHeight.priority = 999; // UIStackView collapses hidden rows to zero.
        [NSLayoutConstraint activateConstraints:@[
            [scroll.topAnchor constraintEqualToAnchor:self.safeAreaLayoutGuide.topAnchor],
            [scroll.bottomAnchor constraintEqualToAnchor:self.safeAreaLayoutGuide.bottomAnchor],
            [scroll.leadingAnchor constraintEqualToAnchor:self.safeAreaLayoutGuide.leadingAnchor],
            [scroll.trailingAnchor constraintEqualToAnchor:self.safeAreaLayoutGuide.trailingAnchor],
            [canvas.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
            [canvas.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
            [canvas.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
            [canvas.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
            [canvas.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
            [canvas.heightAnchor constraintGreaterThanOrEqualToAnchor:scroll.frameLayoutGuide.heightAnchor],
            viewport,
            [stack.topAnchor constraintGreaterThanOrEqualToAnchor:canvas.topAnchor constant:16],
            [stack.bottomAnchor constraintLessThanOrEqualToAnchor:canvas.bottomAnchor constant:-16],
            [stack.centerXAnchor constraintEqualToAnchor:canvas.centerXAnchor],
            [stack.centerYAnchor constraintEqualToAnchor:canvas.centerYAnchor],
            [stack.widthAnchor constraintLessThanOrEqualToAnchor:canvas.widthAnchor constant:-32],
            [stack.widthAnchor constraintLessThanOrEqualToConstant:720],
            stableWidth,
            [title.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
            [subtitle.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
            [message.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
            [elapsed.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
            [progress.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-40],
            progressHeight,
            [log.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
            [buttons.widthAnchor constraintLessThanOrEqualToAnchor:stack.widthAnchor],
            self.logHeight,
        ]];
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(reduceMotionChanged:)
                                                   name:UIAccessibilityReduceMotionStatusDidChangeNotification
                                                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self.timer invalidate];
}

- (void)reduceMotionChanged:(NSNotification *)notification {
    [self updateLoadingIndicator];
}

- (void)updateLoadingIndicator {
    BOOL animated = self.loadingVisible && !UIAccessibilityIsReduceMotionEnabled();
    self.staticLoadingIcon.hidden = !self.loadingVisible || animated;
    self.spinner.hidden = !animated;
    if (animated)
        [self.spinner startAnimating];
    else
        [self.spinner stopAnimating];
}

- (void)layoutSubviews {
    CGFloat width = CGRectGetWidth(self.bounds) - self.safeAreaInsets.left - self.safeAreaInsets.right;
    CGFloat height = CGRectGetHeight(self.bounds);
    BOOL vertical = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)
                 || width < (self.retryButton.hidden ? 300 : 420);
    UILayoutConstraintAxis axis = vertical ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    if (self.buttons.axis != axis)
        self.buttons.axis = axis;
    CGFloat logHeight = height < 420 ? 176 : (width >= 600 ? 252 : 208);
    if (self.logHeight.constant != logHeight)
        self.logHeight.constant = logHeight;
    [super layoutSubviews];
}

- (void)setTerminalAvailable:(BOOL)available {
    self.terminalButton.enabled = available;
    self.terminalButton.accessibilityHint = available ? nil : @"Available after the local guest starts.";
}

- (void)setServiceRetryAvailable:(BOOL)available {
    self.retryButton.enabled = available;
    self.retryButton.accessibilityHint = available ? @"Restarts the harness service." : @"Unavailable until the local guest starts.";
}

- (void)setDocumentRetryAvailable:(BOOL)available {
    self.retryButton.enabled = available;
    self.retryButton.accessibilityHint = available ? @"Reloads the workspace document without restarting the service." : @"Document reload unavailable.";
}

- (UIButton *)buttonWithTitle:(NSString *)title symbol:(NSString *)symbol action:(SEL)action prominent:(BOOL)prominent {
    UIButtonConfiguration *conf = prominent ? [UIButtonConfiguration filledButtonConfiguration] : [UIButtonConfiguration grayButtonConfiguration];
    conf.title = title;
    conf.image = [UIImage systemImageNamed:symbol];
    conf.imagePadding = 6;
    conf.baseBackgroundColor = prominent ? OMHLaunchRGB(0x6536A5) : OMHLaunchRGB(0x30263F);
    conf.baseForegroundColor = OMHLaunchRGB(0xF7F2FC);
    conf.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    UIButton *b = [UIButton buttonWithConfiguration:conf primaryAction:nil];
    NSLayoutConstraint *hitHeight = [b.heightAnchor constraintGreaterThanOrEqualToConstant:44];
    hitHeight.priority = 999; // A hidden Retry must collapse in a vertical row.
    hitHeight.active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)retryTapped { if (self.retryButton.enabled && self.retryHandler) self.retryHandler(); }
- (void)terminalTapped { if (self.terminalHandler) self.terminalHandler(); }
- (void)logTapped { if (self.logHandler) self.logHandler(); }

- (void)showStarting:(NSString *)message {
    self.presentationGeneration++;
    [self.layer removeAllAnimations];
    self.alpha = 1;
    self.hidden = NO;
    [self.superview setNeedsLayout];
    self.showingFailure = NO;
    self.messageLabel.text = message;
    self.messageLabel.textColor = UIColor.labelColor;
    self.loadingVisible = YES;
    [self updateLoadingIndicator];
    self.progress.hidden = NO;
    self.progress.alpha = 0;
    self.retryButton.hidden = YES;
    [self setNeedsLayout];
    self.terminalButton.hidden = NO;
    self.logButton.hidden = NO;
    if (self.startedAt == nil) {
        self.startedAt = NSDate.date;
        [self.timer invalidate];
        __weak typeof(self) weakSelf = self;
        self.timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) { [weakSelf tick]; }];
        [self tick];
    }
}

- (void)setDeterminateProgress:(double)fraction detail:(NSString *)detail {
    self.progressStartedAt = nil;
    self.expected = 0;
    self.progress.hidden = NO;
    self.progress.alpha = fraction < 0 ? 0 : 1;
    if (fraction >= 0)
        [self.progress setProgress:(float) MIN(fraction, 1.0) animated:!UIAccessibilityIsReduceMotionEnabled()];
    self.measuredDetail = [detail copy];
    [self tick];
}

- (void)setProgressStartedAt:(NSDate *)startedAt expected:(NSTimeInterval)expected {
    self.measuredDetail = nil;
    self.progressStartedAt = startedAt;
    self.expected = expected;
    self.progress.hidden = NO;
    self.progress.alpha = startedAt == nil ? 0 : 1;
    [self tick];
}

- (void)showFailure:(NSString *)message {
    self.presentationGeneration++;
    [self.layer removeAllAnimations];
    self.alpha = 1;
    self.hidden = NO;
    [self.superview setNeedsLayout];
    self.showingFailure = YES;
    self.progress.hidden = YES;
    NSString *elapsed = self.startedAt ? [NSString stringWithFormat:@"%.0f s elapsed", MAX(0, -self.startedAt.timeIntervalSinceNow)] : self.elapsedLabel.text;
    [self stopTimer];
    self.messageLabel.text = message;
    self.messageLabel.textColor = UIColor.systemRedColor;
    self.loadingVisible = NO;
    [self updateLoadingIndicator];
    self.retryButton.hidden = NO;
    self.terminalButton.hidden = NO;
    self.logButton.hidden = NO;
    self.elapsedLabel.text = elapsed;
    [self setNeedsLayout];
}

- (void)hide {
    if (self.hidden)
        return;
    [self stopTimer];
    self.showingFailure = NO;
    self.loadingVisible = NO;
    [self updateLoadingIndicator];
    NSUInteger generation = ++self.presentationGeneration;
    [UIView animateWithDuration:(UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.25) animations:^{ self.alpha = 0; } completion:^(BOOL finished) {
        if (finished && generation == self.presentationGeneration) {
            self.hidden = YES;
            self.alpha = 1;
            [self.superview setNeedsLayout];
        }
    }];
}

- (void)setLogText:(NSString *)text {
    BOOL following = !self.logView.isDragging && !self.logView.isDecelerating
        && self.logView.contentOffset.y + self.logView.bounds.size.height >= self.logView.contentSize.height - 32;
    self.logView.text = text;
    if (following && text.length)
        [self.logView scrollRangeToVisible:NSMakeRange(text.length - 1, 1)];
}

- (void)tick {
    if (self.startedAt == nil)
        return;
    NSTimeInterval t = -self.startedAt.timeIntervalSinceNow;
    if (self.progressStartedAt == nil || self.expected <= 0) {
        self.elapsedLabel.text = self.measuredDetail.length
            ? [NSString stringWithFormat:@"%.0f s elapsed · %@", t, self.measuredDetail]
            : [NSString stringWithFormat:@"%.0f s elapsed", t];
        return;
    }
    NSTimeInterval done = -self.progressStartedAt.timeIntervalSinceNow;
    NSTimeInterval left = self.expected - done;
    // Asymptotic fill: never reaches 100% until the server really answers.
    float fraction = done < self.expected ? (float) (done / self.expected) * 0.9f
                                          : 0.9f + 0.1f * (float) (1 - exp(-(done - self.expected) / 15.0));
    [self.progress setProgress:fraction animated:!UIAccessibilityIsReduceMotionEnabled()];
    if (left > 0.5)
        self.elapsedLabel.text = [NSString stringWithFormat:@"%.0f s elapsed · about %.0f s left", done, left];
    else
        self.elapsedLabel.text = [NSString stringWithFormat:@"%.0f s elapsed · almost there (this device usually takes ~%.0f s)", done, self.expected];
}

- (void)stopTimer {
    [self.timer invalidate];
    self.timer = nil;
    self.startedAt = nil;
    self.progressStartedAt = nil;
    self.measuredDetail = nil;
    [self.progress setProgress:0 animated:NO];
}

@end
