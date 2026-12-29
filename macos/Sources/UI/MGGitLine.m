#import "MGGitLine.h"
#import "MGFileOps.h"
#import "MGGitScreen.h"
#import "MGGitSuggest.h"
#import "MGGitTyped.h"
#import "MGGitUndo.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import <stdatomic.h>

/// Commands that were typed, by repository, and programs that may run under the name of Git.
static NSString *const HistoryKey = @"gitTyped", *const ProgramsKey = @"gitPrograms", *const HeightKey = @"gitOutput";
/// AtOnce is shown at once, so that the window answers in between. While more is coming than can be shown it is only a
/// little, so that there is time for the user.
enum { MostLines = 200, AtOnce = 1 << 16, InFlood = 1 << 13, RowHeight = 26, BarHeight = 36, LeastPane = 120, UsualPane = 260, Edge = 9 };

static NSArray<NSString *> *Kept(NSString *key, NSString *root) {
    NSArray *all = [NSUserDefaults.standardUserDefaults dictionaryForKey:key][root];
    return [all isKindOfClass:NSArray.class] ? all : @[];
}
static void Keep(NSString *key, NSString *root, NSArray<NSString *> *lines) {
    NSMutableDictionary *all = [([NSUserDefaults.standardUserDefaults dictionaryForKey:key] ?: @{}) mutableCopy];
    all[root] = lines;
    [NSUserDefaults.standardUserDefaults setObject:all forKey:key];
}
static NSFont *Mono(CGFloat size, NSFontWeight weight) { return [NSFont monospacedSystemFontOfSize:size weight:weight]; }

#pragma mark - Views

static NSString *const InkKey = @"MGGitInk";
static NSNumber *Packed(MGGitInk i) { return @((i.color + 1) | (i.isBold ? 16 : 0) | (i.isDim ? 32 : 0) | (i.isReversed ? 64 : 0)); }
static MGGitInk InkOf(NSInteger n) { return (MGGitInk){ .color = (n & 15) - 1, .isBold = n & 16, .isDim = n & 32, .isReversed = n & 64 }; }
/// The colours of a terminal in those of the theme.
static NSDictionary<NSAttributedStringKey, id> *Attributes(MGGitInk ink) {
    MGTheme *theme = MGTheme.current;
    NSColor *color = theme.text;
    switch (ink.color) {
        case 0: color = theme.dim; break;
        case 1: color = [theme ink:theme.bad]; break;
        case 2: color = [theme ink:theme.good]; break;
        case 3: color = [theme ink:theme.warn]; break;
        case 4: color = [theme ink:theme.info]; break;
        case 5: color = [theme colorForRole:MGRoleKeyword]; break;
        case 6: color = [theme colorForRole:MGRoleType]; break;
        default: if (ink.isDim) color = theme.dim;
    }
    NSMutableDictionary *all = [@{ NSFontAttributeName: Mono(NSFont.systemFontSize - 1, ink.isBold ? NSFontWeightBold : NSFontWeightRegular), NSForegroundColorAttributeName: color, InkKey: Packed(ink) } mutableCopy];
    if (ink.isReversed) { all[NSBackgroundColorAttributeName] = [theme mark:color part:0.3]; all[NSForegroundColorAttributeName] = theme.text; }
    return all;
}

/// The field tells when it is entered and left, also when nothing was typed.
@interface MGGitField : NSTextField
@property (copy) MGBlock entered, left;
@end
@implementation MGGitField
- (BOOL)becomeFirstResponder { BOOL yes = [super becomeFirstResponder]; if (yes && self.entered) self.entered(); return yes; }
- (void)textDidEndEditing:(NSNotification *)n { [super textDidEndEditing:n]; if (self.left) self.left(); }
@end

/// The ground of the bar, with the colour of the highlight around it while somebody types.
@interface MGGitBar : NSView
@property (nonatomic) BOOL isActive;
@property (copy) MGBlock pressed;
@end
@implementation MGGitBar
- (void)setIsActive:(BOOL)on { _isActive = on; self.needsDisplay = YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    MGTheme *theme = MGTheme.current;
    self.layer.cornerRadius = 10;
    self.layer.borderWidth = self.isActive ? 2 : 1;
    self.layer.borderColor = (self.isActive ? theme.accent : theme.border).CGColor;
    self.layer.backgroundColor = theme.background.CGColor;
}
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)event { if (self.pressed) self.pressed(); }
@end

/// The gap above the output, by which it is made higher or lower.
@interface MGGitEdge : NSView
@property (copy) void (^dragged)(CGFloat by);
@end
@implementation MGGitEdge
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.resizeUpDownCursor]; }
- (void)mouseDragged:(NSEvent *)event { self.dragged(-event.deltaY); }
- (BOOL)mouseDownCanMoveWindow { return NO; }
@end

