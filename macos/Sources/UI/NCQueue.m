#import "NCQueue.h"
#import "NCLocalization.h"
#import "NCUI.h"

/// One line: title, progress, status, pause and cancel.
@interface NCQueueRow : NSStackView
@property NCJob *job;
@property CFAbsoluteTime finishedAt;
@end

@implementation NCQueueRow {
    NSProgressIndicator *_bar;
    NSTextField *_status;
    NCButton *_pause, *_cancel;
}

+ (instancetype)rowFor:(NCJob *)job {
    NCQueueRow *row = [self new];
    row.job = job;
    row->_bar = [NSProgressIndicator new];
    row->_bar.indeterminate = NO;
    row->_bar.maxValue = 1;
    row->_bar.controlSize = NSControlSizeSmall;
    [row->_bar.widthAnchor constraintEqualToConstant:180].active = YES;
    row->_status = NCLabel(@"", NCTheme.current.dim);
    row->_status.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
    row->_pause = [NCButton symbol:@"pause.fill" tip:L(@"Pause / resume", @"Wstrzymaj / wznów") run:^{ [job togglePause]; }];
    row->_cancel = [NCButton symbol:@"xmark" tip:L(@"Cancel transfer", @"Anuluj transfer") run:^{ [job cancel]; }];
    NSTextField *title = NCLabel(job.title, NCTheme.current.text);
    [title setContentHuggingPriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSView *v in @[title, row->_status, row->_bar, row->_pause, row->_cancel]) [row addArrangedSubview:v];
    return row;
}

- (void)update {
    NCJob *job = self.job;
    _bar.doubleValue = job.state == NCJobDone ? 1 : job.fraction;
    _pause.hidden = _cancel.hidden = job.finished;
    _pause.image = NCSymbol(job.state == NCJobPaused ? @"play.fill" : @"pause.fill", _pause.toolTip);
    switch (job.state) {
        case NCJobRunning: _status.stringValue = job.statusLine; break;
        case NCJobPaused: _status.stringValue = L(@"Paused", @"Wstrzymano"); break;
        case NCJobDone: _status.stringValue = [@"✓ " stringByAppendingString:job.detail.length ? job.detail : L(@"Done", @"Gotowe")]; break;
        case NCJobCancelled: _status.stringValue = L(@"Cancelled", @"Anulowano"); break;
        case NCJobFailed: _status.stringValue = [@"⚠ " stringByAppendingString:job.detail]; _status.textColor = NSColor.systemRedColor; break;
    }
    if (job.finished && !self.finishedAt) self.finishedAt = CFAbsoluteTimeGetCurrent();
}
@end

@implementation NCQueue {
    NSMutableArray<NCQueueRow *> *_rows;   // newest first
    NSStackView *_list;
    NSTextField *_more;
    NSTimer *_timer;
}

enum { VisibleRows = 5 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _rows = [NSMutableArray array];
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.spacing = 4;
    self.edgeInsets = NSEdgeInsetsMake(6, 12, 4, 12);
    __weak NCQueue *me = self;
    NSTextField *title = NCLabel(L(@"Transfers", @"Transfery"), NCTheme.current.dim);
    title.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
    _more = NCLabel(@"", NCTheme.current.dim);
    NCButton *clear = [NCButton title:L(@"Clear finished", @"Wyczyść ukończone") run:^{ [me clearFinishedBefore:CFAbsoluteTimeGetCurrent() errorsToo:YES]; }];
    clear.controlSize = NSControlSizeSmall;
    clear.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    NSStackView *header = NCRow(@[title, _more, NCSpacer(), clear, [NCButton symbol:@"chevron.down" tip:L(@"Hide the queue", @"Ukryj kolejkę") run:^{ me.hidden = YES; }]]);
    _list = NCColumn(@[]);
    _list.spacing = 2;
    for (NSView *v in @[header, _list]) {
        [self addArrangedSubview:v];
        [v.widthAnchor constraintEqualToAnchor:self.widthAnchor constant:-24].active = YES;
    }
    self.hidden = YES;
    return self;
}

- (void)add:(NCJob *)job {
    [_rows insertObject:[NCQueueRow rowFor:job] atIndex:0];
    [self layoutRows];
    self.hidden = NO;
    if (!_timer) {
        _timer = [NSTimer timerWithTimeInterval:0.15 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    }
}

- (void)layoutRows {
    NSArray *visible = [_rows subarrayWithRange:NSMakeRange(0, MIN(_rows.count, VisibleRows))];
    for (NSView *v in _list.arrangedSubviews.copy) if (![visible containsObject:v]) [v removeFromSuperview];
    for (NSUInteger i = 0; i < visible.count; i++) {
        NCQueueRow *row = visible[i];
        BOOL added = !row.superview;
        [_list insertArrangedSubview:row atIndex:i];
        if (added) [row.widthAnchor constraintEqualToAnchor:_list.widthAnchor].active = YES;
        [row update];
    }
    _more.stringValue = _rows.count > VisibleRows ? [NSString stringWithFormat:L(@"+ %lu more", @"+ %lu kolejnych"), _rows.count - VisibleRows] : @"";
}

- (void)clearFinishedBefore:(CFAbsoluteTime)limit errorsToo:(BOOL)errors {
    NSUInteger before = _rows.count;
    [_rows filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCQueueRow *r, NSDictionary *b) {
        return !r.job.finished || (!errors && r.job.state == NCJobFailed) || !r.finishedAt || r.finishedAt > limit;
    }]];
    if (_rows.count == before) return;
    [self layoutRows];
    if (!_rows.count) self.hidden = YES;
}

- (void)tick:(NSTimer *)timer {
    BOOL waiting = NO;   // failures stay until cleared, and need no timer
    for (NCQueueRow *r in _rows) { [r update]; waiting |= r.job.state != NCJobFailed; }
    [self clearFinishedBefore:CFAbsoluteTimeGetCurrent() - 15 errorsToo:NO];
    if (!waiting) { [_timer invalidate]; _timer = nil; }
}

- (BOOL)busy {
    for (NCQueueRow *r in _rows) if (!r.job.finished) return YES;
    return NO;
}

- (void)cancelAll { for (NCQueueRow *r in _rows) [r.job cancel]; }
@end
