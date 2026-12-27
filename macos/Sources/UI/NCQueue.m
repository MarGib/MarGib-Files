#import "NCQueue.h"
#import "NCLocalization.h"
#import "NCVisuals.h"

static NSTextField *Text(CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *f = NCLabel(@"", color);
    f.font = [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
    return f;
}

static NSString *TimeText(double seconds) {
    long s = (long)ceil(seconds);
    return s >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", s / 3600, s / 60 % 60, s % 60] : [NSString stringWithFormat:@"%ld:%02ld", s / 60, s % 60];
}

/// One job: what and where, a bar, the current file, numbers and the speed as a graph.
@interface NCQueueRow : NSView
@property NCJob *job;
@property CFAbsoluteTime finishedAt;
@end

@implementation NCQueueRow {
    NSImageView *_icon;
    NSTextField *_title, *_count, *_percent, *_file, *_numbers;
    NCProgressBar *_bar;
    NCSpeedGraph *_graph;
    NSStackView *_end;   // the graph and the buttons; the bar takes the place of what is hidden
    NCButton *_pause, *_cancel;
    int64_t _lastBytes;
    CFAbsoluteTime _lastTime;
    double _speed;
}

enum { RowHeight = 62, RoomForGraph = 640, RoomForRest = 620 };

+ (instancetype)rowFor:(NCJob *)job {
    NCQueueRow *row = [self new];
    row.job = job;
    [row build];
    return row;
}

- (void)build {
    NCTheme *theme = NCTheme.current;
    NCJob *job = self.job;
    _icon = [NSImageView new];
    _icon.contentTintColor = theme.accent;
    _icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:22 weight:NSFontWeightRegular];
    _title = Text(13, NSFontWeightSemibold, theme.text);
    _title.stringValue = _title.toolTip = job.title;
    NSFontDescriptor *round = [[NSFont systemFontOfSize:16 weight:NSFontWeightBold].fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded];
    _percent = Text(16, NSFontWeightBold, theme.text);
    _percent.font = [NSFont fontWithDescriptor:[round fontDescriptorByAddingAttributes:@{ NSFontFeatureSettingsAttribute:
        @[@{ NSFontFeatureTypeIdentifierKey: @(kNumberSpacingType), NSFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector) }] }] size:16];
    _count = Text(11, NSFontWeightMedium, theme.dim);
    _file = Text(11, NSFontWeightRegular, theme.dim);
    _numbers = Text(11, NSFontWeightMedium, theme.dim);
    _bar = [NCProgressBar new];
    _bar.accessibilityLabel = job.title;
    _graph = [NCSpeedGraph new];
    _graph.toolTip = L(@"Speed");
    _pause = [NCButton symbol:@"pause.fill" tip:L(@"Pause / resume") run:^{ [job togglePause]; }];
    _cancel = [NCButton symbol:@"xmark" tip:L(@"Cancel transfer") run:^{ [job cancel]; }];
    for (NSTextField *f in @[_percent, _count, _numbers]) {   // numbers are never cut, names give way
        [f setContentCompressionResistancePriority:NSLayoutPriorityRequired - 1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [f setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    _end = NCRow(@[_graph, _pause, _cancel]);
    _end.spacing = 6;
    _end.detachesHiddenViews = YES;   // the graph in narrow windows
    [_end setHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSView *v in @[_icon, _title, _count, _percent, _file, _numbers, _bar, _end]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:v];
    }
    NSLayoutConstraint *height = [self.heightAnchor constraintEqualToConstant:RowHeight], *graph = [_graph.widthAnchor constraintEqualToConstant:110];
    [NSLayoutConstraint activateConstraints:@[height, graph,
        [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12], [_icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor], [_icon.widthAnchor constraintEqualToConstant:30],
        [_title.leadingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:10], [_title.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
        [_count.leadingAnchor constraintGreaterThanOrEqualToAnchor:_title.trailingAnchor constant:10], [_count.lastBaselineAnchor constraintEqualToAnchor:_title.lastBaselineAnchor],
        [_percent.leadingAnchor constraintEqualToAnchor:_count.trailingAnchor constant:10], [_percent.trailingAnchor constraintEqualToAnchor:_bar.trailingAnchor],
        [_percent.lastBaselineAnchor constraintEqualToAnchor:_title.lastBaselineAnchor],
        [_bar.leadingAnchor constraintEqualToAnchor:_title.leadingAnchor], [_bar.topAnchor constraintEqualToAnchor:self.topAnchor constant:29],
        [_file.leadingAnchor constraintEqualToAnchor:_title.leadingAnchor], [_file.topAnchor constraintEqualToAnchor:_bar.bottomAnchor constant:4],
        [_numbers.leadingAnchor constraintGreaterThanOrEqualToAnchor:_file.trailingAnchor constant:12], [_numbers.trailingAnchor constraintEqualToAnchor:_bar.trailingAnchor],
        [_numbers.centerYAnchor constraintEqualToAnchor:_file.centerYAnchor],
        [_graph.heightAnchor constraintEqualToConstant:RowHeight - 24], [_end.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_end.leadingAnchor constraintEqualToAnchor:_bar.trailingAnchor constant:14], [_end.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10]]];
    [self update];
}

- (void)drawRect:(NSRect)dirty {
    [[NCTheme.current.text colorWithAlphaComponent:0.055] set];
    [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:12 yRadius:12] fill];
}

static void Put(NSTextField *field, NSString *text) { if (![field.stringValue isEqualToString:text]) field.stringValue = text; }

- (void)symbol:(NSString *)name color:(NSColor *)color {
    if ([_icon.image.name isEqualToString:name] || [_icon.identifier isEqualToString:name]) return;
    _icon.identifier = name;
    _icon.contentTintColor = color;
    _icon.image = NCSymbol(name, nil);
    if (@available(macOS 14, *)) if (NCMotion() && self.job.state == NCJobDone) [_icon addSymbolEffect:[NSSymbolBounceEffect effect]];
}

- (void)update {
    NCJob *job = self.job;
    NCJobState state = job.state;
    NSString *problem = job.problem;
    BOOL resting = job.waiting || problem;
    NCTheme *theme = NCTheme.current;
    BOOL known = job.fraction > 0 || job.totalBytes > 0 || state != NCJobRunning;
    _bar.fraction = state == NCJobDone ? 1 : known ? job.fraction : -1;
    _bar.look = state == NCJobDone ? NCProgressSuccess : state == NCJobFailed ? NCProgressFailure : state == NCJobRunning && !resting ? NCProgressActive : NCProgressResting;
    Put(_percent, state == NCJobDone ? @"100%" : known ? [NSString stringWithFormat:@"%.0f%%", floor(job.fraction * 100)] : @"");
    // Everything keeps its place when a job ends, so the bars of all jobs end at one line.
    if (_pause.enabled == job.finished) for (NCButton *b in @[_pause, _cancel]) { b.enabled = !job.finished; b.alphaValue = job.finished ? 0 : 1; b.accessibilityElement = !job.finished; }
    BOOL graph = self.bounds.size.width > RoomForGraph;
    if (_graph.hidden == graph) _graph.hidden = !graph;
    NSString *pause = state == NCJobPaused ? @"play.fill" : @"pause.fill";
    if (![_pause.identifier isEqualToString:pause]) { _pause.identifier = pause; _pause.image = NCSymbol(pause, _pause.toolTip); }

    int64_t bytes = job.doneBytes, total = job.totalBytes;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (state == NCJobRunning && !resting && _lastTime && now > _lastTime && total) {
        double speed = MAX(0, bytes - _lastBytes) / (now - _lastTime);
        _speed = _speed ? _speed + (speed - _speed) * 0.15 : speed;
        [_graph add:speed];
    }
    _lastBytes = bytes;
    _lastTime = now;

    // How many files there are, how many are done and how many are left.
    BOOL roomy = self.bounds.size.width > RoomForRest;
    NSUInteger files = job.totalFiles, done = MIN(job.doneFiles, files);
    NSString *count = files > 1 && state != NCJobDone ? [NSString stringWithFormat:roomy ? L(@"files: %@ of %@") : @"%@ / %@", NCFormatCount(done), NCFormatCount(files)] : @"";
    if (count.length && !job.finished && roomy) count = [count stringByAppendingFormat:@"  ·  %@", [NSString stringWithFormat:L(@"%@ left|files"), NCFormatCount(files - done)]];
    Put(_count, count);

    NSString *amount = total ? [NSString stringWithFormat:@"%@ / %@", NCFormatBytes(bytes), NCFormatBytes(total)] : @"";
    switch (state) {
        case NCJobRunning:
            [self symbol:problem ? @"exclamationmark.circle.fill" : job.waiting ? @"hourglass" : job.symbol ?: job.moves ? @"arrow.right.circle.fill" : @"doc.on.doc.fill" color:problem ? NSColor.systemOrangeColor : theme.accent];
            Put(_file, problem ?: job.waiting ? L(@"Waiting for another transfer on this disk") : job.current ?: @"");
            if (!resting && _speed > 1024) {
                amount = [amount stringByAppendingFormat:@"  ·  %@/s", NCFormatBytes((int64_t)_speed)];
                if (total > bytes) amount = [amount stringByAppendingFormat:@"  ·  %@", [NSString stringWithFormat:L(@"%@ left|time"), TimeText((total - bytes) / _speed)]];
            }
            Put(_numbers, amount);
            break;
        case NCJobPaused: [self symbol:@"pause.circle.fill" color:NSColor.systemOrangeColor]; Put(_file, L(@"Paused")); Put(_numbers, amount); break;
        case NCJobDone: [self symbol:@"checkmark.circle.fill" color:NSColor.systemGreenColor]; Put(_file, job.detail.length ? job.detail : L(@"Done")); Put(_numbers, @""); break;
        case NCJobCancelled: [self symbol:@"xmark.circle.fill" color:NSColor.systemOrangeColor]; Put(_file, L(@"Cancelled")); Put(_numbers, amount); break;
        case NCJobFailed: [self symbol:@"exclamationmark.triangle.fill" color:NSColor.systemRedColor]; Put(_file, job.detail); Put(_numbers, @""); break;
    }
    _file.toolTip = _file.stringValue;
    if (job.finished && !self.finishedAt) self.finishedAt = now;
}
@end

/// The icon in the Dock with a bar, so that a long copy can be followed from another application.
@interface NCDockProgress : NSView
@property double fraction;
@end
@implementation NCDockProgress
- (void)drawRect:(NSRect)dirty {
    [NSApp.applicationIconImage drawInRect:self.bounds];
    CGFloat w = self.bounds.size.width;
    NSRect r = NSMakeRect(w * 0.12, w * 0.1, w * 0.76, w * 0.11);
    [[NSColor colorWithWhite:0 alpha:0.6] set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:r.size.height / 2 yRadius:r.size.height / 2] fill];
    r = NSInsetRect(r, w * 0.015, w * 0.015);
    r.size.width = MAX(r.size.height, r.size.width * self.fraction);
    NSColor *accent = NCTheme.current.accent;
    [[[NSGradient alloc] initWithStartingColor:accent endingColor:NCCompanion(accent)]
        drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:r xRadius:r.size.height / 2 yRadius:r.size.height / 2] angle:0];
}
@end