/// Output in which identifiers of commits can be clicked.
@interface MGGitOutput : NSTextView
@property (copy) void (^opened)(NSString *commit);
@end
@implementation MGGitOutput
/// Something that looks like a commit under the pointer.
- (NSString *)commitAt:(NSPoint)point {
    NSString *text = self.textStorage.string;
    NSPoint at = NSMakePoint(point.x - self.textContainerOrigin.x, point.y - self.textContainerOrigin.y);
    if (!text.length) return nil;
    CGFloat part;
    NSUInteger glyph = [self.layoutManager glyphIndexForPoint:at inTextContainer:self.textContainer fractionOfDistanceThroughGlyph:&part];
    if (!NSPointInRect(at, [self.layoutManager boundingRectForGlyphRange:NSMakeRange(glyph, 1) inTextContainer:self.textContainer])) return nil;
    return [self.class commitIn:text at:[self.layoutManager characterIndexForGlyphAtIndex:glyph]];
}
+ (NSString *)commitIn:(NSString *)text at:(NSUInteger)at {
    BOOL (^isPart)(NSUInteger) = ^BOOL(NSUInteger i) { unichar c = [text characterAtIndex:i]; return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'); };
    BOOL (^isAlone)(NSUInteger) = ^BOOL(NSUInteger i) { unichar c = [text characterAtIndex:i]; return c != '-' && c != '_' && ![NSCharacterSet.alphanumericCharacterSet characterIsMember:c]; };
    NSUInteger from = at, to = at;
    while (to < text.length && to - at <= 40 && isPart(to)) to++;
    while (from && at - from <= 40 && isPart(from - 1)) from--;
    if (to == at || to - from < 7 || to - from > 40 || (from && !isAlone(from - 1)) || (to < text.length && !isAlone(to))) return nil;
    NSString *word = [text substringWithRange:NSMakeRange(from, to - from)];
    return [word rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].length ? word : nil;
}
- (void)mouseDown:(NSEvent *)event {
    [super mouseDown:event];   // returns when the button is up again
    if (event.clickCount != 1 || self.selectedRange.length || event.modifierFlags & NSEventModifierFlagControl) return;
    NSString *commit = [self commitAt:[self convertPoint:event.locationInWindow fromView:nil]];
    if (commit && self.opened) self.opened(commit);
}
- (void)mouseMoved:(NSEvent *)event {
    if ([self commitAt:[self convertPoint:event.locationInWindow fromView:nil]]) [NSCursor.pointingHandCursor set]; else [super mouseMoved:event];
}
@end

#pragma mark -

@interface MGGitLine () <NSTextFieldDelegate>
@end

@implementation MGGitLine {
    __weak id<MGGitHost> _host;
    MGGitBar *_frame;
    NSTextField *_title;
    NSStackView *_ways, *_untrusted;
    MGGitButton *_stop, *_copy, *_close;
    NSScrollView *_scroll;
    NSLayoutConstraint *_height, *_listWidth, *_listHeight, *_listLeft;
    NSString *_command;                 // what stands above the output
    NSArray<NSArray *> *_offers;        // [title, block] below an explanation
    MGGitSuggester *_suggester;         // only on _queue
    dispatch_queue_t _queue;
    NSArray<MGGitSuggestion *> *_shown;
    atomic_uint _number;                // of the text for which suggestions are looked up
    NSMutableArray<NSString *> *_history;
    NSInteger _place;                   // in the history while the arrows go through it, -1 otherwise
    NSUInteger _turn;                   // a long output still comes in when the next command is there already
    atomic_bool _isStopped;
}

- (instancetype)initWithHost:(id<MGGitHost>)host {
    self = [super init];
    _host = host;
    _queue = dispatch_queue_create("git.line", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    _history = [Kept(HistoryKey, host.repo.place.root) mutableCopy];
    _place = -1;
    _folder = host.repo.place.root;
    [self build];
    return self;
}

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGGitLine *me = self;
    CGFloat size = NSFont.systemFontSize;
    NSString *typed = _field.stringValue ?: @"";

    // The bar
    NSImageView *sign = [NSImageView imageViewWithImage:MGSymbol(@"terminal", nil)];
    sign.contentTintColor = MGVivid(MGGitColor(), theme.dark);
    NSTextField *git = MGLabel(@"git", theme.text);
    git.font = Mono(size, NSFontWeightSemibold);
    [git setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    MGGitField *field = [MGGitField new];
    _field = field;
    field.font = Mono(size, NSFontWeightRegular);
    field.bordered = field.drawsBackground = NO;
    field.focusRingType = NSFocusRingTypeNone;
    field.usesSingleLineMode = YES;
    field.cell.scrollable = YES;
    field.lineBreakMode = NSLineBreakByClipping;
    field.textColor = theme.text;
    NSString *hint = L(@"type a command, for example status or log");
    field.placeholderAttributedString = [[NSAttributedString alloc] initWithString:hint attributes:@{ NSForegroundColorAttributeName: theme.dim, NSFontAttributeName: [NSFont systemFontOfSize:size] }];
    field.accessibilityLabel = L(@"Git Command");
    field.delegate = self;
    field.stringValue = typed;
    [field setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    field.entered = ^{ [me entered]; };
    field.left = ^{ [me left]; };
    NSTextField *key = MGLabel(@"⌘L", theme.dim);
    key.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [key setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    _untrusted = MGRow(@[MGLabel(L(@"Git waits until you trust this repository."), theme.dim), MGGitPush(L(@"I Trust It"), @"checkmark.shield", ^{ [me askForTrust]; })]);
    NSStackView *row = MGRow(@[sign, git, field, _untrusted, key]);
    row.detachesHiddenViews = YES;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    _frame = [MGGitBar new];
    _frame.pressed = ^{ [me focus]; };
    [_frame addSubview:row];
    [NSLayoutConstraint activateConstraints:@[[_frame.heightAnchor constraintEqualToConstant:BarHeight], [row.centerYAnchor constraintEqualToAnchor:_frame.centerYAnchor],
        [row.leadingAnchor constraintEqualToAnchor:_frame.leadingAnchor constant:12], [row.trailingAnchor constraintEqualToAnchor:_frame.trailingAnchor constant:-12]]];
    // A gap above it that belongs to the bar
    NSView *bar = [NSView new];
    _bar = bar;
    _frame.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:_frame];
    [NSLayoutConstraint activateConstraints:@[[_frame.topAnchor constraintEqualToAnchor:bar.topAnchor constant:8], [_frame.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [_frame.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor], [_frame.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor]]];

    [self buildPane];
    [self buildList];
    [self update];
}

- (void)buildPane {
    MGTheme *theme = MGTheme.current;
    __weak MGGitLine *me = self;
    BOOL hidden = !_pane || _pane.hidden, noOutput = _scroll.hidden, noNote = !_note || _note.hidden;
    NSString *note = _note.stringValue ?: @"", *result = _result.stringValue ?: @"";
    NSAttributedString *old = _output ? [[NSAttributedString alloc] initWithAttributedString:_output.textStorage] : nil;

    _title = MGLabel(_command ?: @"", theme.text);
    _title.font = Mono(NSFont.systemFontSize, NSFontWeightSemibold);
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    [_title setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _result = MGLabel(result, theme.dim);
    _result.lineBreakMode = NSLineBreakByTruncatingTail;
    [_result setContentCompressionResistancePriority:300 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _stop = MGGitPush(L(@"Cancel"), @"stop.fill", ^{ [me stop]; });
    _copy = MGGitPush(L(@"Copy Output"), @"doc.on.doc", ^{ [me copyOutput]; });
    _close = MGGitPush(L(@"Close"), @"xmark", ^{ [me closePane]; });
    _stop.hidden = !_isRunning;
    _copy.hidden = noOutput;
    NSStackView *head = MGRow(@[_title, _result, MGSpacer(), _stop, _copy, _close]);
    head.detachesHiddenViews = YES;

    _note = MGNote(note);
    _note.textColor = theme.text;
    _note.hidden = noNote;
    _ways = MGRow(@[]);
    _ways.detachesHiddenViews = YES;

    _scroll = [NSScrollView new];
    MGGitOutput *output = [[MGGitOutput alloc] initWithFrame:NSMakeRect(0, 0, 600, 100)];
    (void)output.layoutManager;   // the older layout, which only lays out what is seen
    output.layoutManager.allowsNonContiguousLayout = YES;
    output.editable = NO;
    output.richText = NO;
    output.usesFindBar = YES;
    output.drawsBackground = NO;
    output.textContainerInset = NSMakeSize(4, 4);
    output.autoresizingMask = NSViewWidthSizable;
    output.verticallyResizable = YES;
    output.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    output.accessibilityLabel = L(@"Output");
    output.opened = ^(NSString *commit) { MGGitLine *line = me; if (line.openCommit) line.openCommit(commit); };
    _output = output;
    _scroll.documentView = output;
    _scroll.hasVerticalScroller = YES;
    _scroll.autohidesScrollers = YES;
    _scroll.drawsBackground = NO;
    _scroll.hidden = noOutput;
    [_scroll setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    if (old.length) {
        NSMutableAttributedString *text = [NSMutableAttributedString new];
        [old enumerateAttribute:InkKey inRange:NSMakeRange(0, old.length) options:0 usingBlock:^(NSNumber *ink, NSRange r, BOOL *stop) {
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:[old.string substringWithRange:r] attributes:Attributes(InkOf(ink.integerValue))]];
        }];
        [output.textStorage setAttributedString:text];
    }

    NSStackView *all = MGColumn(@[head, _note, _ways, _scroll]);
    all.spacing = 8;
    all.edgeInsets = NSEdgeInsetsMake(8, 12, 8, 10);
    for (NSLayoutConstraint *c in all.constraints) if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all) c.constant = -22;
    all.detachesHiddenViews = YES;
    MGGitBox *box = [MGGitBox with:all];
    MGGitEdge *edge = [MGGitEdge new];
    edge.dragged = ^(CGFloat by) { [me grow:by]; };
    _pane = [NSView new];
    for (NSView *v in @[edge, box]) { v.translatesAutoresizingMaskIntoConstraints = NO; [_pane addSubview:v]; }
    [NSLayoutConstraint activateConstraints:@[[edge.topAnchor constraintEqualToAnchor:_pane.topAnchor], [edge.heightAnchor constraintEqualToConstant:Edge], [edge.leadingAnchor constraintEqualToAnchor:_pane.leadingAnchor],
        [edge.trailingAnchor constraintEqualToAnchor:_pane.trailingAnchor], [box.topAnchor constraintEqualToAnchor:edge.bottomAnchor], [box.leadingAnchor constraintEqualToAnchor:_pane.leadingAnchor],
        [box.trailingAnchor constraintEqualToAnchor:_pane.trailingAnchor], [box.bottomAnchor constraintEqualToAnchor:_pane.bottomAnchor]]];
    _height = [_pane.heightAnchor constraintEqualToConstant:UsualPane];
    _height.priority = 900;
    _height.active = !noOutput;
    _pane.hidden = hidden;
    [self showOffers];
}

- (void)buildList {
    __weak MGGitLine *me = self;
    _list = [MGGitList new];
    _list.rowHeight = RowHeight;
    _list.hasVerticalScroller = NO;
    _list.table.refusesFirstResponder = YES;
    _list.table.accessibilityLabel = L(@"Suggestions");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spoken:row]; };
    _list.pressed = ^(NSUInteger row) { [me take:row]; };
    MGGitBox *box = [MGGitBox with:_list];
    _suggestions = [NSView new];
    _suggestions.wantsLayer = YES;
    _suggestions.shadow = [NSShadow new];
    _suggestions.shadow.shadowBlurRadius = 14;
    _suggestions.shadow.shadowOffset = NSMakeSize(0, -4);
    _suggestions.shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
    _suggestions.translatesAutoresizingMaskIntoConstraints = box.translatesAutoresizingMaskIntoConstraints = NO;
    [_suggestions addSubview:box];
    _listWidth = [_suggestions.widthAnchor constraintEqualToConstant:600];
    _listHeight = [_suggestions.heightAnchor constraintEqualToConstant:RowHeight];
    [NSLayoutConstraint activateConstraints:@[_listWidth, _listHeight, [box.topAnchor constraintEqualToAnchor:_suggestions.topAnchor], [box.bottomAnchor constraintEqualToAnchor:_suggestions.bottomAnchor],
        [box.leadingAnchor constraintEqualToAnchor:_suggestions.leadingAnchor], [box.trailingAnchor constraintEqualToAnchor:_suggestions.trailingAnchor]]];
    _suggestions.hidden = YES;
}

- (void)place {
    NSSize size = _host.window.contentView.frame.size;
    CGFloat wanted = [NSUserDefaults.standardUserDefaults doubleForKey:HeightKey] ?: UsualPane;
    _height.constant = MAX(LeastPane, MIN(wanted, size.height / 2));
    _listWidth.constant = MIN(720, size.width - 60);
}
- (void)grow:(CGFloat)by {
    if (!_height.active) return;
    CGFloat height = MAX(LeastPane, MIN(_height.constant + by, _host.window.contentView.frame.size.height / 2));
    [NSUserDefaults.standardUserDefaults setDouble:height forKey:HeightKey];
    _height.constant = height;
}

- (void)setFolder:(NSString *)folder {
    MGGitPlace *place = _host.repo.place;
    // The panel may have come here over a link, so its path can begin in another way.
    NSString *within = folder ? [place relative:folder] : nil, *whole = within.length ? [place.root stringByAppendingPathComponent:within] : nil;
    _folder = whole && [MGFileOps isFolder:whole] ? whole : place.root;
    _field.toolTip = [NSString stringWithFormat:@"%@   ⌘L", [NSString stringWithFormat:L(@"Works in %@"), _folder.stringByAbbreviatingWithTildeInPath]];
}

- (void)update {
    NSError *problem = _host.repo.problem;
    BOOL waits = [problem.domain isEqualToString:MGGitDomain] && problem.code == MGGitNotTrusted;
    _untrusted.hidden = !waits;
    _field.hidden = waits;
    if (waits) [self hideList];
    self.folder = _folder;
    MGGitSuggester *suggester = _suggester;
    [suggester forget];
    if (self.hasFocus) [self entered];
}
- (void)askForTrust { [MGGitWork explain:_host.repo.problem of:_host.repo in:_host.window again:nil]; }

#pragma mark - The field

- (BOOL)hasFocus { return _field.currentEditor && _field.currentEditor == (id)_field.window.firstResponder; }
- (void)focus { if (_field.hidden) return; [_field.window makeFirstResponder:_field]; [self caretToEnd]; }
- (void)caretToEnd { _field.currentEditor.selectedRange = NSMakeRange(_field.stringValue.length, 0); }
- (BOOL)isAtEnd { return NSEqualRanges(_field.currentEditor.selectedRange, NSMakeRange(_field.stringValue.length, 0)); }
- (void)set:(NSString *)text { _field.stringValue = text; [self caretToEnd]; [self hideList]; }

- (void)announce:(NSString *)text {
    if (text.length) NSAccessibilityPostNotificationWithUserInfo(_host.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
}

/// Reads the names of all files before the first of them is wanted.
- (void)entered {
    _frame.isActive = YES;
    NSString *folder = _folder;
    [self ask:^(MGGitSuggester *s) { [s readFilesIn:folder]; (void)s.names; }];
}
- (void)left { _frame.isActive = NO; [self hideList]; }

- (BOOL)pressed:(unichar)key {
    BOOL open = !_suggestions.hidden;
    switch (key) {
        case '\r': case NSEnterCharacter: [self hideList]; [self start]; return YES;
        case '\t': if (!open) return NO; [self take:MAX(0, _list.selected)]; return YES;
        case NSRightArrowFunctionKey: if (!open || !self.isAtEnd) return NO; [self take:MAX(0, _list.selected)]; return YES;
        case 27: if (!open) return NO; [self hideList]; return YES;
        case NSUpArrowFunctionKey: if (open) [self choose:-1]; else [self browse:-1]; return YES;
        case NSDownArrowFunctionKey: if (open) [self choose:1]; else [self browse:1]; return YES;
    }
    return NO;
}
/// Goes through the commands that were typed before, from the newest on.
- (void)browse:(NSInteger)by {
    NSInteger count = _history.count;
    if (_place < 0 && _field.stringValue.length) return;
    _place = MAX(0, (_place < 0 ? count : _place) + by);
    if (_place >= count) _place = -1;
    [self set:_place < 0 ? @"" : _history[_place]];
}
- (void)controlTextDidChange:(NSNotification *)n { _place = -1; [self suggest]; }

#pragma mark - Suggestions

/// The window shares what it has read already. Everything else is read in the background, one after the other.
- (void)ask:(void (^)(MGGitSuggester *suggester))work {
    MGGit *git = _host.repo.git;
    if (!git) return;
    if (!_suggester) _suggester = [[MGGitSuggester alloc] initWithGit:git];
    MGGitSuggester *suggester = _suggester;
    NSArray<MGGitBranch *> *references = _host.references;
    NSArray<NSString *> *changed = [_host.repo.status.changes valueForKey:@"path"];
    NSCountedSet *used = [NSCountedSet set];
    for (NSString *line in _history) [used addObject:[line componentsSeparatedByString:@" "].firstObject];
    dispatch_async(_queue, ^{
        NSMutableDictionary *counts = [NSMutableDictionary dictionary];
        for (NSString *name in used) counts[name] = @([used countForObject:name]);
        suggester.references = references;
        suggester.changed = changed;
        suggester.counts = counts;
        work(suggester);
    });
}
- (void)hideList { atomic_fetch_add(&_number, 1); _suggestions.hidden = YES; }

/// Looks what fits the typed text. An answer to an older text is thrown away.
- (void)suggest {
    unsigned number = atomic_fetch_add(&_number, 1) + 1;
    NSString *text = [_field.stringValue copy], *folder = _folder;
    if (!MGTrimmed(text).length) { [self hideList]; return; }
    __weak MGGitLine *me = self;
    [self ask:^(MGGitSuggester *s) {
        MGGitLine *line = me;
        if (!line || atomic_load(&line->_number) != number) return;
        NSArray *found = [s suggest:text within:folder];
        dispatch_async(dispatch_get_main_queue(), ^{ if (atomic_load(&line->_number) == number && line.hasFocus && line.isAtEnd) [line show:found]; });
    }];
}
- (void)show:(NSArray<MGGitSuggestion *> *)found {
    _shown = found;
    _list.count = found.count;
    _list.selected = 0;
    _listHeight.constant = found.count * RowHeight + 2;
    BOOL hidden = !found.count, was = _suggestions.hidden;
    _suggestions.hidden = hidden;
    if (!hidden && was) [self announce:[self spoken:0]];
}
- (void)choose:(NSInteger)by {
    NSInteger count = _shown.count;
    _list.selected = (_list.selected + by + count) % MAX(1, count);
    [self announce:[self spoken:_list.selected]];
}
- (void)take:(NSUInteger)row {
    if (row >= _shown.count) return;
    [_field.window makeFirstResponder:_field];
    [self set:_shown[row].line];
    [self suggest];
}
static NSString *About(MGGitSuggestion *one) {
    NSMutableArray *words = [NSMutableArray array];
    if (one.about.length) [words addObject:one.about];
    if (one.time) [words addObject:MGGitWhen(one.time)];
    if (one.sort == MGGitSortServerBranch) [words addObject:L(@"on the server|branch")];
    return [words componentsJoinedByString:@", "];
}
- (NSString *)spoken:(NSUInteger)row { return row < _shown.count ? [NSString stringWithFormat:@"%@ %@", _shown[row].name, About(_shown[row])] : @""; }
- (void)draw:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _shown.count) return;
    MGGitSuggestion *one = _shown[row];
    MGTheme *theme = MGTheme.current;
    NSString *symbols[] = { @"terminal", @"terminal", @"arrow.triangle.branch", @"cloud", @"tag", @"cloud", @"archivebox", @"doc" };
    NSColor *text = how.letters ?: theme.text, *dim = how.letters ?: theme.dim;
    NSRect r = NSInsetRect(how.frame, 10, 0);
    MGGitSymbol(symbols[one.sort], NSMakeRect(r.origin.x, r.origin.y, 18, r.size.height), 12, dim);
    r.origin.x += 26; r.size.width -= 26;
    if (how.selected) {
        NSFont *small = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightMedium];
        CGFloat wide = ceil([@"Tab" sizeWithAttributes:@{ NSFontAttributeName: small }].width);
        MGGitText(@"Tab", NSMakeRect(NSMaxX(r) - wide - 2, r.origin.y, wide + 2, r.size.height), small, dim);
        r.size.width -= wide + 14;
    }
    // What was found is bold and has a line below, which is seen on every highlight.
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingMiddle;
    CGFloat points = NSFont.systemFontSize - 1;
    NSMutableAttributedString *name = [[NSMutableAttributedString alloc] initWithString:one.name attributes:@{ NSFontAttributeName: Mono(points, NSFontWeightRegular), NSForegroundColorAttributeName: text, NSParagraphStyleAttributeName: style }];
    if (one.found.length && NSMaxRange(one.found) <= name.length) [name addAttributes:@{ NSFontAttributeName: Mono(points, NSFontWeightBold), NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle) } range:one.found];
    NSString *about = About(one);
    CGFloat width = MIN(ceil(name.size.width) + 1, about.length ? r.size.width * 0.62 : r.size.width), height = ceil(name.size.height);
    [name drawWithRect:NSMakeRect(r.origin.x, floor(NSMidY(r) - height / 2), width, height) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine];
    CGFloat from = r.origin.x + MAX(width + 14, 150);
    if (about.length && from < NSMaxX(r) - 20) MGGitCut(about, NSMakeRect(from, r.origin.y, NSMaxX(r) - from, r.size.height), [NSFont systemFontOfSize:NSFont.systemFontSize - 1], dim, NSLineBreakByTruncatingTail);
}

