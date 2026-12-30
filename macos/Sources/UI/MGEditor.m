#import "MGEditor.h"
#import "MGCode.h"
#import "MGFileOps.h"
#import "MGGitSpace.h"
#import "MGGitWindow.h"
#import "MGGitPanes.h"
#import "MGGitWork.h"
#import "MGLocalization.h"

enum { EditLimit = 50 << 20, ReadLimit = 100 << 20, PeopleLimit = 2 << 20, PeopleLines = 20000 };   // bytes

@interface MGEditor ()
- (BOOL)key:(NSEvent *)event;
@end

/// Its keys come before those of the main menu, which belong to the lists of files.
@interface MGTextWindow : NSWindow
@end
@implementation MGTextWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event { return (event.type == NSEventTypeKeyDown && [(MGEditor *)self.windowController key:event]) || [super performKeyEquivalent:event]; }
- (void)sendEvent:(NSEvent *)event { if (event.type != NSEventTypeKeyDown || ![(MGEditor *)self.windowController key:event]) [super sendEvent:event]; }
@end

/// Flat, with a light behind it when the pointer is there or it is switched on.
@interface MGFlatButton : MGHoverButton
@end
@implementation MGFlatButton
- (NSSize)intrinsicContentSize { NSSize s = super.intrinsicContentSize; return NSMakeSize(MAX(26, s.width + 6), 22); }
- (void)drawRect:(NSRect)dirty {
    if (self.state == NSControlStateValueOn) {
        [MGFade(MGTheme.current.accent, 0.28) set];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6] fill];
    }
    [self drawHover];
    [super drawRect:dirty];
}
+ (instancetype)title:(NSString *)title symbol:(NSString *)symbol tip:(NSString *)tip run:(MGBlock)block {
    MGFlatButton *b = [self title:@"" run:block];
    b.refusesFirstResponder = YES;
    b.toolTip = b.accessibilityLabel = tip;
    b.contentTintColor = MGTheme.current.text;
    if (symbol) { b.image = MGSymbol(symbol, tip); b.imagePosition = title.length ? NSImageLeading : NSImageOnly; }
    if (title.length) [b say:title];
    return b;
}
- (void)say:(NSString *)title {
    self.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{ NSForegroundColorAttributeName: MGTheme.current.text, NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize] }];
    [self invalidateIntrinsicContentSize];
}
@end

@implementation MGEditor {
    NSString *_path, *_saved;
    MGItem *_from;         // the window shows only a copy of this
    MGTextFile *_file;
    MGCoding _savedCoding;
    MGLineEnd _savedEnd;
    MGCode *_code;
    NSDate *_diskDate;
    NSTextField *_place, *_note;
    MGFlatButton *_language, *_encoding, *_ends;
    NSUInteger _noteTurn;
    // Searching
    NSStackView *_bar, *_replaceRow;
    NSSearchField *_what;
    NSTextField *_with, *_count;
    MGFlatButton *_case, *_words, *_pattern, *_inside, *_listed;
    MGRanges *_found;
    NSUInteger _current, _anchor, _search;
    NSRange _scope;
    MGGrid *_list;
    // Who wrote the lines
    MGGitRepo *_repo;
    BOOL _people;
    NSUInteger _asking;
}

static NSMutableArray<MGEditor *> *windows;
static NSString *lastSearch;

#pragma mark Opening

+ (BOOL)reads:(MGItem *)item {
    if (item->isFolder || item->isParent || item->isRemote) return NO;
    // Quick Look shows these as they are meant: a drawing, a page of text with its fonts, a table.
    if ([@[@"svg", @"rtf", @"webarchive", @"csv", @"tsv"] containsObject:item->name.pathExtension.lowercaseString]) return NO;
    BOOL code = [MGSyntax forFile:item->name firstLine:nil] != nil;
    if (!code && item->kind != MGKindText && item->kind != MGKindCode && item->kind != MGKindOther) return NO;
    return [MGTextFile isText:item.path];
}

+ (void)open:(NSString *)path editing:(BOOL)editing failed:(void (^)(NSError *))failed { [self open:path editing:editing then:nil failed:failed]; }

+ (void)open:(NSString *)path line:(NSUInteger)line column:(NSUInteger)column length:(NSUInteger)length failed:(void (^)(NSError *))failed {
    [self open:path editing:NO then:^(MGEditor *e) {
        [e.window layoutIfNeeded];
        [e->_code goToLine:line column:column length:length];
    } failed:failed];
}

+ (void)open:(NSString *)path editing:(BOOL)editing then:(void (^)(MGEditor *))then failed:(void (^)(NSError *))failed {
    if (!windows) windows = [NSMutableArray array];
    for (MGEditor *e in windows) if ([MGFileOps isSameFile:e->_path as:path]) {
        if (editing) [e edit:nil];
        [e.window makeKeyAndOrderFront:nil];
        if (then) then(e);
        return;
    }
    __block MGTextFile *file;
    __block NSError *error;
    MGBackground(^{ file = [MGTextFile read:path limit:ReadLimit error:&error]; }, ^{
        if (!file) { if (failed) failed(error); return; }
        for (MGEditor *e in windows) if ([MGFileOps isSameFile:e->_path as:path]) return;   // asked twice
        // Reading needs only one window: the next file takes the place of the last one.
        MGEditor *before = nil;
        for (MGEditor *e in windows) if (!e->_code.editable) before = e;
        MGEditor *e = [[self alloc] initWithPath:path file:file];
        [windows addObject:e];
        if (before && !editing) { [e.window setFrame:before.window.frame display:NO]; [before.window close]; }
        if (editing) [e edit:nil];
        [e.window makeKeyAndOrderFront:nil];
        if (then) then(e);
    });
}

+ (void)openPeople:(NSString *)path failed:(void (^)(NSError *))failed { [self open:path editing:NO then:^(MGEditor *e) { e->_people = YES; [e makeButtons]; [e askPeople]; } failed:failed]; }

+ (BOOL)closeReading:(NSString *)path {
    for (MGEditor *e in windows) if (!e->_code.editable && [e->_path isEqualToString:path]) { [e.window close]; return YES; }
    return NO;
}