@implementation NCQueue {
    NSMutableArray<NCQueueRow *> *_rows;   // newest first
    NSMutableArray<NCJob *> *_quick;       // may be over before a line for them would appear
    NSStackView *_list;
    NSTextField *_more;
    NSTimer *_timer;
    NCDockProgress *_dock;
    id<NSObject> _awake;   // while something is copied the Mac does not fall asleep by itself
}

enum { VisibleRows = 3 };
static const NSTimeInterval QuickJob = 0.35, KeepFinished = 6;

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _rows = [NSMutableArray array];
    _quick = [NSMutableArray array];
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.spacing = 6;
    self.edgeInsets = NSEdgeInsetsMake(4, 12, 4, 12);
    __weak NCQueue *me = self;
    NSTextField *title = NCLabel(L(@"Transfers"), NCTheme.current.dim);
    title.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
    _more = NCLabel(@"", NCTheme.current.dim);
    NCButton *clear = [NCButton title:L(@"Clear finished") run:^{ [me clearFinishedBefore:CFAbsoluteTimeGetCurrent() errorsToo:YES]; }];
    clear.controlSize = NSControlSizeSmall;
    clear.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    NSStackView *header = NCRow(@[title, _more, NCSpacer(), clear, [NCButton symbol:@"chevron.down" tip:L(@"Hide the queue") run:^{ [me show:NO]; }]]);
    _list = NCColumn(@[]);
    _list.spacing = 6;
    for (NSView *v in @[header, _list]) {
        [self addArrangedSubview:v];
        [v.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-24].active = YES;
    }
    self.hidden = YES;
    return self;
}