#pragma mark - The pane

- (void)open:(NSString *)command {
    _turn++;
    _command = [@"git " stringByAppendingString:[MGGitAddress cleaned:command]];
    _title.stringValue = _title.toolTip = _command;
    _result.stringValue = @"";
    _note.hidden = YES;
    _offers = nil;
    [self showOffers];
    [_output.textStorage setAttributedString:[NSAttributedString new]];
    _scroll.hidden = _copy.hidden = NO;
    _stop.hidden = YES;
    _height.active = YES;
    _pane.hidden = NO;
    [self place];
}
/// An explanation in the place of an output, with buttons for what can be done: [[title, block]].
- (void)explain:(NSString *)command text:(NSString *)text ways:(NSArray<NSArray *> *)ways {
    [self open:command];
    _note.stringValue = text;
    _note.hidden = NO;
    _scroll.hidden = _copy.hidden = YES;
    _height.active = NO;
    _offers = ways;
    [self showOffers];
    [self announce:text];
}
- (void)showOffers {
    for (NSView *v in _ways.arrangedSubviews) [v removeFromSuperview];
    for (NSArray *way in _offers) {
        MGGitButton *b = [MGGitButton title:way[0] run:way[1]];
        b.stressed = !_ways.arrangedSubviews.count;
        [_ways addArrangedSubview:b];
    }
    if (_offers.count) [_ways addArrangedSubview:MGSpacer()];
    _ways.hidden = !_offers.count;
}
- (void)closePane {
    _pane.hidden = YES;
    [_output.textStorage setAttributedString:[NSAttributedString new]];
    [self focus];
}
- (void)copyOutput { MGCopyText(_output.string); [_host say:L(@"Copied.")]; }
- (void)stop { atomic_store(&_isStopped, true); }