+ (NSWindow *)windowOf:(NSString *)path { for (MGEditor *e in windows) if ([e->_path isEqualToString:path]) return e.window; return nil; }
+ (void)tell:(NSString *)text bad:(BOOL)bad about:(NSString *)path { for (MGEditor *e in windows) if ([e->_path isEqualToString:path]) [e note:text bad:bad]; }
static NSString *(^titled)(NSString *);
+ (NSString *(^)(NSString *))titled { return titled; }
+ (void)setTitled:(NSString *(^)(NSString *))block { titled = [block copy]; }

static MGItem *(^origin)(NSString *);
+ (MGItem *(^)(NSString *))origin { return origin; }
+ (void)setOrigin:(MGItem *(^)(NSString *))block { origin = [block copy]; }

static NSString *(^original)(MGItem *, BOOL);
+ (NSString *(^)(MGItem *, BOOL))original { return original; }
+ (void)setOriginal:(NSString *(^)(MGItem *, BOOL))block { original = [block copy]; }

+ (BOOL)allSaved {
    for (MGEditor *e in windows)
        if (e.window.documentEdited) { [e.window makeKeyAndOrderFront:nil]; [e.window performClose:nil]; return NO; }
    return YES;
}

static NSString *Tip(NSString *name, NSString *keys) { return [NSString stringWithFormat:@"%@ (%@)", L(name), keys]; }
static NSDate *DiskDate(NSString *path) { return [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate; }
static BOOL Setting(NSString *key) { return ![NSUserDefaults.standardUserDefaults boolForKey:key]; }   // all of them say what is off

- (instancetype)initWithPath:(NSString *)path file:(MGTextFile *)file {
    NSWindow *w = [[MGTextWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 640)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    _path = [path copy];
    _from = origin ? origin(path) : nil;
    _diskDate = DiskDate(path);
    _current = NSNotFound;
    w.delegate = self;
    NSString *title = titled ? titled(path) : nil;
    if (!title) w.representedFilename = path;
    w.title = title ?: path.lastPathComponent;
    w.backgroundColor = MGTheme.current.chrome;
    w.titlebarAppearsTransparent = YES;
    w.minSize = NSMakeSize(620, 320);

    MGTheme *theme = MGTheme.current;
    _place = MGLabel(@"", theme.dim);
    _note = MGLabel(@"", theme.dim);
    for (NSTextField *f in @[_place, _note]) f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_place setContentCompressionResistancePriority:NSLayoutPriorityDefaultHigh forOrientation:NSLayoutConstraintOrientationHorizontal];
    __weak MGEditor *me = self;
    _language = [MGFlatButton title:@"-" symbol:nil tip:L(@"Language of the code") run:^{ [me chooseLanguage]; }];
    _encoding = [MGFlatButton title:@"-" symbol:nil tip:L(@"Encoding") run:^{ [me chooseEncoding]; }];
    _ends = [MGFlatButton title:@"-" symbol:nil tip:L(@"Line ends") run:^{ [me chooseEnds]; }];
    [self show:file];

    [self makeBar];
    _list = [[MGGrid alloc] initWithColumns:@[L(@"Line|number"), L(@"Text")] widths:@[@60, @700] checkable:NO];
    _list.table.accessibilityLabel = L(@"Find in this file");
    _list.hidden = YES;
    NSLayoutConstraint *height = [_list.heightAnchor constraintEqualToConstant:170];
    height.priority = NSLayoutPriorityDefaultHigh;
    height.active = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(picked:) name:NSTableViewSelectionDidChangeNotification object:_list.table];

    [self arrange];
    [w setContentSize:NSMakeSize(900, 640)];
    [w center];
    if (![w setFrameUsingName:@"text"]) [w center];
    for (MGEditor *e in windows) if (NSEqualPoints(e.window.frame.origin, w.frame.origin)) [w setFrameOrigin:NSMakePoint(w.frame.origin.x + 24, w.frame.origin.y - 24)];
    return self;
}

/// Puts a text into the window, the first one or one that was read again.
- (void)show:(MGTextFile *)file {
    _file = file;
    _saved = file.text;
    _savedCoding = file.coding; _savedEnd = file.end;
    BOOL editable = _code.editable;
    MGSyntax *syntax = _code ? _code.syntax : [MGSyntax forFile:_path.lastPathComponent firstLine:[file.text substringToIndex:MIN(file.text.length, 200u)]];
    MGCode *code = [[MGCode alloc] initWithText:file.text syntax:syntax editable:editable];
    code.view.accessibilityLabel = _path.lastPathComponent;
    code.step = syntax.useTabs ? @"\t" : [MGText indentOf:file.text];
    code.numbers = Setting(@"textNoNumbers"); code.colors = Setting(@"textNoColors"); code.wraps = Setting(@"textNoWrap");
    code.invisibles = [NSUserDefaults.standardUserDefaults boolForKey:@"textInvisibles"];
    CGFloat size = [NSUserDefaults.standardUserDefaults doubleForKey:@"textSize"];
    if (size) code.size = size;
    __weak MGEditor *me = self;
    code.changed = ^{ [me textChanged]; };
    code.moved = ^{ [me showPlace]; };
    code.person = ^(MGGitCommit *commit) { [me showCommit:commit]; };
    _code = code;
    if (_bar) [self arrange];
    [self showPlace];
    [self askPeople];
}

#pragma mark Who wrote the lines

/// Looks for a repository, and asks Git when the column is wanted. What is there stays until the answer comes.
- (void)askPeople {
    if (_file.cut || _file.text.length > PeopleLimit || _code.lines.count > PeopleLines) { _people = NO; return; }
    NSUInteger ticket = ++_asking;
    NSString *path = _from ? _from.path : _path;
    MGGitSpace *past = [MGGitSpace at:path];
    if (!past && ![path hasPrefix:@"/"]) return;
    BOOL wanted = _people;
    __block MGGitLook *look;
    MGBackground(^{ look = [MGGitLook at:past ? past.root : path.stringByDeletingLastPathComponent]; }, ^{
        if (ticket != self->_asking) return;
        MGGitRepo *repo = look ? [MGGitRepo with:look] : nil;
        BOOL news = !repo != !self->_repo;
        self->_repo = repo;
        if (news) [self makeButtons];
        if (!repo || !wanted) return;
        MGGit *git = repo.git;
        if (!git) { [self showPeople:NO]; [MGGitWork howToInstallIn:self.window]; return; }
        __block MGGitBlame *blame;
        __block NSError *error;
        MGBackground(^{ NSError *e; blame = [MGGitBlame of:path git:git error:&e]; error = e; }, ^{
            if (ticket != self->_asking) return;
            if (blame) { self->_code.people = blame; [self checkEdited]; return; }
            [self showPeople:NO];
            __weak MGEditor *me = self;
            if ([error.domain isEqualToString:MGGitDomain] && (error.code == MGGitNotTrusted || error.code == MGGitNotOwner)) [MGGitWork explain:error of:repo in:self.window again:^{ [me showPeople:YES]; }];
            else [self note:error.localizedDescription bad:NO];
        });
    });
}
- (void)showPeople:(BOOL)on {
    _people = on;
    if (on) [self askPeople]; else { _asking++; _code.people = nil; }
    [self makeButtons];
}
- (void)togglePeople:(id)sender { [self showPeople:!_people]; }
- (void)showCommit:(MGGitCommit *)commit {
    MGGitWindow *w = [MGGitWindow open:_repo page:MGGitPageHistory path:nil];
    [w.history go:commit.identifier];
}

