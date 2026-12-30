#import "MGLookBar.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

@implementation MGLookNaming {
    NSTextField *_ending, *_problem;
    NSButton *_use;
    NSTextField *_ideasTitle;
    NSArray<MGButton *> *_ideas;
    NSString *_instead;
}
enum { NamingTop = 12, FieldHigh = 26, RowHigh = 27 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    __weak MGLookNaming *me = self;
    MGTheme *theme = MGTheme.current;
    _field = MGField(@"", @"", 200);
    for (NSLayoutConstraint *c in _field.constraints.copy) c.active = NO;
    _field.translatesAutoresizingMaskIntoConstraints = YES;
    _field.delegate = self;
    _field.accessibilityLabel = L(@"New name");
    MGColorField(_field, @"", YES);
    _ending = MGLabel(@"", theme.dim);
    _ending.font = _field.font;
    _save = MGGitPush(L(@"Save"), nil, ^{ if (me.saved) me.saved(0); });
    _save.stressed = YES;
    _save.toolTip = [L(@"Save") stringByAppendingString:@" (↩)"];
    _saveNext = MGGitPush(L(@"Save and Next"), @"arrow.right.to.line", ^{ if (me.saved) me.saved(1); });
    _saveNext.toolTip = _saveNext.accessibilityLabel = [L(@"Save and Next") stringByAppendingString:@" (⇥)"];
    _cancel = MGGitPush(L(@"Cancel"), nil, ^{ if (me.cancelled) me.cancelled(); });
    _cancel.toolTip = [L(@"Cancel") stringByAppendingString:@" (esc)"];
    _along = MGCheckbox(@"", YES);
    _along.refusesFirstResponder = YES;
    _along.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _problem = MGLabel(@"", [theme ink:theme.bad]);
    _use = [MGButton title:@"" run:^{ [me take:nil]; }];
    _use.controlSize = NSControlSizeSmall;
    _use.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _ideasTitle = MGLabel(L(@"Suggestions:"), theme.dim);
    _ideasTitle.font = _use.font;
    for (NSView *v in @[_field, _ending, _save, _saveNext, _cancel, _along, _problem, _use, _ideasTitle]) [self addSubview:v];
    for (NSButton *b in @[_save, _saveNext, _cancel, _use]) b.refusesFirstResponder = YES;
    _problem.hidden = _use.hidden = _along.hidden = _ideasTitle.hidden = YES;
    return self;
}
- (BOOL)isFlipped { return YES; }

- (void)name:(NSString *)name companions:(NSArray<NSString *> *)companions hasNext:(BOOL)next {
    _field.stringValue = name.stringByDeletingPathExtension;
    _ending.stringValue = name.pathExtension.length ? [@"." stringByAppendingString:name.pathExtension] : @"";
    _saveNext.enabled = next;
    _along.hidden = !companions.count;
    NSArray *names = [companions valueForKey:@"lastPathComponent"];
    _along.title = [NSString stringWithFormat:L(@"Also rename: %@"), [names componentsJoinedByString:@", "]];
    _along.toolTip = [names componentsJoinedByString:@"\n"];
    self.needsLayout = YES;
}

- (NSString *)value {
    NSString *name = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *ending = _ending.stringValue;
    if (!name.length) return @"";
    if (ending.length && name.length > ending.length && [[name substringFromIndex:name.length - ending.length] caseInsensitiveCompare:ending] == NSOrderedSame) name = [name substringToIndex:name.length - ending.length];
    return [name stringByAppendingString:ending];
}

- (void)say:(NSString *)problem instead:(NSString *)name {
    _instead = name;
    _problem.stringValue = _problem.toolTip = problem ?: @"";
    _problem.hidden = !problem;
    _use.hidden = !name;
    _use.title = name ? [NSString stringWithFormat:L(@"Use: %@"), name.stringByDeletingPathExtension] : @"";
    self.needsLayout = YES;
    self.superview.needsLayout = self.superview.superview.needsLayout = self.window.contentView.needsLayout = YES;
}
- (NSString *)problem { return _problem.hidden ? nil : _problem.stringValue; }