/// Adds what has come since the last time. Says whether there is more.
- (BOOL)showMore:(MGGitScreen *)screen {
    BOOL cut = NO;
    NSArray<MGGitPrinted *> *pieces = [screen take:_isRunning && screen.waiting > 4 * AtOnce ? InFlood : AtOnce cut:&cut];
    NSTextStorage *text = _output.textStorage;
    if (cut) {
        [text setAttributedString:[NSAttributedString new]];
        _note.stringValue = L(@"Only the last 5 MB are shown.");
        _note.hidden = NO;
    }
    if (!pieces.count) return NO;
    NSRect seen = _scroll.documentVisibleRect;
    BOOL isAtEnd = NSMaxY(seen) >= NSMaxY(_output.frame) - 4;
    NSMutableAttributedString *more = [NSMutableAttributedString new];
    for (MGGitPrinted *p in pieces) [more appendAttributedString:[[NSAttributedString alloc] initWithString:p.text attributes:Attributes(p.look)]];
    [text beginEditing];
    [text appendAttributedString:more];
    if (text.length > MGGitScreen.most) {
        NSUInteger extra = text.length - MGGitScreen.most;
        [text deleteCharactersInRange:NSMakeRange(0, NSMaxRange([text.string lineRangeForRange:NSMakeRange(extra, 0)]))];
    }
    [text endEditing];
    // While it runs, the newest is what the user waits for.
    if (isAtEnd && _isRunning) [_output scrollRangeToVisible:NSMakeRange(text.length, 0)];
    return screen.waiting > 0;
}