- (void)arrange {
    NSStackView *status = MGRow(@[_place, _note, MGSpacer(), _language, _encoding, _ends]);
    status.spacing = 6;
    status.edgeInsets = NSEdgeInsetsMake(4, 12, 6, 8);
    [_note setContentHuggingPriority:2 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_code setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    NSStackView *all = MGColumn(@[_bar, _code, _list, status]);
    all.spacing = 0;
    self.window.contentView = all;
    [_code.heightAnchor constraintGreaterThanOrEqualToAnchor:_list.heightAnchor].active = YES;   // in a low window the text keeps its half
    [self makeButtons];
    [self.window makeFirstResponder:_code.view];
}

/// The commands in the title bar. Reading needs fewer of them.
- (void)makeButtons {
    NSWindow *w = self.window;
    while (w.titlebarAccessoryViewControllers.count) [w removeTitlebarAccessoryViewControllerAtIndex:0];
    __weak MGEditor *me = self;
    NSMutableArray *buttons = [NSMutableArray array];
    if (_code.editable) {
        [buttons addObject:[MGFlatButton title:L(@"Save") symbol:@"square.and.arrow.down" tip:Tip(@"Save", @"⌘S") run:^{ [me saveDocument:nil]; }]];
        [buttons addObject:[MGFlatButton title:L(@"Tidy Up") symbol:@"wand.and.stars" tip:L(@"Sort, clean and format the text") run:nil]];
    } else if (!_file.cut && _file.text.length <= EditLimit && !(_from && original(_from, NO))) [buttons addObject:[MGFlatButton title:L(@"Edit") symbol:@"pencil" tip:L(@"Edit this text (F4)") run:^{ [me edit:nil]; }]];
    [buttons addObject:[MGFlatButton title:nil symbol:@"magnifyingglass" tip:Tip(@"Find", @"⌘F") run:^{ [me showFind:nil]; }]];
    [buttons addObject:[MGFlatButton title:nil symbol:@"textformat.size" tip:L(@"How the text looks") run:nil]];
    __weak MGFlatButton *look = buttons.lastObject;
    if (_repo) {
        MGFlatButton *people = [MGFlatButton title:nil symbol:@"person.2" tip:L(@"Who Changed the Lines") run:^{ [me togglePeople:nil]; }];
        people.buttonType = NSButtonTypeMomentaryChange;
        people.state = _people;
        [buttons insertObject:people atIndex:buttons.count - 1];
    }
    __weak MGFlatButton *tidy = _code.editable ? buttons[1] : nil;
    look.block = ^{ [me open:[me lookMenu] under:look]; };
    tidy.block = ^{ [me open:[me tidyMenu] under:tidy]; };
    NSStackView *row = MGRow(buttons);
    row.spacing = 10;
    row.edgeInsets = NSEdgeInsetsMake(0, 0, 0, 10);
    [row setFrameSize:row.fittingSize];
    NSTitlebarAccessoryViewController *c = [NSTitlebarAccessoryViewController new];
    c.view = row;
    c.layoutAttribute = NSLayoutAttributeTrailing;
    [w addTitlebarAccessoryViewController:c];
}

- (void)open:(NSMenu *)menu under:(NSView *)view { [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, view.isFlipped ? NSMaxY(view.bounds) + 4 : -4) inView:view]; }

- (void)edit:(id)sender {
    if (_code.editable) return;
    if (_file.cut || _file.text.length > EditLimit) { [self note:[NSString stringWithFormat:L(@"Files over %@ open only for reading."), MGFormatBytes(EditLimit)] bad:NO]; return; }
    if (_from) {
        NSString *why = original(_from, YES);
        if (why) [self note:why bad:NO];
        return;
    }
    NSTextView *view = _code.view;
    // Typing must not jump away from what is on the screen.
    NSRange glyphs = [view.layoutManager glyphRangeForBoundingRect:view.visibleRect inTextContainer:view.textContainer];
    NSRange seen = [view.layoutManager characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    if (!NSLocationInRange(view.selectedRange.location, seen) && seen.length) view.selectedRange = NSMakeRange([_code.lines startOf:[_code.lines lineAt:seen.location]], 0);
    _code.editable = YES;
    [self makeButtons];
    _replaceRow.hidden = YES;
    if (_bar.hidden) [self.window makeFirstResponder:view];
    [self showPlace];
}

#pragma mark Keys and menus

typedef struct { const char *title, *action; unichar key; NSEventModifierFlags flags; int kind; } Command;   // kind 1: only for writing
enum { Cmd = NSEventModifierFlagCommand, Shift = NSEventModifierFlagShift, Opt = NSEventModifierFlagOption };
static const Command commands[] = {
    { "Save", "saveDocument:", 's', Cmd, 1 }, { "Find", "showFind:", 'f', Cmd, 0 }, { "Find and Replace", "showReplace:", 'f', Cmd | Opt, 1 },
    { "Next|place", "findNext:", 'g', Cmd, 0 }, { "Previous|place", "findPrevious:", 'g', Cmd | Shift, 0 }, { "Go to Line", "goToLine:", 'l', Cmd, 0 },
    { "Duplicate Lines", "duplicateLines:", 'd', Cmd, 1 }, { "Delete Lines", "deleteLines:", 'k', Cmd | Shift, 1 },
    { "Move Lines Up", "moveLinesUp:", NSUpArrowFunctionKey, Opt, 1 }, { "Move Lines Down", "moveLinesDown:", NSDownArrowFunctionKey, Opt, 1 },
    { "Comment", "toggleComment:", '/', Cmd, 1 },
    { "Larger Text", "larger:", '+', Cmd, 0 }, { "Smaller Text", "smaller:", '-', Cmd, 0 }, { "Normal Size", "normalSize:", '0', Cmd, 0 },
};

- (NSMenuItem *)item:(const char *)action {
    for (size_t i = 0; i < sizeof commands / sizeof *commands; i++) if (!strcmp(commands[i].action, action)) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:commands[i].key == 'l' ? [L(@"Go to Line") stringByAppendingString:@"…"] : L(@(commands[i].title)) action:sel_registerName(action) keyEquivalent:[NSString stringWithCharacters:&commands[i].key length:1]];
        item.keyEquivalentModifierMask = commands[i].flags;
        item.target = self;
        return item;
    }
    return nil;
}
- (NSMenuItem *)item:(NSString *)title action:(SEL)action tag:(NSInteger)tag on:(BOOL)on {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self; item.tag = tag; item.state = on;
    return item;
}

