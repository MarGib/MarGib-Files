#import "MGUpdateBar.h"
#import "MGLocalization.h"
#import "MGUpdate.h"
#import "MGUpdateChoice.h"
#import "MGVisuals.h"

@implementation MGUpdateBar {
    NSTextField *_text;
    MGProgressBar *_bar;
    MGButton *_news, *_go, *_cancel;
    MGUpdateState _shown;
}

enum { Height = 38, RoomForNews = 640 };

- (instancetype)init {
    if (!(self = [super init])) return nil;
    __weak MGUpdateBar *me = self;
    MGTheme *theme = MGTheme.current;
    NSImageView *icon = [NSImageView imageViewWithImage:MGSymbol(@"arrow.down.app.fill", nil)];
    icon.contentTintColor = theme.accent;
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightRegular];
    _text = MGLabel(@"", theme.text);
    _text.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    _bar = [MGProgressBar new];
    [_bar.widthAnchor constraintEqualToConstant:140].active = YES;
    _news = [MGButton title:L(@"What’s New") run:^{ [NSWorkspace.sharedWorkspace openURL:MGUpdate.shared.found.page]; }];
    _go = [MGButton title:L(@"Update and Restart") run:^{ MGUpdateBar *bar = me; if (MGUpdate.shared.differ && MGUpdate.shared.state == MGUpdateAvailable) MGChooseUpdate(bar.window, NO, nil); else [MGUpdate.shared install]; }];
    _go.bezelColor = theme.accent;
    _cancel = [MGButton title:L(@"Cancel") run:^{ [MGUpdate.shared cancel]; }];
    for (NSView *v in @[icon, _bar, _news, _go, _cancel]) {
        [v setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [v setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    NSStackView *row = MGRow(@[icon, _text, MGSpacer(), _bar, _news, _go, _cancel]);
    row.spacing = 10;
    row.detachesHiddenViews = YES;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:row];
    [NSLayoutConstraint activateConstraints:@[[self.heightAnchor constraintEqualToConstant:Height],
        [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12], [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
        [row.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]]];
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityGroupRole;
    [self update];
    return self;
}

- (void)drawRect:(NSRect)dirty {
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:10 yRadius:10];
    [[MGTheme.current.accent colorWithAlphaComponent:0.14] set];
    [shape fill];
    [[MGTheme.current.accent colorWithAlphaComponent:0.45] set];
    [shape stroke];
}

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self arrange]; }
- (void)arrange { _news.hidden = MGUpdate.shared.state != MGUpdateAvailable || !MGUpdate.shared.found.page || self.bounds.size.width < RoomForNews; }

- (void)update {
    MGUpdate *update = MGUpdate.shared;
    MGUpdateState state = update.state;
    self.hidden = state == MGUpdateNone;
    if (self.hidden) return;
    NSString *format = state == MGUpdateLoading ? L(@"Downloading MarGib Files %@…") : state == MGUpdatePreparing ? L(@"Checking MarGib Files %@…")
        : state == MGUpdateWaiting ? L(@"MarGib Files %@ starts as soon as the current work is finished.") : L(@"MarGib Files %@ is available.");
    NSString *text = [NSString stringWithFormat:format, update.found.version];
    if (![_text.stringValue isEqualToString:text]) {
        _text.stringValue = _text.toolTip = self.accessibilityLabel = text;
        if (state != MGUpdateReady && self.window) NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
    }
    _bar.hidden = state != MGUpdateLoading && state != MGUpdatePreparing;
    _bar.fraction = state == MGUpdateLoading ? update.fraction : -1;
    _go.hidden = state != MGUpdateAvailable && state != MGUpdateReady;
    _cancel.hidden = state < MGUpdateLoading || state == MGUpdateReady;
    [self arrange];
}
@end