#pragma mark - Running

- (void)remember:(NSString *)text {
    // Nothing with a password is kept.
    if (![[MGGitAddress cleaned:text] isEqualToString:text] || MGHas(text, @"\n")) return;
    [_history removeObject:text];
    [_history addObject:text];
    if (_history.count > MostLines) [_history removeObjectsInRange:NSMakeRange(0, _history.count - MostLines)];
    Keep(HistoryKey, _host.repo.place.root, _history);
}

/// The way that is left for what this line cannot do: the text waits in the clipboard, nothing is started there.
- (NSArray *)terminalFor:(NSString *)text {
    return @[L(@"Terminal"), ^{
        MGCopyText([@"git " stringByAppendingString:text]);
        [MGGitWork terminalIn:self->_folder];
        [self->_host say:L(@"The command is in the clipboard. Paste it in the Terminal.")];
    }];
}

- (void)start {
    NSString *text = MGTrimmed(_field.stringValue);
    if ([text isEqualToString:@"git"]) text = @"";
    if ([text hasPrefix:@"git "]) text = MGTrimmed([text substringFromIndex:4]);
    if (!text.length) return;
    if (_host.isBusy || _isRunning) { [_host say:L(@"Another command is still running.")]; return; }
    unichar sign = 0;
    NSArray<NSString *> *words = MGGitWordsIn(text, &sign);
    if (!words) {
        if (sign) [self explain:text text:[NSString stringWithFormat:@"%C  %@", (unichar)(sign == '\n' ? 0x21A9 : sign), L(@"This line is only for commands of Git. Pipes and variables work in the Terminal.")] ways:@[[self terminalFor:text]]];
        else [self explain:text text:L(@"A quotation mark has no other half.") ways:nil];
        return;
    }
    __block MGGitVerdict verdict;
    __block MGGitTyped *typed;
    __block NSString *word, *like;
    [_host work:^BOOL(MGGit *git, NSError **error) {
        MGGitNames *names = [git names:error];
        MGGitTyped *t;
        NSString *w, *l;
        verdict = names ? [git judge:words names:names typed:&t word:&w like:&l error:error] : MGGitVerdictNone;
        typed = t; word = w; like = l;
        return verdict != MGGitVerdictNone;
    } then:^(BOOL done) { if (done) [self go:text verdict:verdict typed:typed word:word like:like]; }];
}