- (BOOL)key:(NSEvent *)event {
    if (self.window.attachedSheet || MGIsComposing(self.window)) return NO;
    NSEventModifierFlags flags = event.modifierFlags & (Cmd | Shift | Opt | NSEventModifierFlagControl);
    NSString *keys = event.charactersIgnoringModifiers.lowercaseString;
    unichar key = keys.length ? [keys characterAtIndex:0] : 0;
    BOOL inText = self.window.firstResponder == _code.view, writing = _code.editable;
    if (key == NSF3FunctionKey && !(flags & ~Shift)) {
        if (!_bar.hidden || _found.count) [self step:flags & Shift ? -1 : 1];
        else if (!writing) [self.window performClose:nil];   // the same key that opened it
        return YES;
    }
    if (key == NSF4FunctionKey && !flags) { [self edit:nil]; return YES; }
    if (key == 27 && !flags) {
        if (!_bar.hidden) { [self hideBar]; return YES; }
        if (!writing) { [self.window performClose:nil]; return YES; }
        return NO;
    }
    if (key == ' ' && !flags && inText && !writing) { [self.window performClose:nil]; return YES; }
    if (key == '\t' && inText && !writing) return NO;
    if (key == '=' && flags == Cmd) key = '+';   // without Shift, as everywhere on the Mac
    if (key == '+' && flags == (Cmd | Shift)) flags = Cmd;
    for (size_t i = 0; i < sizeof commands / sizeof *commands; i++) {
        const Command *c = &commands[i];
        if (c->key != key || c->flags != flags || (c->kind == 1 && !writing)) continue;
        if (flags == Opt && !inText) return NO;
        ((void (*)(id, SEL, id))[self methodForSelector:sel_registerName(c->action)])(self, sel_registerName(c->action), nil);
        return YES;
    }
    return NO;
}

- (NSMenu *)lookMenu {
    NSMenu *m = [NSMenu new];
    [m addItem:[self item:L(@"Line Numbers") action:@selector(toggle:) tag:0 on:_code.numbers]];
    [m addItem:[self item:L(@"Syntax Colours") action:@selector(toggle:) tag:1 on:_code.colors]];
    [m addItem:[self item:L(@"Wrap Lines") action:@selector(toggle:) tag:2 on:_code.wraps]];
    [m addItem:[self item:L(@"Spaces, Tabs and Line Ends") action:@selector(toggle:) tag:3 on:_code.invisibles]];
    [m addItem:NSMenuItem.separatorItem];
    for (NSString *a in @[@"larger:", @"smaller:", @"normalSize:"]) [m addItem:[self item:a.UTF8String]];
    [m addItem:NSMenuItem.separatorItem];
    [m addItem:[self item:"goToLine:"]];
    [m addItem:[self item:[L(@"Statistics") stringByAppendingString:@"…"] action:@selector(statistics:) tag:0 on:NO]];
    return m;
}
- (void)toggle:(NSMenuItem *)item {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    switch (item.tag) {
        case 0: _code.numbers = !_code.numbers; [d setBool:!_code.numbers forKey:@"textNoNumbers"]; break;
        case 1: _code.colors = !_code.colors; [d setBool:!_code.colors forKey:@"textNoColors"]; break;
        case 2: _code.wraps = !_code.wraps; [d setBool:!_code.wraps forKey:@"textNoWrap"]; break;
        default: _code.invisibles = !_code.invisibles; [d setBool:_code.invisibles forKey:@"textInvisibles"];
    }
}
- (void)resize:(CGFloat)size { _code.size = size; [NSUserDefaults.standardUserDefaults setDouble:_code.size forKey:@"textSize"]; }
- (void)larger:(id)sender { [self resize:_code.size + 1]; }
- (void)smaller:(id)sender { [self resize:_code.size - 1]; }
- (void)normalSize:(id)sender { [self resize:NSFont.systemFontSize - 1]; }

- (NSMenu *)tidyMenu {
    NSMenu *m = [NSMenu new];
    for (NSString *a in @[@"duplicateLines:", @"deleteLines:", @"moveLinesUp:", @"moveLinesDown:", @"toggleComment:"]) [m addItem:[self item:a.UTF8String]];
    NSArray *groups = @[@[L(@"Sort Lines Ascending"), L(@"Sort Lines Descending"), L(@"Remove Repeated Lines"), L(@"Remove Empty Lines"), L(@"Remove Spaces at Line Ends"), L(@"Join Lines")],
                        @[L(@"UPPER CASE"), L(@"lower case"), L(@"Title Case")], @[L(@"Tabs to Spaces"), L(@"Spaces to Tabs")],
                        @[L(@"Format JSON"), L(@"Compact JSON"), L(@"Format XML"), L(@"Compact XML")]];
    NSInteger tag = 0;
    for (NSArray *group in groups) {
        [m addItem:NSMenuItem.separatorItem];
        for (NSString *title in group) [m addItem:[self item:title action:@selector(tidy:) tag:tag++ on:NO]];
    }
    return m;
}

- (void)duplicateLines:(id)sender { [_code duplicateLines]; }
- (void)deleteLines:(id)sender { [_code deleteLines]; }
- (void)moveLinesUp:(id)sender { [_code moveLines:-1]; }
- (void)moveLinesDown:(id)sender { [_code moveLines:1]; }
- (void)toggleComment:(id)sender { [_code toggleComment]; }

