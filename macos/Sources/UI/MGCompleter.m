#import "MGCompleter.h"
#import "MGArchiveSpace.h"
#import "MGGoTo.h"
#import "MGLocalization.h"
#import "MGServerSpace.h"
#import <dirent.h>
#import <sys/stat.h>

enum { MostRows = 9 };

@interface MGCompleter () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation MGCompleter {
    __weak NSTextField *_field;
    NSString *_read, *_reading;      // the folder whose names are here, and the one that is asked
    NSArray<NSString *> *_folders;
    NSString *_before, *_typed;      // the way to the names in the list, and what stood behind it
    NSInteger _chosen;
    NSUInteger _turn;
    BOOL _left, _pressed;            // Esc has closed the list; Tab waits for the folder
    NSPanel *_list;
    NSTableView *_table;
    NSProgressIndicator *_wheel;
}

- (instancetype)initWithField:(NSTextField *)field {
    if ((self = [super init])) { _field = field; _chosen = -1; }
    return self;
}
- (void)dealloc { [_list orderOut:nil]; }
- (NSWindow *)list { return _list.visible ? _list : nil; }

+ (BOOL)isPath:(NSString *)text { return [text hasPrefix:@"/"] || [text hasPrefix:@"~"] || [text containsString:@"://"]; }

+ (NSString *)pathOf:(NSString *)text from:(NSString *)base {
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) return base;
    if ([text containsString:@"://"]) return [MGServerSpace pathOfAddress:text];
    MGServerSpace *server = base ? [MGServerSpace at:base] : nil;
    // On a server a path is one of the server.
    if (server && [text hasPrefix:@"/"]) return [server outside:text.stringByStandardizingPath];
    if (![self isPath:text]) {
        if (!base) return nil;
        for (NSString *part in text.pathComponents) {
            if ([part isEqualToString:@"."] || [part isEqualToString:@"/"]) continue;
            if ([part isEqualToString:@".."]) base = [MGSpaces of:base] ? [[MGSpaces of:base] above:base] ?: base : base.stringByDeletingLastPathComponent;
            else base = [base stringByAppendingPathComponent:part];
        }
        return base;
    }
    NSString *path = text.stringByExpandingTildeInPath.stringByStandardizingPath;
    return [MGSpaces of:path] ? path : [MGArchiveSpace fromPlain:path] ?: path;
}

#pragma mark Reading

static NSArray<NSString *> *FoldersIn(NSString *path) {
    NSMutableArray *names = [NSMutableArray array];
    id<MGSpace> space = [MGSpaces of:path];
    if (space) {
        MGServerSpace *server = [MGServerSpace at:path];
        if (server && !server.server.isConnected) return names;
        for (MGItem *it in [space list:path flat:NO cancelled:nil error:nil]) if (it->isFolder && !it->isParent) [names addObject:it->name];
        return names;
    }
    DIR *dir = opendir(path.fileSystemRepresentation);
    if (!dir) return names;
    for (struct dirent *e; (e = readdir(dir));) {
        if (e->d_name[0] == '.' && (!e->d_name[1] || (e->d_name[1] == '.' && !e->d_name[2]))) continue;
        BOOL folder = e->d_type == DT_DIR;
        struct stat st;
        if (e->d_type == DT_LNK || e->d_type == DT_UNKNOWN) folder = !fstatat(dirfd(dir), e->d_name, &st, 0) && S_ISDIR(st.st_mode);
        NSString *name = folder ? @(e->d_name) : nil;
        if (name) [names addObject:name];
    }
    closedir(dir);
    return names;
}

/// The way to the last part, with its slash, and that part.
static void Split(NSString *text, NSString **way, NSString **part) {
    NSRange slash = [text rangeOfString:@"/" options:NSBackwardsSearch];
    *way = slash.length ? [text substringToIndex:NSMaxRange(slash)] : @"";
    *part = slash.length ? [text substringFromIndex:NSMaxRange(slash)] : text;
}

- (NSString *)folderOf:(NSString *)way {
    NSString *base = self.base ? self.base() : nil;
    return way.length ? [MGCompleter pathOf:way from:base] : base;
}