- (void)go:(NSString *)text verdict:(MGGitVerdict)verdict typed:(MGGitTyped *)typed word:(NSString *)word like:(NSString *)like {
    MGGitRepo *repo = _host.repo;
    switch (verdict) {
        case MGGitVerdictNone: case MGGitVerdictNothing: return;
        case MGGitVerdictRun: [self askAbout:typed text:text]; return;
        case MGGitVerdictForeign: {
            // Once for each repository.
            NSArray *known = Kept(ProgramsKey, repo.place.root);
            if ([known containsObject:typed.name]) { [self askAbout:typed text:text]; return; }
            MGAsk(_host.window, L(@"Run This Program?"), [NSString stringWithFormat:L(@"git-%@ is a program of its own on this computer and does not belong to Git. Nobody knows what it changes, and Undo may not help."), typed.name],
                  @[L(@"Run"), L(@"Cancel")], YES, ^(NSInteger i) {
                if (i) return;
                Keep(ProgramsKey, repo.place.root, [known arrayByAddingObject:typed.name]);
                [self askAbout:typed text:text];
            });
            return;
        }
        case MGGitVerdictRefused:
            [self explain:text text:[NSString stringWithFormat:L(@"%@ leads to another repository or to other settings, so it works only in the Terminal."), word] ways:@[[self terminalFor:text]]];
            return;
        case MGGitVerdictNoSuch: {
            if (!like) { [self explain:text text:[NSString stringWithFormat:L(@"There is no command %@."), word] ways:nil]; return; }
            NSRange wrong = [text rangeOfString:word];
            NSString *right = wrong.length ? [text stringByReplacingCharactersInRange:wrong withString:like] : like;
            [self explain:text text:[NSString stringWithFormat:L(@"There is no command %@. Did you mean %@?"), word, like] ways:@[@[[@"git " stringByAppendingString:like], ^{
                self->_pane.hidden = YES;
                [self focus];
                [self set:right];
            }]]];
            return;
        }
        default: break;
    }
    NSString *first = MGGitWordsIn(text, NULL).firstObject;
    NSMutableArray *ways = [NSMutableArray array];
    if (verdict == MGGitVerdictEditor && [first isEqualToString:@"commit"]) [ways addObject:@[L(@"Open Changes"), ^{ self->_host.page = MGGitPageChanges; }]];
    if (verdict == MGGitVerdictEditor && [first isEqualToString:@"rebase"])
        [ways addObject:@[L(@"Put Unsent Commits in Order"), ^{ [self->_host join:^(MGGitSaid said) { [MGGitWork orderOf:repo in:self->_host.window then:said]; }]; }]];
    [ways addObject:[self terminalFor:text]];
    [self explain:text text:verdict == MGGitVerdictEditor ? L(@"This command opens an editor, so it works only in the Terminal.") : verdict == MGGitVerdictAsks ? L(@"This command asks questions, so it works only in the Terminal.")
                         : L(@"This command starts other programs, so it works only in the Terminal.") ways:ways];
}

/// Asks when something would get lost.
- (void)askAbout:(MGGitTyped *)typed text:(NSString *)text {
    __block MGGitLoss *loss;
    NSString *folder = _folder;
    [_host work:^BOOL(MGGit *git, NSError **error) {
        NSError *e;
        loss = [git lossOf:typed within:folder error:&e];
        if (e && error) *error = e;
        return !e;
    } then:^(BOOL done) {
        if (!done) return;
        if (!loss) { [self run:typed text:text agreed:nil]; return; }
        [self ask:typed loss:loss then:^(BOOL trash) { if (trash) [self trash:loss text:text]; else [self run:typed text:text agreed:loss]; }];
    }];
}
- (void)begin:(NSString *)text { [self remember:text]; [self set:@""]; }