- (void)tidy:(NSMenuItem *)item {
    NSUInteger width = [_code.step isEqualToString:@"\t"] ? 4 : _code.step.length;
    __block NSUInteger wrong = NSNotFound;
    NSRange selected = _code.view.selectedRange;
    NSString *step = _code.step;
    NSInteger what = item.tag;
    if (what == 5) { [_code joinLines]; return; }
    if (what > 5 && what < 9) {
        [_code changeWords:^NSString *(NSString *s) { return what == 6 ? s.localizedUppercaseString : what == 7 ? s.localizedLowercaseString : s.localizedCapitalizedString; } name:item.title];
        return;
    }
    NSString *(^change)(NSString *) = ^NSString *(NSString *s) {
        switch (what) {
            case 0: return [MGText sorted:s descending:NO];
            case 1: return [MGText sorted:s descending:YES];
            case 2: return [MGText unique:s];
            case 3: return [MGText withoutEmpty:s];
            case 4: return [MGText trimmed:s];
            case 9: return [MGText spacesFromTabs:s width:width];
            case 10: return [MGText tabsFromSpaces:s width:width];
            case 11: return [MGText json:s step:step wrong:&wrong];
            case 12: return [MGText json:s step:nil wrong:&wrong];
            case 13: return [MGText xml:s step:step wrong:&wrong];
            default: return [MGText xml:s step:nil wrong:&wrong];
        }
    };
    if (item.tag == 9) _code.step = [@"" stringByPaddingToLength:width withString:@" " startingAtIndex:0];
    if (item.tag == 10) _code.step = @"\t";
    NSUInteger from = selected.length ? [_code.lines wholeLines:selected].location : 0;
    if ([_code changeLines:change everything:YES name:item.title]) return;
    if (wrong == NSNotFound) { [self note:L(@"There is nothing to change.") bad:NO]; return; }
    NSUInteger at = MIN(from + wrong, _code.text.length), line = [_code.lines lineAt:at];
    _code.view.selectedRange = NSMakeRange(at, 0);
    [_code show:NSMakeRange(at, 0)];
    [self note:[NSString stringWithFormat:item.tag < 13 ? L(@"This is not correct JSON: line %lu, column %lu.") : L(@"This is not correct XML: line %lu, column %lu."), line + 1, at - [_code.lines startOf:line] + 1] bad:YES];
}

- (void)goToLine:(id)sender {
    NSUInteger line = [_code.lines lineAt:_code.view.selectedRange.location];
    __weak MGEditor *me = self;
    MGPrompt(self.window, L(@"Go to Line"), [NSString stringWithFormat:L(@"A number from 1 to %lu. A column can follow after a colon."), _code.lines.count], @(line + 1).stringValue, L(@"Go"), NO, ^(NSString *value) {
        MGEditor *e = me;
        NSArray<NSString *> *parts = [value componentsSeparatedByString:@":"];
        [e->_code goToLine:(NSUInteger)MAX(1, parts[0].integerValue) column:parts.count > 1 ? (NSUInteger)MAX(1, parts[1].integerValue) : 1];
        [e.window makeFirstResponder:e->_code.view];
    });
}

- (void)statistics:(id)sender {
    NSString *(^count)(NSString *) = ^(NSString *text) {
        NSUInteger c, w, l;
        [MGText count:text characters:&c words:&w lines:&l];
        NSString *(^n)(NSUInteger) = ^(NSUInteger v) { return MGFormatCount(v); };
        return [NSString stringWithFormat:L(@"Characters: %@\nWords: %@\nLines: %@"), n(c), n(w), n(l)];
    };
    NSRange r = _code.view.selectedRange;
    NSString *text = count(_code.text);
    if (r.length) text = [NSString stringWithFormat:@"%@\n\n%@\n%@", text, L(@"Selection:"), count([_code.text substringWithRange:r])];
    MGAlert(self.window, L(@"Statistics"), text);
}

#pragma mark The bottom row

- (void)showPlace {
    NSUInteger at = _code.view.selectedRange.location, line = [_code.lines lineAt:at];
    NSMutableString *s = [NSMutableString stringWithFormat:L(@"Ln %lu, Col %lu"), line + 1, at - [_code.lines startOf:line] + 1];
    if (_code.view.selectedRange.length) [s appendFormat:@"  ·  %@", [NSString stringWithFormat:L(@"Selected: %lu"), _code.view.selectedRange.length]];
    if (_code.same.count) [s appendFormat:@"  ·  %@", [NSString stringWithFormat:L(@"In the text: %lu×"), _code.same.count]];
    _place.stringValue = s;
    if (!_noteTurn) _note.stringValue = _file.cut ? [NSString stringWithFormat:L(@"Only the first %@ are shown."), MGFormatBytes(ReadLimit)] : @"";
    [_language say:_code.syntax.name ?: L(@"Plain text")];
    [_encoding say:[MGTextFile nameOf:_file.coding]];
    [_ends say:_file.mixed ? [NSString stringWithFormat:L(@"%@, mixed"), [MGTextFile nameOfEnd:_file.end]] : [MGTextFile nameOfEnd:_file.end]];
}

/// A short message beside the place. It goes away by itself.
- (void)note:(NSString *)text bad:(BOOL)bad {
    _note.stringValue = text;
    _note.textColor = bad ? [MGTheme.current colorForRole:MGRoleError] : MGTheme.current.text;
    if (bad) NSBeep();
    NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
    NSUInteger turn = ++_noteTurn;
    __weak MGEditor *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        MGEditor *e = me;
        if (!e || e->_noteTurn != turn) return;
        e->_noteTurn = 0;
        e->_note.textColor = MGTheme.current.dim;
        [e showPlace];
    });
}

- (void)chooseLanguage {
    NSMenu *m = [NSMenu new];
    [m addItem:[self item:L(@"Plain text") action:@selector(useLanguage:) tag:-1 on:!_code.syntax]];
    [m addItem:NSMenuItem.separatorItem];
    NSArray *all = [MGSyntax.all sortedArrayUsingComparator:^NSComparisonResult(MGSyntax *a, MGSyntax *b) { return [a.name localizedStandardCompare:b.name]; }];
    for (MGSyntax *s in all) [m addItem:[self item:s.name action:@selector(useLanguage:) tag:(NSInteger)[MGSyntax.all indexOfObject:s] on:s == _code.syntax]];
    [self open:m under:_language];
}
- (void)useLanguage:(NSMenuItem *)item { _code.syntax = item.tag < 0 ? nil : MGSyntax.all[(NSUInteger)item.tag]; [self showPlace]; }