- (void)take:(NSString *)name {
    _field.stringValue = name ?: _instead.stringByDeletingPathExtension;
    [self.window makeFirstResponder:_field];
    _field.currentEditor.selectedRange = NSMakeRange(_field.stringValue.length, 0);
    if (self.changed) self.changed();
}

- (void)suggest:(NSArray<NSString *> *)names {
    for (NSView *v in _ideas) [v removeFromSuperview];
    __weak MGLookNaming *me = self;
    NSMutableArray *ideas = [NSMutableArray array];
    for (NSString *name in names) {
        MGButton *b = [MGButton title:name run:^{ [me take:name]; }];
        b.controlSize = NSControlSizeSmall;
        b.font = _use.font;
        b.toolTip = name;
        b.refusesFirstResponder = NO;
        b.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [ideas addObject:b];
        [self addSubview:b];
    }
    _ideas = ideas;
    _ideasTitle.hidden = !ideas.count;
    self.needsLayout = YES;
}

- (CGFloat)height { return NamingTop + FieldHigh + 10 + ((!_along.hidden || !_problem.hidden) ? RowHigh : 0) + (_ideas.count ? RowHigh : 0); }

- (void)layout {
    [super layout];
    enum { Side = 14, Gap = 8 };
    CGFloat right = self.bounds.size.width - Side, ending = _ending.stringValue.length ? ceil(_ending.intrinsicContentSize.width) + 10 : 0, y = NamingTop;
    // The buttons lose their words before the field gets too small to write in.
    for (int step = 0; step < 3; step++) {
        _saveNext.imagePosition = step ? NSImageOnly : NSImageLeading;
        _cancel.hidden = step > 1;
        CGFloat all = _save.fittingSize.width + _saveNext.fittingSize.width + (step > 1 ? 0 : _cancel.fittingSize.width + Gap) + 2 * Gap;
        if (right - Side - ending - all >= 260 || step == 2) break;
    }
    for (NSButton *b in @[_cancel, _saveNext, _save]) {
        if (b.hidden) continue;
        CGFloat w = ceil(b.fittingSize.width);
        b.frame = NSMakeRect(right - w, y, w, FieldHigh);
        right -= w + Gap;
    }
    right = MIN(right, Side + 520 + ending);
    _ending.frame = NSMakeRect(right - ending + 4, y + 4, MAX(0, ending - 4), 18);
    _field.frame = NSMakeRect(Side, y, right - ending - Side, FieldHigh);
    CGFloat edge = self.bounds.size.width - Side;
    y += FieldHigh + 7;
    BOOL wrong = !_problem.hidden;
    if (wrong) {
        CGFloat use = _use.hidden ? 0 : MIN(ceil(_use.fittingSize.width), edge * 0.45), words = MIN(ceil(_problem.intrinsicContentSize.width) + 6, edge - Side - use - Gap);
        _problem.frame = NSMakeRect(Side, y + 2, words, 17);
        _use.frame = NSMakeRect(Side + words + Gap, y, use, 20);
    }
    _along.alphaValue = wrong ? 0 : 1;
    _along.frame = NSMakeRect(Side - 2, y, edge - Side, 20);
    if (wrong || !_along.hidden) y += RowHigh;
    if (!_ideas.count) return;
    CGFloat x = Side, title = ceil(_ideasTitle.intrinsicContentSize.width) + 6;
    _ideasTitle.frame = NSMakeRect(x, y + 3, title, 15);
    x += title + Gap;
    CGFloat most = (edge - x - Gap * (_ideas.count - 1)) / _ideas.count;
    for (NSButton *b in _ideas) {
        CGFloat w = MIN(most, ceil(b.fittingSize.width));
        b.frame = NSMakeRect(x, y, w, 20);
        x += w + Gap;
    }
}