/// The panels take their new size at once: their lists would leave their frames for a moment if it were animated. The queue fades in.
- (void)show:(BOOL)show {
    if (self.hidden == !show) return;
    self.hidden = !show;
    if (!show || !NCMotion() || !self.window) return;
    self.alphaValue = 0;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.22;
        self.animator.alphaValue = 1;
    }];
}

- (void)add:(NCJob *)job {
    [_quick addObject:job];
    if (!_awake) _awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated reason:@"Copying files"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(QuickJob * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self->_quick removeObject:job];
        if (job.state == NCJobDone && self.finishedQuickly) self.finishedQuickly(job);
        if (job.state == NCJobDone || job.state == NCJobCancelled) { [self rest]; return; }
        [self->_rows insertObject:[NCQueueRow rowFor:job] atIndex:0];
        [self layoutRows];
        [self show:YES];
        if (self->_timer) return;
        self->_timer = [NSTimer timerWithTimeInterval:0.15 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:self->_timer forMode:NSRunLoopCommonModes];
    });
}

- (void)layoutRows {
    NSArray *visible = [_rows subarrayWithRange:NSMakeRange(0, MIN(_rows.count, VisibleRows))];
    for (NSView *v in _list.arrangedSubviews.copy) if (![visible containsObject:v]) [v removeFromSuperview];
    for (NSUInteger i = 0; i < visible.count; i++) {
        NCQueueRow *row = visible[i];
        BOOL added = !row.superview;
        if (!added && _list.arrangedSubviews[i] == row) continue;
        [_list insertArrangedSubview:row atIndex:i];
        if (added) [row.widthAnchor constraintEqualToAnchor:_list.widthAnchor].active = YES;
        [row update];
    }
    _more.stringValue = _rows.count > VisibleRows ? [NSString stringWithFormat:L(@"+ %lu more"), _rows.count - VisibleRows] : @"";
}