- (void)trash:(MGGitLoss *)loss text:(NSString *)text {
    [self begin:text];
    NSString *root = _host.repo.place.root;
    NSMutableArray *paths = [NSMutableArray array];
    for (NSString *file in loss.files) [paths addObject:[root stringByAppendingPathComponent:file]];
    MGAction *action = [MGAction new];
    __block NSArray<NSString *> *left;
    __block NSError *problem;
    [_host work:^BOOL(MGGit *git, NSError **error) { NSError *e; left = [MGFileOps remove:paths permanently:NO action:action error:&e]; problem = e; return YES; } then:^(BOOL done) {
        [self->_host record:action];
        if (left.count || problem) [self explain:text text:[[@[problem.localizedDescription ?: @""] arrayByAddingObjectsFromArray:left] componentsJoinedByString:@"\n"] ways:nil];
        else [self->_host say:[NSString stringWithFormat:L(@"Moved to the Trash: %@"), MGFormatCount(paths.count)]];
    }];
}

static NSString *KeyOf(MGGitPoint *p) { return p ? [NSString stringWithFormat:@"%ld %@ %@ %@ %ld %@", (long)p.what, p.reference, p.before, p.after, p.time, p.kept] : @""; }

- (void)run:(MGGitTyped *)typed text:(NSString *)text agreed:(MGGitLoss *)loss {
    [self begin:text];
    [self open:text];
    NSUInteger turn = _turn;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    _stop.hidden = NO;
    _result.stringValue = L(@"Running…");
    _isRunning = YES;
    atomic_store(&_isStopped, false);
    MGGitScreen *screen = [MGGitScreen new];
    NSTimer *ticks = [NSTimer timerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *t) { [self showMore:screen]; }];
    [NSRunLoop.mainRunLoop addTimer:ticks forMode:NSRunLoopCommonModes];
    NSString *folder = _folder;
    __block int code = -1;
    __block BOOL undo = NO, changed = NO, stopped = NO;
    [_host work:^BOOL(MGGit *git, NSError **error) {
        MGGitWayBack way;
        NSString *before = KeyOf([git lastPoint:&way error:nil]);
        NSError *e;
        code = [git run:typed within:folder agreed:loss stop:^BOOL { return atomic_load(&self->_isStopped); } received:^(const char *bytes, NSUInteger length) { [screen add:bytes length:length]; } error:&e];
        [screen finish];
        MGGitPoint *last = [git lastPoint:&way error:nil];
        undo = last && way == MGGitWayFree && ![KeyOf(last) isEqualToString:before];
        if (code >= 0) return YES;
        BOOL own = [e.domain isEqualToString:MGGitDomain];
        changed = own && e.code == MGGitMeanwhile;   // what gets lost is not what the user has seen any more
        stopped = own && e.code == MGGitCancelled;
        if (error) *error = e;
        return changed || stopped;
    } then:^(BOOL done) {
        [ticks invalidate];
        self->_isRunning = NO;
        self->_stop.hidden = YES;
        if (!done) { if (self->_turn == turn) self->_pane.hidden = YES; return; }   // a window tells what went wrong
        double seconds = CFAbsoluteTimeGetCurrent() - start;
        NSString *time = MGDecimal([NSString stringWithFormat:seconds < 10 ? @"%.2f s" : @"%.0f s", seconds]);
        NSString *result = changed ? L(@"Something has changed in the meantime, so nothing was run. Run the command again.") : stopped ? [NSString stringWithFormat:@"%@ · %@", time, L(@"cancelled|git")]
            : code ? [NSString stringWithFormat:@"%@ · %@", time, [NSString stringWithFormat:L(@"ended with code %@"), @(code)]] : time;
        self->_result.stringValue = self->_result.toolTip = result;
        self->_result.textColor = code ? [MGTheme.current ink:MGTheme.current.bad] : MGTheme.current.dim;
        [self drain:screen turn:turn then:^{
            if (self->_output.textStorage.length || code || !self->_note.hidden) return;
            self->_note.stringValue = L(@"Done. Git has nothing to say about it.");
            self->_note.hidden = NO;
        }];
        NSString *name = [@"git " stringByAppendingString:typed.name ?: @""];
        if (undo) [self->_host sayDone:name]; else [self announce:[NSString stringWithFormat:@"%@: %@", name, result]];
    }];
}
/// The rest comes in portions as well, unless the next command is there already.
- (void)drain:(MGGitScreen *)screen turn:(NSUInteger)turn then:(MGBlock)then {
    if (_turn != turn) return;
    if (![self showMore:screen]) { then(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self drain:screen turn:turn then:then]; });
}

#pragma mark - The question

static NSTextField *Words(NSString *text) { return MGNote(text); }
/// What a list is about, and the list below it, as high as it needs to be.
static void Part(NSMutableArray<NSView *> *views, NSString *title, NSArray<NSArray<NSString *> *> *rows, BOOL more) {
    NSUInteger count = rows.count;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSArray<NSString *> *row in rows) {
        if (lines.count == MGGitMostLost) break;
        [lines addObject:row.count > 1 ? [NSString stringWithFormat:@"%@  (%@)", row[0], row[1]] : row[0]];
    }
    if (count > MGGitMostLost) [lines addObject:[NSString stringWithFormat:L(@"and %@ more"), MGFormatCount(count - MGGitMostLost)]]; else if (more) [lines addObject:@"…"];
    NSScrollView *area = MGTextArea([lines componentsJoinedByString:@"\n"], NO);
    NSTextView *text = area.documentView;
    text.font = [NSFont systemFontOfSize:NSFont.systemFontSize - 1];
    text.accessibilityLabel = title;
    [area.heightAnchor constraintEqualToConstant:MIN(6, lines.count) * 17 + 18].active = YES;
    [views addObjectsFromArray:@[Words(title), area]];
}
static NSArray<NSArray<NSString *> *> *Rows(NSArray<NSString *> *names) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *name in names) [rows addObject:@[name]];
    return rows;
}