- (NSMenu *)encodingMenu {
    NSMenu *m = [NSMenu new];
    void (^list)(NSString *, SEL, BOOL) = ^(NSString *title, SEL action, BOOL state) {
        [m addItem:[[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""]];
        for (MGCoding c = 0; c < MGCodings; c++) {
            NSMenuItem *item = [self item:[MGTextFile nameOf:c] action:action tag:c on:state && c == self->_file.coding];
            item.indentationLevel = 1;
            [m addItem:item];
        }
    };
    if (_code.editable) list(L(@"Save as"), @selector(useEncoding:), YES);
    if (!self.window.documentEdited) {   // reading the file again would lose the changes
        if (m.numberOfItems) [m addItem:NSMenuItem.separatorItem];
        list(L(@"Read again as"), @selector(readAs:), !_code.editable);
    }
    return m;
}
- (void)chooseEncoding { [self open:[self encodingMenu] under:_encoding]; }
- (void)useEncoding:(NSMenuItem *)item { _file.coding = item.tag; [self checkEdited]; [self showPlace]; }
- (void)readAs:(NSMenuItem *)item { [self readAgain:item.tag]; }
- (void)readAgain:(MGCoding)coding {
    NSError *error;
    MGTextFile *file = [MGTextFile read:_path limit:ReadLimit as:coding error:&error];
    if (!file) { MGShowError(self.window, error); return; }
    NSUInteger line = [_code.lines lineAt:_code.view.selectedRange.location];
    _diskDate = DiskDate(_path);
    [self show:file];
    [self.window layoutIfNeeded];
    if (line) [_code goToLine:line + 1 column:1];
    if (!_bar.hidden) [self search:NO];
}

- (void)chooseEnds {
    NSMenu *m = [NSMenu new];
    NSArray *names = @[L(@"LF: macOS, Linux"), L(@"CRLF: Windows"), L(@"CR: old Mac OS")];
    for (NSInteger i = 0; i < 3; i++) [m addItem:[self item:names[(NSUInteger)i] action:_code.editable ? @selector(useEnd:) : nil tag:i on:i == _file.end]];
    [self open:m under:_ends];
}
- (void)useEnd:(NSMenuItem *)item { _file.end = item.tag; _file.mixed = NO; [self checkEdited]; [self showPlace]; }

#pragma mark Saving

- (void)textChanged {
    [self checkEdited];
    [self showPlace];
    if (!_bar.hidden) [self search:NO]; else if (_found.count) { _found = nil; _current = NSNotFound; [_code mark:nil current:NSNotFound scope:NSMakeRange(0, 0)]; }
}
/// Back at the saved text there is nothing to save.
- (void)checkEdited {
    NSString *text = _code.text;
    self.window.documentEdited = _file.coding != _savedCoding || _file.end != _savedEnd || text.length != _saved.length || ![text isEqualToString:_saved];
    _code.peopleAreOld = self.window.documentEdited;
}

- (BOOL)write {
    NSRange unfit;
    NSData *data = [_file dataOf:_code.text unfit:&unfit];
    if (!data) {
        _code.view.selectedRange = unfit;
        [_code show:unfit];
        NSString *title = [NSString stringWithFormat:L(@"“%@” in line %lu does not exist in %@."), [_code.text substringWithRange:unfit], [_code.lines lineAt:unfit.location] + 1, [MGTextFile nameOf:_file.coding]];
        MGAsk(self.window, title, L(@"UTF-8 has all characters."), @[L(@"Save as UTF-8"), L(@"Cancel")], NO, ^(NSInteger i) {
            if (i) return;
            self->_file.coding = MGCodingUTF8;
            [self write];
        });
        return NO;
    }
    NSError *error;
    if (![MGFileOps write:data to:_path error:&error]) { MGShowError(self.window, error); return NO; }
    _diskDate = DiskDate(_path);
    _saved = [_code.text copy];
    _savedCoding = _file.coding; _savedEnd = _file.end;
    _file.mixed = NO;
    self.window.documentEdited = NO;
    [self showPlace];
    [self note:L(@"Saved") bad:NO];
    if (_people) [self askPeople];
    return YES;
}

/// Asks before anything is lost, then saves.
- (void)saveThen:(MGBlock)done {
    NSDate *now = DiskDate(_path);
    if (now && _diskDate && ![now isEqualToDate:_diskDate]) {
        MGAsk(self.window, L(@"The file was changed by another program."), L(@"Saving replaces those changes."),
              @[L(@"Save anyway"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i && [self write] && done) done(); });
    } else if (_file.mixed) {
        MGAsk(self.window, L(@"This file has different kinds of line ends."), [NSString stringWithFormat:L(@"Saving makes all of them %@."), [MGTextFile nameOfEnd:_file.end]],
              @[L(@"Save"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i && [self write] && done) done(); });
    } else if ([self write] && done) done();
}

- (void)saveDocument:(id)sender { if (_code.editable) [self saveThen:nil]; }

- (void)closeTab:(id)sender { [self.window performClose:sender]; }

- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!w.documentEdited) return YES;
    MGAsk(w, [NSString stringWithFormat:L(@"Save changes to “%@”?"), _path.lastPathComponent], nil,
          @[L(@"Save"), L(@"Don’t save"), L(@"Cancel")], NO, ^(NSInteger i) {
        if (i == 2) return;
        MGBlock close = ^{ w.documentEdited = NO; [w close]; };
        if (i == 0) [self saveThen:close]; else close();
    });
    return NO;
}

- (void)windowWillClose:(NSNotification *)n {
    [self.window saveFrameUsingName:@"text"];
    _search++;
    [windows removeObject:self];   // at once: the same file may be opened again right away
    dispatch_async(dispatch_get_main_queue(), ^{ (void)self; });   // but the window still needs us now
}

/// Another program may have written the file meanwhile. Without changes of the user the new text simply appears.
- (void)windowDidBecomeKey:(NSNotification *)n {
    NSDate *now = DiskDate(_path);
    if (now && _diskDate && ![now isEqualToDate:_diskDate] && !self.window.documentEdited) [self readAgain:-1];
}

