#import "NCUpdateBar.h"
#import "NCLocalization.h"
#import "NCUpdate.h"
#import "NCVisuals.h"

@implementation NCUpdateBar {
    NSTextField *_text;
    NCProgressBar *_bar;
    NCButton *_news, *_go, *_cancel;
    NCUpdateState _shown;
}

enum { Height = 38, RoomForNews = 640 };

- (instancetype)init {
    if (!(self = [super init])) return nil;
    NCTheme *theme = NCTheme.current;
    NSImageView *icon = [NSImageView imageViewWithImage:NCSymbol(@"arrow.down.app.fill", nil)];
    icon.contentTintColor = theme.accent;
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightRegular];
    _text = NCLabel(@"", theme.text);
    _text.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    _bar = [NCProgressBar new];
    [_bar.widthAnchor constraintEqualToConstant:140].active = YES;
    _news = [NCButton title:L(@"What’s New") run:^{ [NSWorkspace.sharedWorkspace openURL:NCUpdate.shared.found.page]; }];
    _go = [NCButton title:L(@"Update and Restart") run:^{ [NCUpdate.shared install]; }];
    _go.bezelColor = theme.accent;
    _cancel = [NCButton title:L(@"Cancel") run:^{ [NCUpdate.shared cancel]; }];
    for (NSView *v in @[icon, _bar, _news, _go, _cancel]) {
        [v setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [v setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    NSStackView *row = NCRow(@[icon, _text, NCSpacer(), _bar, _news, _go, _cancel]);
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
    [[NCTheme.current.accent colorWithAlphaComponent:0.14] set];
    [shape fill];
    [[NCTheme.current.accent colorWithAlphaComponent:0.45] set];
    [shape stroke];
}

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self arrange]; }
- (void)arrange { _news.hidden = NCUpdate.shared.state != NCUpdateAvailable || !NCUpdate.shared.found.page || self.bounds.size.width < RoomForNews; }

- (void)update {
    NCUpdate *update = NCUpdate.shared;
    NCUpdateState state = update.state;
    self.hidden = state == NCUpdateNone;
    if (self.hidden) return;
    NSString *format = state == NCUpdateLoading ? L(@"Downloading MarGib Files %@…") : state == NCUpdatePreparing ? L(@"Checking MarGib Files %@…")
        : state == NCUpdateWaiting ? L(@"MarGib Files %@ starts as soon as the current work is finished.") : L(@"MarGib Files %@ is available.");
    NSString *text = [NSString stringWithFormat:format, update.found.version];
    if (![_text.stringValue isEqualToString:text]) {
        _text.stringValue = _text.toolTip = self.accessibilityLabel = text;
        if (state != NCUpdateReady && self.window) NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
    }
    _bar.hidden = state != NCUpdateLoading && state != NCUpdatePreparing;
    _bar.fraction = state == NCUpdateLoading ? update.fraction : -1;
    _go.hidden = state != NCUpdateAvailable && state != NCUpdateReady;
    _cancel.hidden = state < NCUpdateLoading || state == NCUpdateReady;
    [self arrange];
}
@end