- (void)ask:(MGGitTyped *)typed loss:(MGGitLoss *)loss then:(void (^)(BOOL trash))then {
    MGGitDanger danger = loss.danger;
    NSString *title, *yes, *files = MGFormatCount(loss.files.count);
    switch (danger) {
        case MGGitDangerDiscard: title = L(@"Discard Changes?"); yes = L(@"Discard Changes"); break;
        case MGGitDangerClean: case MGGitDangerRemove: title = L(@"Delete Files?"); yes = loss.files.count ? [NSString stringWithFormat:L(@"Delete %@"), files] : L(@"Delete"); break;
        case MGGitDangerForce: title = L(@"Write Over the Server?"); yes = L(@"Write Over"); break;
        case MGGitDangerServerDelete: title = L(@"Delete on the Server?"); yes = L(@"Delete on the Server"); break;
        case MGGitDangerBranch: title = L(@"Delete or Move Branches?"); yes = L(@"Go On Anyway"); break;
        case MGGitDangerTag: title = L(@"Delete or Move Tags?"); yes = L(@"Go On Anyway"); break;
        case MGGitDangerStash: title = L(@"Delete Changes Put Aside?"); yes = L(@"Delete"); break;
        case MGGitDangerRewrite: title = L(@"Change Commits That Were Sent?"); yes = L(@"Change Anyway"); break;
        default: title = L(@"Run This Command?"); yes = L(@"Run Anyway");
    }
    NSMutableArray<NSString *> *quoted = [NSMutableArray array];
    for (NSString *word in typed.words) [quoted addObject:MGGitQuoted(word)];
    NSTextField *command = Words([MGGitAddress cleaned:[@"git " stringByAppendingString:[quoted componentsJoinedByString:@" "]]]);
    command.font = Mono(NSFont.systemFontSize, NSFontWeightSemibold);
    command.textColor = MGTheme.current.text;
    command.maximumNumberOfLines = 4;
    NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObject:command];
    if (loss.files.count) Part(views, [NSString stringWithFormat:danger == MGGitDangerClean ? L(@"These files are deleted: %@") : danger == MGGitDangerRemove ? L(@"These files go to the Trash and out of Git: %@") : L(@"These files lose their changes: %@"), files], Rows(loss.files), NO);
    if (loss.covered.count) Part(views, [NSString stringWithFormat:L(@"These files are not in Git and are written over. They go to the Trash first: %@"), MGFormatCount(loss.covered.count)], Rows(loss.covered), NO);
    if (loss.names.count) Part(views, danger == MGGitDangerServerDelete ? L(@"These branches and tags disappear from the server:") : danger == MGGitDangerForce ? L(@"These branches of the server are written over:")
                               : danger == MGGitDangerTag ? L(@"Tags:") : danger == MGGitDangerStash ? L(@"These changes put aside are deleted:") : L(@"Branches:"), Rows(loss.names), NO);
    if (loss.commits.count) {
        BOOL more = loss.commits.count >= MGGitMostLost;
        NSString *count = [MGFormatCount(loss.commits.count) stringByAppendingString:more ? @"+" : @""];
        NSMutableArray *rows = [NSMutableArray array];
        for (MGGitCommit *c in loss.commits) [rows addObject:@[c.subject, [NSString stringWithFormat:@"%@, %@", c.author, MGGitWhen(c.time)]]];
        Part(views, [NSString stringWithFormat:danger == MGGitDangerForce || danger == MGGitDangerServerDelete ? L(@"These commits disappear from the server: %@") : danger == MGGitDangerRewrite ? L(@"These commits are written anew: %@")
                     : danger == MGGitDangerDiscard ? L(@"These commits leave the branch: %@") : L(@"These commits are found nowhere else: %@"), count], rows, more);
    }
    if (loss.sent) [views addObject:Words([NSString stringWithFormat:L(@"So many of these commits are on the server already: %@. Afterwards they can only be sent by force."), MGFormatCount(loss.sent)])];
    if (danger == MGGitDangerRescue) [views addObject:Words(L(@"This removes the data from which Git finds lost commits. The points to go back to of this program stay."))];
    if (loss.isUnknown) [views addObject:Words(L(@"It is not known what will disappear."))];
    if (danger == MGGitDangerForce || danger == MGGitDangerServerDelete) {
        NSDate *last = _host.repo.look.lastFetch;
        if (last) [views addObject:Words([NSString stringWithFormat:L(@"This is what was there at the last look at the server: %@."), MGGitWhen(last.timeIntervalSince1970)])];
        BOOL lease = NO;
        for (NSString *word in typed.words) lease |= [word hasPrefix:@"--force-w"];
        if (danger == MGGitDangerForce && !lease) [views addObject:Words(L(@"Safer: --force-with-lease refuses when somebody has sent something new in the meantime."))];
        if ([typed.words containsObject:@"--mirror"]) [views addObject:Words(L(@"The points to go back to of this program are sent as well."))];
        NSMutableArray *ends = [NSMutableArray array];
        for (NSString *end in loss.ends) if (ends.count < 3) [ends addObject:[end substringToIndex:MIN(10, end.length)]];
        [views addObject:Words(ends.count ? [NSString stringWithFormat:L(@"Undo does not change the server. What was there stays on this computer under %@."), [ends componentsJoinedByString:@", "]] : L(@"Undo does not change the server."))];
    } else [views addObject:Words(!loss.canUndo ? L(@"This cannot be undone.") : danger == MGGitDangerRemove ? L(@"They can be brought back from the Trash.") : L(@"You can bring everything back with Undo."))];

    __block __weak NSWindow *sheet;
    MGButton *run = [MGButton title:yes run:^{ MGEndSheet(sheet); then(NO); }], *trash = [MGButton title:L(@"Move to Trash") run:^{ MGEndSheet(sheet); then(YES); }];
    MGButton *cancel = [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }];
    MGWarnOn(run);
    // Files that are only gone from their place are the better way.
    BOOL better = danger == MGGitDangerClean && !loss.isUnknown;
    sheet = MGSheet(_host.window, @"exclamationmark.triangle", title, MGColumn(views), NSMakeSize(560, 200), better ? @[trash, run, cancel] : @[run, cancel]);
    // Return must not take anything away.
    run.keyEquivalent = trash.keyEquivalent = @"";
    run.bezelColor = nil;
    if (better) trash.bezelColor = [MGTheme.current selection:NULL];
}
@end