#pragma mark Searching

- (void)makeBar {
    __weak MGEditor *me = self;
    MGTheme *theme = MGTheme.current;
    _what = MGSearchField(L(@"Find"));
    MGColorField(_what, L(@"Find"), YES);
    _what.delegate = (id)self;
    _with = MGField(@"", L(@"Replace with"), 120);
    MGColorField(_with, L(@"Replace with"), YES);
    _with.delegate = self;
    _count = MGLabel(@"", theme.dim);
    _count.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
    [_count setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    MGFlatButton *(^option)(NSString *, NSString *, NSString *) = ^(NSString *title, NSString *symbol, NSString *tip) {
        MGFlatButton *b = [MGFlatButton title:title symbol:symbol tip:tip run:nil];
        [b setButtonType:NSButtonTypePushOnPushOff];
        b.bordered = NO;
        b.block = ^{ [me search:YES]; };
        return b;
    };
    _case = option(@"Aa", nil, L(@"Match upper and lower case"));
    _words = option(@"“ab”", nil, L(@"Whole words"));
    _pattern = option(@".*", nil, L(@"Regular expression. In the new text $1 is the first group."));
    _inside = option(nil, @"text.line.first.and.arrowtriangle.forward", L(@"Only in the selected lines"));
    _inside.block = ^{ [me scopeChanged]; };
    _listed = option(nil, @"list.bullet.rectangle", L(@"All places in a list"));
    _listed.block = ^{ [me listChanged]; };
    NSStackView *find = MGRow(@[_what, _count,
        [MGFlatButton title:nil symbol:@"chevron.up" tip:Tip(@"Previous|place", @"⇧⌘G") run:^{ [me step:-1]; }], [MGFlatButton title:nil symbol:@"chevron.down" tip:Tip(@"Next|place", @"⌘G") run:^{ [me step:1]; }],
        _case, _words, _pattern, _inside, _listed, [MGFlatButton title:nil symbol:@"xmark" tip:L(@"Close") run:^{ [me hideBar]; }]]);
    find.spacing = 4;
    MGButton *one = [MGButton title:L(@"Replace") run:^{ [me replaceOne]; }], *all = [MGButton title:L(@"Replace All") run:^{ [me replaceAll]; }];
    for (MGButton *b in @[one, all]) b.controlSize = NSControlSizeSmall;
    _replaceRow = MGRow(@[_with, one, all]);
    for (NSView *v in @[_what, _with]) { [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal]; [v.widthAnchor constraintGreaterThanOrEqualToConstant:140].active = YES; }
    _replaceRow.hidden = YES;
    _bar = MGColumn(@[find, _replaceRow]);
    _bar.spacing = 6;
    _bar.edgeInsets = NSEdgeInsetsMake(4, 10, 8, 10);
    for (NSView *row in @[find, _replaceRow]) for (NSLayoutConstraint *c in _bar.constraints) if (c.firstItem == row && c.firstAttribute == NSLayoutAttributeWidth) c.constant = -20;
    _bar.hidden = YES;
}

- (void)focusFilter:(id)sender { [self showFind:sender]; }
- (void)showFind:(id)sender { [self showBar:NO]; }
- (void)showReplace:(id)sender { [self showBar:YES]; }

- (void)showBar:(BOOL)replace {
    NSRange selected = _code.view.selectedRange;
    BOOL lines = [_code.lines lineAt:selected.location] != [_code.lines lineAt:NSMaxRange(selected)];
    if (_bar.hidden) {
        _anchor = selected.location;
        if (selected.length && !lines) _what.stringValue = [_code.text substringWithRange:selected];
        else if (!_what.stringValue.length) _what.stringValue = lastSearch ?: @"";
        _inside.state = NSControlStateValueOff;
        _scope = NSMakeRange(0, 0);
        if (lines && replace) { _inside.state = NSControlStateValueOn; _scope = [_code.lines wholeLines:selected]; }   // several lines selected: that is where to replace
        _code.view.selectedRange = NSMakeRange(selected.location, 0);
    }
    _bar.hidden = NO;
    _replaceRow.hidden = !(_code.editable && (replace || !_replaceRow.hidden));
    [self.window makeFirstResponder:_what];
    [_what selectText:nil];
    [self search:YES];
}

- (void)hideBar {
    NSRange now = _current < _found.count ? _found.list[_current] : _code.view.selectedRange;
    _search++;
    _bar.hidden = _replaceRow.hidden = _list.hidden = YES;
    _listed.state = NSControlStateValueOff;
    _found = nil; _current = NSNotFound; _scope = NSMakeRange(0, 0);
    [_code mark:nil current:NSNotFound scope:_scope];
    if (NSMaxRange(now) <= _code.text.length) _code.view.selectedRange = now;
    [self.window makeFirstResponder:_code.view];
}

- (MGFindOptions)options { return (_case.state ? MGFindCase : 0) | (_words.state ? MGFindWords : 0) | (_pattern.state ? MGFindPattern : 0); }

- (void)scopeChanged {
    NSRange r = _code.view.selectedRange;
    if (_inside.state && !r.length && _current < _found.count) r = _found.list[_current];
    _scope = _inside.state ? [_code.lines wholeLines:r] : NSMakeRange(0, 0);
    [self search:YES];
}

/// Searches the whole text again. `jump` shows the first place after the one where the search began.
- (void)search:(BOOL)jump {
    NSString *what = _what.stringValue, *text = _code.text;
    NSUInteger turn = ++_search;
    if (what.length) lastSearch = what;
    if (NSMaxRange(_scope) > text.length) _scope = NSIntersectionRange(_scope, NSMakeRange(0, text.length));
    NSRange range = _scope.length ? _scope : NSMakeRange(0, text.length);
    MGFindOptions options = self.options;
    __weak MGEditor *me = self;
    __block MGRanges *found;
    __block NSError *error;
    BOOL quick = text.length < 1000000 && !(options & MGFindPattern && text.length > 100000);
    NSString *copy = quick ? text : [text copy];   // the user may go on writing while a long text is searched
    CFAbsoluteTime late = CFAbsoluteTimeGetCurrent() + 20;   // some patterns never come to an end
    MGBlock work = ^{
        NSError *e;
        found = [MGText find:what in:copy range:range options:options cancelled:quick ? nil : ^BOOL { MGEditor *s = me; return !s || s->_search != turn || CFAbsoluteTimeGetCurrent() > late; } error:&e];
        error = e;
    };
    if (quick) { work(); [self found:found error:error jump:jump]; return; }
    MGBackground(work, ^{ MGEditor *e = me; if (e && e->_search == turn) [e found:found error:error jump:jump]; });
}

- (void)found:(MGRanges *)found error:(NSError *)error jump:(BOOL)jump {
    NSUInteger at = jump ? _anchor : _current < _found.count ? _found.list[_current].location : _code.view.selectedRange.location;
    _found = found;
    _current = NSNotFound;
    if (found.count) {
        NSUInteger i = [found indexAfter:at];
        if (jump) _current = i < found.count ? i : 0;
        else if (i < found.count && found.list[i].location == at) _current = i;
    }
    [self showFound:jump];
    if (error) { _count.stringValue = L(@"Not a valid pattern"); _count.textColor = [MGTheme.current colorForRole:MGRoleError]; }
}

- (void)showFound:(BOOL)scroll {
    BOOL none = !_found.count && _what.stringValue.length;
    _count.textColor = none ? [MGTheme.current colorForRole:MGRoleError] : MGTheme.current.dim;
    _count.stringValue = none ? L(@"Not found") : !_found.count ? @"" : _current < _found.count
        ? [NSString stringWithFormat:L(@"%lu of %lu|place"), _current + 1, _found.count] : [NSString stringWithFormat:L(@"Found: %lu"), _found.count];
    [_code mark:_found current:_current scope:_scope];
    if (scroll && _current < _found.count) {
        NSRange r = _found.list[_current];
        if (self.window.firstResponder == _code.view) _code.view.selectedRange = r;
        [_code show:r];
    }
    if (!_list.hidden) [self fillList];
}

- (void)step:(NSInteger)direction {
    if (!_found.count) { if (_bar.hidden) [self showFind:nil]; else NSBeep(); return; }
    NSUInteger n = _found.count;
    if (_current < n) _current = (NSUInteger)((NSInteger)_current + direction + (NSInteger)n) % n;
    else {
        NSUInteger i = [_found indexAfter:_code.view.selectedRange.location];
        _current = direction > 0 ? i % n : (i + n - 1) % n;
    }
    _anchor = _found.list[_current].location;
    [self showFound:YES];
}
- (void)findNext:(id)sender { [self step:1]; }
- (void)findPrevious:(id)sender { [self step:-1]; }

- (void)replaceOne {
    if (!_code.editable || !_found.count) { NSBeep(); return; }
    if (_current >= _found.count) { [self step:1]; return; }
    NSRange r = _found.list[_current];
    MGRanges *one = [MGRanges new];
    [one add:r];
    NSRange whole = NSMakeRange(r.location, _code.text.length - r.location);
    NSString *rest = [MGText replace:one of:_what.stringValue with:_with.stringValue in:_code.text range:whole options:self.options];
    NSString *new = [rest substringToIndex:rest.length - (whole.length - r.length)];
    NSInteger more = (NSInteger)new.length - (NSInteger)r.length;
    if (_scope.length) _scope.length = (NSUInteger)((NSInteger)_scope.length + more);
    _anchor = r.location + new.length;
    [_code change:r to:new select:NSMakeRange(_anchor, 0) name:L(@"Replace")];
    [self search:YES];
}

- (void)replaceAll {
    if (!_code.editable || !_found.count) { NSBeep(); return; }
    NSUInteger n = _found.count, from = _found.list[0].location;
    NSRange range = NSMakeRange(from, NSMaxRange(_scope.length ? _scope : NSMakeRange(0, _code.text.length)) - from);
    NSString *new = [MGText replace:_found of:_what.stringValue with:_with.stringValue in:_code.text range:range options:self.options];
    if (_scope.length) _scope.length = (NSUInteger)((NSInteger)_scope.length + (NSInteger)new.length - (NSInteger)range.length);
    [_code change:range to:new select:NSMakeRange(from, 0) name:L(@"Replace All")];
    _current = NSNotFound;
    [self search:NO];
    [self note:[NSString stringWithFormat:L(@"Replaced: %lu"), n] bad:NO];
}

- (void)listChanged {
    _list.hidden = !_listed.state;
    if (_list.hidden) return;
    [self fillList];
    [self.window layoutIfNeeded];   // the text is lower now
    if (_current < _found.count) [_code show:_found.list[_current]];
}
/// Line and text of every place. Nobody reads more than some thousands.
- (void)fillList {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < _found.count && i < 5000; i++) {
        NSRange r = _found.list[i], line = [_code.lines rangeOf:[_code.lines lineAt:r.location]];
        NSUInteger from = MAX(line.location, r.location > 60 ? r.location - 60 : 0), to = MIN(MAX(NSMaxRange(line), r.location), r.location + 240);
        NSString *text = [[_code.text substringWithRange:NSMakeRange(from, to - from)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        [rows addObject:@[@([_code.lines lineAt:r.location] + 1).stringValue, from > line.location ? [@"… " stringByAppendingString:text] : text]];
    }
    NSTableView *table = _list.table;
    NSUInteger current = _current;
    _current = NSNotFound - 1;   // the list clears its selection meanwhile; that is no choice of the user
    if (![_list.rows isEqual:rows]) _list.rows = rows;
    if (current < rows.count && table.selectedRow != (NSInteger)current) {
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:current] byExtendingSelection:NO];
        [table scrollRowToVisible:(NSInteger)current];
    }
    _current = current;
}
- (void)picked:(NSNotification *)n {
    NSInteger row = _list.table.selectedRow;
    if (row < 0 || _current == NSNotFound - 1 || (NSUInteger)row >= _found.count || (NSUInteger)row == _current) return;
    _current = (NSUInteger)row;
    _anchor = _found.list[_current].location;
    [self showFound:YES];
}

- (void)controlTextDidChange:(NSNotification *)n { if (n.object == _what) [self search:YES]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (command == @selector(insertNewline:)) {
        if (control == _with) [self replaceOne]; else [self step:NSApp.currentEvent.modifierFlags & Shift ? -1 : 1];
        return YES;
    }
    if (command == @selector(cancelOperation:)) { [self hideBar]; return YES; }
    return NO;
}
@end