- (void)clearFinishedBefore:(CFAbsoluteTime)limit errorsToo:(BOOL)errors {
    NSUInteger before = _rows.count;
    [_rows filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCQueueRow *r, NSDictionary *b) {
        return !r.job.finished || (!errors && r.job.state == NCJobFailed) || !r.finishedAt || r.finishedAt > limit;
    }]];
    if (_rows.count == before) return;
    if (_rows.count) [self layoutRows];
    else { [self show:NO]; [self layoutRows]; }
}

- (void)tick:(NSTimer *)timer {
    BOOL waiting = NO;   // failures stay until cleared, and need no timer
    double sum = 0;
    NSUInteger running = 0;
    for (NCQueueRow *r in _rows) {
        [r update];
        waiting |= r.job.state != NCJobFailed;
        if (!r.job.finished) { sum += r.job.fraction; running++; }
    }
    [self dock:running ? sum / running : -1];
    [self rest];
    [self clearFinishedBefore:CFAbsoluteTimeGetCurrent() - KeepFinished errorsToo:NO];
    if (!waiting) { [_timer invalidate]; _timer = nil; }
}

- (void)dock:(double)fraction {
    NSDockTile *tile = NSApp.dockTile;
    if (fraction < 0) {
        if (!_dock) return;
        _dock = nil;
        tile.contentView = nil;
        [tile display];
        return;
    }
    if (!_dock) {
        _dock = [[NCDockProgress alloc] initWithFrame:NSMakeRect(0, 0, tile.size.width, tile.size.height)];
        _dock.fraction = -1;
        tile.contentView = _dock;
    }
    if (fabs(_dock.fraction - fraction) < 0.01) return;
    _dock.fraction = fraction;
    [tile display];
}

- (void)rest {
    if (!_awake || self.busy) return;
    [NSProcessInfo.processInfo endActivity:_awake];
    _awake = nil;
}

- (BOOL)busy {
    for (NCJob *j in _quick) if (!j.finished) return YES;
    for (NCQueueRow *r in _rows) if (!r.job.finished) return YES;
    return NO;
}

- (void)cancelAll {
    for (NCJob *j in _quick) [j cancel];
    for (NCQueueRow *r in _rows) [r.job cancel];
}
@end