/// Reads the folder in the background; what was asked before does not matter any more.
- (void)read:(NSString *)folder {
    if ([_reading isEqualToString:folder]) return;
    _reading = folder;
    NSUInteger turn = ++_turn;
    __block NSArray<NSString *> *names;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (turn == self->_turn && self->_reading) [self wait:YES]; });
    MGBackground(^{ names = FoldersIn(folder); }, ^{
        if (turn != self->_turn) return;
        [self wait:NO];
        self->_reading = nil;
        self->_read = folder;
        self->_folders = names;
        BOOL pressed = self->_pressed;
        self->_pressed = NO;
        if (pressed) { if (![self complete]) [self->_field.window selectKeyViewFollowingView:self->_field]; }
        else if (self.listed) [self refine];
    });
}

- (void)wait:(BOOL)on {
    if (!on) { [_wheel removeFromSuperview]; _wheel = nil; return; }
    NSTextField *f = _field;
    if (_wheel || !f) return;
    _wheel = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(NSWidth(f.bounds) - 20, (NSHeight(f.bounds) - 14) / 2, 14, 14)];
    _wheel.style = NSProgressIndicatorStyleSpinning;
    _wheel.controlSize = NSControlSizeSmall;
    _wheel.autoresizingMask = NSViewMinXMargin;
    _wheel.accessibilityLabel = L(@"Reading the folder…");
    [f addSubview:_wheel];
    [_wheel startAnimation:nil];
}

#pragma mark Keys

- (void)write:(NSString *)text {
    _field.stringValue = text;
    _field.currentEditor.selectedRange = NSMakeRange(text.length, 0);
    if (self.changed) self.changed();
}

- (void)typed {
    self.waits = NO;
    _left = _pressed = NO;
    _chosen = -1;
    _before = nil;
    if (!self.listed && !_list.visible) return;
    [self refine];
}

/// The list for the text as it is now.
- (void)refine {
    NSString *text = _field.stringValue, *way, *part;
    Split(text, &way, &part);
    if (!text.length || (![MGCompleter isPath:text] && !self.base)) { [self show:@[]]; return; }
    NSString *folder = [self folderOf:way];
    if (!folder || [text isEqualToString:@"~"]) { [self show:@[]]; return; }
    if (![folder isEqualToString:_read]) { [self read:folder]; return; }
    NSArray<NSString *> *fit;
    [MGGoTo complete:part folders:_folders fit:&fit];
    _before = way;
    _typed = part;
    [self show:fit];
}

/// NO when there is nothing to complete, because the path is whole.
- (BOOL)complete {
    NSString *text = _field.stringValue, *way, *part;
    Split(text, &way, &part);
    if ([text isEqualToString:@"~"]) { [self write:@"~/"]; return YES; }
    NSArray<NSString *> *fit;
    NSString *full = [MGGoTo complete:part folders:_folders fit:&fit];
    if (!fit.count) { [self show:@[]]; return part.length > 0; }
    _before = way;
    _chosen = -1;
    if (fit.count == 1) {
        [self write:[NSString stringWithFormat:@"%@%@/", way, full]];
        [self show:@[]];
        if (self.listed) [self refine];
        return YES;
    }
    _typed = full;
    if (![full isEqualToString:part]) [self write:[way stringByAppendingString:full]];
    [self show:fit];
    return YES;
}

- (void)choose:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_names.count) return;
    _chosen = row;
    [self write:[_before stringByAppendingString:_names[row]]];
    [self mark];
}

- (void)step:(NSInteger)step {
    NSInteger n = _names.count;
    [self choose:_chosen < 0 ? (step > 0 ? 0 : n - 1) : (_chosen + step + n) % n];
}

