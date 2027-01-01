#import "MGLogWindow.h"
#import "MGLocalization.h"
#import "MGLog.h"
#import "MGRead.h"
#import "MGTheme.h"
#import "MGUI.h"

@implementation MGLogWindow {
    NSTextView *_view;
    NSButton *_hides;
    MGButton *_copy, *_save, *_remove;
    NSString *_log;      // nil: nothing is known
    NSString *_header;
}
static MGLogWindow *shown;

+ (void)open {
    NSRect at = shown.window.frame;
    [shown close];
    shown = [self new];
    if (at.size.width) [shown.window setFrame:at display:NO];
    [shown.window makeKeyAndOrderFront:nil];
}

- (instancetype)init {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 820, 520)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    MGTheme *theme = MGTheme.current;
    w.title = L(@"Problem Log");
    w.delegate = self;
    w.appearance = theme.appearance;
    w.backgroundColor = theme.chrome;
    w.titlebarAppearsTransparent = YES;
    w.tabbingMode = NSWindowTabbingModeDisallowed;
    __weak MGLogWindow *me = self;
    NSScrollView *text = MGTextArea(@"", NO);
    _view = text.documentView;
    _view.accessibilityLabel = w.title;
    [text.heightAnchor constraintGreaterThanOrEqualToConstant:160].active = YES;
    NSButton *records = MGCheckbox(L(@"Record problems"), [NSUserDefaults.standardUserDefaults boolForKey:@"problemLog"]);
    records.target = self;
    records.action = @selector(record:);
    _hides = MGCheckbox(L(@"Hide names"), NO);
    _hides.target = self;
    _hides.action = @selector(fill);
    _remove = [MGButton title:L(@"Delete Log") run:^{ [me remove]; }];
    _copy = [MGButton title:L(@"Copy") run:^{ [me copyAll]; }];
    _save = [MGButton title:L(@"Save As…") run:^{ [me save]; }];
    NSStackView *ticks = MGRow(@[records, _hides, MGSpacer()]), *buttons = MGRow(@[_remove, MGSpacer(), _copy, _save]);
    ticks.spacing = 18;
    NSStackView *all = MGColumn(@[MGNote(L(@"It stays on this computer. It holds names of files and error messages, never passwords or the contents of files.")), text, ticks, buttons]);
    all.edgeInsets = NSEdgeInsetsMake(12, 16, 16, 16);
    for (NSView *v in all.arrangedSubviews) [v.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-32].active = YES;
    w.contentView = all;
    w.contentMinSize = NSMakeSize(MAX(560, buttons.fittingSize.width + 32), 340);
    [w setContentSize:NSMakeSize(820, 520)];
    [w center];
    w.initialFirstResponder = _view;
    NSScreen *screen = NSScreen.mainScreen;
    NSRect all_ = [screen convertRectToBacking:screen.frame];
    _header = [NSString stringWithFormat:@"Language: %@; theme: %@; screens: %lu (%.0fx%.0f, %.0f%%)", MGLanguage.current, theme.name, NSScreen.screens.count, all_.size.width, all_.size.height, screen.backingScaleFactor * 100];
    [self read];
    return self;
}

- (void)windowWillClose:(NSNotification *)n { if (shown == self) shown = nil; }
- (void)cancelOperation:(id)sender { [self.window performClose:nil]; }

- (void)read {
    __block NSString *log, *header;
    NSString *look = _header;
    MGBackground(^{ log = MGLog.text; header = [MGLog headerWith:look]; }, ^{ self->_log = log ? [header stringByAppendingString:log] : nil; [self fill]; });
}

/// What is seen is exactly what is copied and saved.
- (void)fill {
    NSString *all = _log;
    BOOL hides = _hides.state;
    __block NSString *text = all;
    MGBackground(^{ if (hides && all) text = [MGLog hidden:all]; }, ^{
        if (all != self->_log || hides != (BOOL)self->_hides.state) return;
        self->_view.string = text ?: L(@"No problems have been recorded.");
        self->_copy.enabled = self->_save.enabled = self->_remove.enabled = text != nil;
        [self->_view scrollToEndOfDocument:nil];
    });
}

- (void)record:(NSButton *)sender {
    BOOL on = sender.state;
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"problemLog"];
    if (!on) { [MGLog end]; return; }
    [MGLog start];
    [MGLog lookBack:nil];
}

- (void)remove { MGBackground(^{ [MGLog remove]; }, ^{ [self read]; }); }
- (void)copyAll { MGCopyText(_view.string); }

- (void)save {
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy-MM-dd-HHmm";
    panel.nameFieldStringValue = [NSString stringWithFormat:@"MarGib-Files-log-%@.txt", [f stringFromDate:NSDate.date]];
    panel.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *text = _view.string;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        NSURL *to = panel.URL;
        if (answer != NSModalResponseOK || !to) return;
        __block NSError *error;
        MGBackground(^{ NSError *e; if (![text writeToURL:to atomically:YES encoding:NSUTF8StringEncoding error:&e]) error = e; }, ^{ if (error) MGShowError(self.window, error); });
    }];
}
@end

@implementation MGMain (Log)
- (void)problemLog:(id)sender { [MGLogWindow open]; }

- (void)watchProblems {
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"problemLog"]) return;
    [MGLog start];
    // macOS needs a moment for its own report, and the first picture should not wait for this.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [MGLog lookBack:^{ [self toast:L(@"MarGib Files closed unexpectedly the last time. What is known is in the Help menu, “Problem Log”.") symbol:@"exclamationmark.triangle" color:MGTheme.current.accent busy:NO];
            // The eyes come to the window a while after the start.
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideToast) object:nil];
            [self performSelector:@selector(hideToast) withObject:nil afterDelay:10];
        }];
    });
}
@end

@implementation MGApplication
- (void)reportException:(NSException *)exception { [MGLog exception:exception]; [super reportException:exception]; }
- (void)sendEvent:(NSEvent *)e { if (e.type != NSEventTypeKeyDown || ![MGRead holds:e]) [super sendEvent:e]; }
@end
