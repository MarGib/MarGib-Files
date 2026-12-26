#import "NCEditor.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import "NCTools.h"
#import "NCUI.h"

@implementation NCEditor {
    NSString *_path;
    NSScrollView *_scroll;
    NSTextView *_text;
    NSTextField *_status;
    NSStringEncoding _encoding;
    NSDate *_diskDate;
}

static NSMutableArray<NCEditor *> *windows;

+ (void)open:(NSString *)path error:(NSError **)error {
    if (!windows) windows = [NSMutableArray array];
    for (NCEditor *e in windows)
        if ([NCFileOps isSameFile:e->_path as:path]) { [e.window makeKeyAndOrderFront:nil]; return; }
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:error];
    if (!data) return;
    NSStringEncoding encoding = NSUTF8StringEncoding;
    NSString *text = data.length ? [NCTools textFromData:data encoding:&encoding] : @"";
    if (!text || [text rangeOfString:@"\0"].location != NSNotFound) {
        if (error) *error = NCError(L(@"This is not a text file.", @"To nie jest plik tekstowy."));
        return;
    }
    NCEditor *e = [[self alloc] initWithPath:path text:text encoding:encoding];
    [windows addObject:e];
    [e.window makeKeyAndOrderFront:nil];
}

+ (BOOL)allSaved {
    for (NCEditor *e in windows)
        if (e.window.documentEdited) { [e.window makeKeyAndOrderFront:nil]; [e.window performClose:nil]; return NO; }
    return YES;
}

static NSDate *DiskDate(NSString *path) { return [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate; }

- (instancetype)initWithPath:(NSString *)path text:(NSString *)text encoding:(NSStringEncoding)encoding {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 820, 600)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    _path = [path copy];
    _encoding = encoding;
    _diskDate = DiskDate(path);
    w.delegate = self;
    w.representedFilename = path;
    w.title = path.lastPathComponent;
    w.backgroundColor = NCTheme.current.chrome;
    _scroll = NCTextArea(text, YES);
    _text = _scroll.documentView;
    _text.delegate = self;
    _status = NCLabel(@"", NCTheme.current.dim);
    __weak NCEditor *me = self;
    NCButton *wrap = [NCButton title:L(@"Wrap lines", @"Zawijaj wiersze") run:nil];
    [wrap setButtonType:NSButtonTypeSwitch];
    wrap.state = NSControlStateValueOn;
    __weak NCButton *weakWrap = wrap;
    wrap.block = ^{ [me wrap:weakWrap.state]; };
    NSStackView *bar = NCRow(@[_status, NCSpacer(), wrap,
        [NCButton title:L(@"Find", @"Szukaj") run:^{ [me find]; }], [NCButton title:L(@"Save", @"Zapisz") run:^{ [me saveDocument:nil]; }]]);
    bar.edgeInsets = NSEdgeInsetsMake(0, 12, 8, 12);
    NSStackView *all = NCColumn(@[_scroll, bar]);
    w.contentView = all;
    [w center];
    [w makeFirstResponder:_text];
    _text.selectedRange = NSMakeRange(0, 0);
    [self showPosition];
    return self;
}

- (void)find {
    NSMenuItem *item = [NSMenuItem new];
    item.tag = NSTextFinderActionShowFindInterface;
    [_text performTextFinderAction:item];
}

- (void)wrap:(BOOL)on {
    _scroll.hasHorizontalScroller = !on;
    _text.horizontallyResizable = !on;
    _text.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _text.autoresizingMask = on ? NSViewWidthSizable : NSViewNotSizable;
    _text.textContainer.widthTracksTextView = on;
    _text.textContainer.containerSize = NSMakeSize(on ? _scroll.contentSize.width : CGFLOAT_MAX, CGFLOAT_MAX);
    if (on) [_text setFrameSize:NSMakeSize(_scroll.contentSize.width, _text.frame.size.height)];
}

- (void)showPosition {
    NSString *s = _text.string;
    NSUInteger at = MIN(_text.selectedRange.location, s.length), line = 1, start = 0;
    for (NSUInteger i = 0; i < at;) {
        NSRange r = [s rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange(i, at - i)];
        if (r.location == NSNotFound) break;
        line++;
        start = i = NSMaxRange(r);
    }
    _status.stringValue = [NSString stringWithFormat:L(@"Ln %lu, Col %lu · %@", @"Wiersz %lu, kol. %lu · %@"), line, at - start + 1,
                           [NSString localizedNameOfStringEncoding:_encoding]];
}

- (void)textViewDidChangeSelection:(NSNotification *)n { [self showPosition]; }
- (void)textDidChange:(NSNotification *)n { self.window.documentEdited = YES; }
- (void)focusFilter:(id)sender { [self find]; }

- (BOOL)write {
    NSData *data = [_text.string dataUsingEncoding:_encoding];
    if (!data) {   // a character the old encoding does not have
        _encoding = NSUTF8StringEncoding;
        data = [_text.string dataUsingEncoding:_encoding];
    }
    // Written in place, so that permissions, tags and hard links of the file survive.
    NSError *error;
    if (![data writeToFile:_path options:0 error:&error]) { NCShowError(self.window, error); return NO; }
    _diskDate = DiskDate(_path);
    self.window.documentEdited = NO;
    [self showPosition];
    return YES;
}

- (void)saveDocument:(id)sender {
    NSDate *now = DiskDate(_path);
    if (!now || !_diskDate || [now isEqualToDate:_diskDate]) { [self write]; return; }
    NCAsk(self.window, L(@"The file was changed by another program.", @"Plik zmienił inny program."), L(@"Saving replaces those changes.", @"Zapis zastąpi tamte zmiany."),
          @[L(@"Save anyway", @"Zapisz mimo to"), L(@"Cancel", @"Anuluj")], YES, ^(NSInteger i) { if (!i) [self write]; });
}

- (void)closeTab:(id)sender { [self.window performClose:sender]; }

- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!w.documentEdited) return YES;
    NCAsk(w, [NSString stringWithFormat:L(@"Save changes to “%@”?", @"Zapisać zmiany w „%@”?"), _path.lastPathComponent], nil,
          @[L(@"Save", @"Zapisz"), L(@"Don’t save", @"Nie zapisuj"), L(@"Cancel", @"Anuluj")], NO, ^(NSInteger i) {
        if (i == 2 || (i == 0 && ![self write])) return;
        w.documentEdited = NO;
        [w close];
    });
    return NO;
}

- (void)windowWillClose:(NSNotification *)n { dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; }); }
@end