- (BOOL)command:(SEL)command {
    BOOL open = self.listed ? _names.count > 0 && _before : _list.visible;
    if (command == @selector(cancelOperation:)) {
        _pressed = NO;
        if (self.listed || !open) return NO;
        [self close];
        return _left = YES;
    }
    if (open && command == @selector(moveDown:)) { [self step:1]; return YES; }
    if (open && command == @selector(moveUp:)) { [self step:-1]; return YES; }
    if (command == @selector(insertBacktab:)) { if (!open) return NO; [self step:-1]; return YES; }
    if (command != @selector(insertTab:)) return NO;
    NSString *text = _field.stringValue, *way, *part;
    if (!text.length || self.waits || _left || (![MGCompleter isPath:text] && !self.base)) return NO;
    if (open && _names.count > 1 && (_chosen >= 0 || (_typed && [text isEqualToString:[_before stringByAppendingString:_typed]] && (!self.listed || [[MGGoTo complete:_typed folders:_folders fit:NULL] isEqualToString:_typed])))) { [self step:1]; return YES; }
    Split(text, &way, &part);
    NSString *folder = [self folderOf:way];
    if (!folder) return YES;
    if ([folder isEqualToString:_read]) return [self complete];
    _pressed = YES;
    [self read:folder];
    return YES;
}

#pragma mark List

- (void)show:(NSArray<NSString *> *)names {
    _names = names;
    if (self.listed) { self.listed(names, _chosen); return; }
    [_table reloadData];   // at once: a window that is laid out, or on its way out, still asks for the rows that it had
    NSTextField *f = _field;
    if (!names.count || !f.window) { [_list.parentWindow removeChildWindow:_list]; [_list orderOut:nil]; return; }
    MGTheme *theme = MGTheme.current;
    if (!_list) {
        _list = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:YES];
        _list.releasedWhenClosed = NO;
        _list.hasShadow = YES;
        _list.opaque = NO;
        _list.backgroundColor = NSColor.clearColor;
        _table = [NSTableView new];
        [_table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"name"]];
        _table.headerView = nil;
        _table.rowHeight = 22;
        _table.intercellSpacing = NSZeroSize;
        _table.style = NSTableViewStyleFullWidth;
        _table.refusesFirstResponder = YES;
        _table.dataSource = self;
        _table.delegate = self;
        _table.target = self;
        _table.action = @selector(clicked:);
        _table.accessibilityLabel = L(@"Folders");
        NSScrollView *scroll = [NSScrollView new];
        scroll.documentView = _table;
        scroll.hasVerticalScroller = YES;
        scroll.wantsLayer = YES;
        scroll.layer.cornerRadius = 8;
        scroll.layer.borderWidth = 1;
        _list.contentView = scroll;
    }
    _list.appearance = theme.appearance;
    _table.backgroundColor = theme.surface ?: NSColor.controlBackgroundColor;
    [theme.appearance ?: NSApp.effectiveAppearance performAsCurrentDrawingAppearance:^{ self->_list.contentView.layer.borderColor = theme.border.CGColor; }];
    CGFloat high = MIN(MostRows, names.count) * _table.rowHeight + 2;
    NSRect under = [f.window convertRectToScreen:[f convertRect:f.bounds toView:nil]];
    [_list setFrame:NSMakeRect(NSMinX(under), NSMinY(under) - high - 3, MAX(220, NSWidth(under)), high) display:YES];
    _table.tableColumns[0].width = NSWidth(_list.frame) - 4;
    [self mark];
    if (!_list.visible) [f.window addChildWindow:_list ordered:NSWindowAbove];
}

- (void)mark {
    if (self.listed) { self.listed(_names, _chosen); return; }
    if (_chosen < 0) [_table deselectAll:nil];
    else { [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:_chosen] byExtendingSelection:NO]; [_table scrollRowToVisible:_chosen]; }
}
- (void)close { ++_turn; _reading = nil; _pressed = NO; [self wait:NO]; if (!self.listed) [self show:@[]]; }
- (void)clicked:(id)sender { [self choose:_table.clickedRow]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _names.count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    NSTextField *name = [t makeViewWithIdentifier:@"name" owner:nil] ?: MGLabel(@"", nil);
    name.identifier = @"name";
    name.stringValue = name.toolTip = _names[row];
    return name;
}
@end