- (void)controlTextDidChange:(NSNotification *)n { if (self.changed) self.changed(); }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
    if (text.hasMarkedText) return NO;
    if (command == @selector(insertNewline:)) { if (self.saved) self.saved(0); return YES; }
    if (command == @selector(insertTab:)) { if (self.saved) self.saved(1); return YES; }
    if (command == @selector(insertBacktab:)) { if (self.saved) self.saved(-1); return YES; }
    if (command == @selector(cancelOperation:)) { if (self.cancelled) self.cancelled(); return YES; }
    if (command == @selector(moveDown:) && _ideas.count) { [self.window makeFirstResponder:_ideas[0]]; return YES; }
    return NO;
}
@end

@implementation MGLookBar {
    MGButton *_answer;
    NSTextField *_said;
    NSArray<NSButton *> *_right;
    NSMutableSet<NSButton *> *_out;
}
enum { BarHigh = 54 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    __weak MGLookBar *me = self;
    MGTheme *theme = MGTheme.current;
    _back = [MGButton symbol:@"chevron.left" tip:@"" run:nil];
    _next = [MGButton symbol:@"chevron.right" tip:@"" run:nil];
    _pencil = [MGButton symbol:@"pencil" tip:[L(@"Rename") stringByAppendingString:@" (F2)"] run:^{ if (me.wantsName) me.wantsName(); }];
    _trash = [MGButton symbol:@"trash" tip:@"" run:nil];
    _other = [MGButton symbol:@"arrow.right.square" tip:@"" run:nil];
    _share = [MGButton symbol:@"square.and.arrow.up" tip:@"" run:nil];
    _list = [MGButton symbol:@"sidebar.right" tip:@"" run:nil];
    _more = [MGButton symbol:@"ellipsis.circle" tip:L(@"More") run:nil];
    _open = MGGitPush(L(@"Open"), nil, nil);
    _open.refusesFirstResponder = YES;
    _counter = MGLabel(@"", theme.dim);
    _counter.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    _counter.alignment = NSTextAlignmentCenter;
    _name = MGLabel(@"", theme.text);
    _name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    [_name addGestureRecognizer:[[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(namePressed:)]];
    _line = MGLabel(@"", theme.dim);
    _said = MGLabel(@"", theme.text);
    _line.font = _said.font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    _line.lineBreakMode = NSLineBreakByTruncatingTail;
    _answer = [MGButton title:@"" run:nil];
    _answer.controlSize = NSControlSizeSmall;
    _answer.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _answer.refusesFirstResponder = YES;
    _said.hidden = _answer.hidden = YES;
    _right = @[_trash, _other, _share, _list, _open, _more];
    _out = [NSMutableSet set];
    _canName = YES;
    for (NSArray *views in @[_right, @[_back, _counter, _next, _name, _pencil, _line, _said, _answer]]) for (NSView *v in views) [self addSubview:v];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)namePressed:(id)sender { if (self.canName && self.wantsName) self.wantsName(); }
- (void)setSteps:(BOOL)steps { _steps = steps; self.needsLayout = YES; }
- (void)setCanName:(BOOL)can { _canName = can; self.needsLayout = YES; }
- (BOOL)leavesOut:(NSButton *)button { return [_out containsObject:button]; }
- (CGFloat)height { return _naming ? _naming.height : BarHigh; }

- (void)setNaming:(MGLookNaming *)naming {
    [_naming removeFromSuperview];
    _naming = naming;
    if (naming) [self addSubview:naming];
    self.needsLayout = YES;
}

- (void)layout {
    [super layout];
    for (NSView *v in self.subviews) if (v != _naming) v.alphaValue = _naming ? 0 : 1;
    _naming.frame = self.bounds;
    enum { Side = 14, Gap = 6, Icon = 28, LeastName = 200 };
    CGFloat w = self.bounds.size.width, x = Side, middle = BarHigh / 2;
    _back.hidden = _next.hidden = !_steps;
    CGFloat count = _counter.stringValue.length ? ceil(_counter.intrinsicContentSize.width) + 4 : 0;
    if (_steps) { _back.frame = NSMakeRect(x - 4, middle - 13, 26, 26); x += 24; }
    _counter.frame = NSMakeRect(x, middle - 8, count, 16);
    x += count;
    if (_steps) { _next.frame = NSMakeRect(x, middle - 13, 26, 26); x += 26; }
    if (count) x += 14;
    CGFloat open = ceil(_open.fittingSize.width);
    [_out removeAllObjects];
    CGFloat room = 0;
    for (NSButton *b in _right) if (!b.enabled && b != _more) [_out addObject:b];
    NSArray<NSButton *> *order = @[_other, _open, _share, _trash, _list];
    for (NSUInteger i = 0; i <= order.count; i++) {
        room = Side;
        for (NSButton *b in _right) if (![_out containsObject:b]) room += (b == _open ? open : Icon) + Gap;
        if (w - x - room >= LeastName || i == order.count) break;
        [_out addObject:order[i]];
    }
    CGFloat right = w - Side;
    for (NSButton *b in _right.reverseObjectEnumerator) {
        b.hidden = [_out containsObject:b];
        if (b.hidden) continue;
        CGFloat wide = b == _open ? open : Icon;
        b.frame = NSMakeRect(right - wide, middle - 13, wide, 26);
        right -= wide + Gap;
    }
    CGFloat space = MAX(0, right - x - 8), pencil = _canName ? 26 : 0, name = MIN(space - pencil, ceil(_name.intrinsicContentSize.width) + 6);
    _name.frame = NSMakeRect(x - 2, 9, MAX(0, name), 18);
    _pencil.hidden = !_canName;
    _pencil.frame = NSMakeRect(x + name + 2, 6, 24, 22);
    for (NSUInteger n = _facts.count; n; n--) {
        _line.stringValue = [[_facts subarrayWithRange:NSMakeRange(0, n)] componentsJoinedByString:@" · "];
        if (ceil(_line.intrinsicContentSize.width) + 4 <= space) break;
    }
    _line.frame = NSMakeRect(x - 2, 29, space, 16);
    CGFloat answer = _answer.hidden ? 0 : MIN(ceil(_answer.fittingSize.width), space * 0.6);
    CGFloat words = MIN(ceil(_said.intrinsicContentSize.width) + 6, space - (answer ? answer + 8 : 0));
    _said.frame = NSMakeRect(x - 2, 29, words, 16);
    _answer.frame = NSMakeRect(x + words + 8, 27, answer, 20);
    _name.toolTip = _name.stringValue;
    _line.toolTip = [_facts componentsJoinedByString:@" · "];
}

- (void)setFacts:(NSArray<NSString *> *)facts { _facts = [facts copy]; self.needsLayout = YES; }

- (void)say:(NSString *)text button:(NSString *)title run:(MGBlock)run {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hush) object:nil];
    __weak MGLookBar *me = self;
    _said.stringValue = _said.toolTip = text;
    _said.hidden = NO;
    _line.hidden = YES;
    _answer.hidden = !title;
    _answer.title = title ?: @"";
    _answer.block = run ? ^{ [me hush]; run(); } : nil;
    self.needsLayout = YES;
    [self performSelector:@selector(hush) withObject:nil afterDelay:6 inModes:@[NSRunLoopCommonModes]];
}
- (void)hush {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hush) object:nil];
    _said.hidden = _answer.hidden = YES;
    _line.hidden = NO;
}
- (BOOL)isSaying { return !_said.hidden; }
- (NSString *)said { return _said.hidden ? nil : _said.stringValue; }
@end
