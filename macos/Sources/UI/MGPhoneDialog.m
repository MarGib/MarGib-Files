#import "MGHistory.h"
#import "MGIcons.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGPhone.h"
#import "MGVisuals.h"

/// What the window shows; follows the phone while it is open.
@interface MGPhoneView : NSStackView
@property id<MGPhotoSource> phone;
@property BOOL follows;   // takes whichever phone comes
@property (copy) NSString *folder;
@property BOOL folderChosen;
@property (copy) NSString *start;
@property MGButton *goButton;
- (NSString *)settingFor:(id<MGPhotoSource>)phone;
@property (readonly) NSSwitch *months;
@end

@implementation MGPhoneView {
    NSImageView *_icon;
    NSTextField *_name, *_state, *_path, *_cloud;
    MGProgressBar *_bar;
    NSTimer *_timer;
    BOOL _opened;
}

enum { PhoneWidth = 500 };

- (instancetype)initWithFolder:(NSString *)start {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    self.start = start;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading;
    self.spacing = 14;
    _icon = [NSImageView new];
    _name = MGLabel(@"", nil);
    _name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _state = MGNote(@" ");
    _bar = [MGProgressBar new];
    _bar.look = MGProgressActive;
    NSStackView *text = MGColumn(@[_name, _state, _bar]);
    text.spacing = 5;
    NSStackView *top = MGRow(@[_icon, text]);
    top.alignment = NSLayoutAttributeTop;
    top.spacing = 14;
    _state.preferredMaxLayoutWidth = PhoneWidth - 72;
    _path = MGLabel(@"", nil);
    __weak MGPhoneView *me = self;
    MGButton *choose = [MGButton title:L(@"Choose…") run:^{ [me choose]; }];
    _months = MGToggle(L(@"A folder for every month"), [NSUserDefaults.standardUserDefaults boolForKey:@"photosByMonth"]);
    NSView *card = MGCard(L(@"Where to"), @[@[L(@"Folder"), MGRow(@[_path, choose])], @[L(@"A folder for every month"), _months]]);
    NSTextField *note = MGNote(L(@"Photos that are already in the folder are skipped. If the cable comes loose or the phone locks itself, copying waits and goes on where it stopped."));
    _cloud = MGNote(L(@"iCloud Photos is on in this phone. Originals that are only in iCloud cannot be copied over the cable."));
    note.preferredMaxLayoutWidth = _cloud.preferredMaxLayoutWidth = PhoneWidth;
    for (NSView *v in @[top, card, note, _cloud]) {
        [self addArrangedSubview:v];
        [v.widthAnchor constraintEqualToAnchor:self.widthAnchor].active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[[self.widthAnchor constraintEqualToConstant:PhoneWidth], [_icon.widthAnchor constraintEqualToConstant:52], [_icon.heightAnchor constraintEqualToConstant:52],
        [text.heightAnchor constraintEqualToConstant:74], [text.widthAnchor constraintEqualToConstant:PhoneWidth - 66], [_bar.widthAnchor constraintEqualToAnchor:text.widthAnchor]]];
    return self;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_timer invalidate];
    _timer = nil;
    if (!self.window) { [self letGo]; return; }
    __weak MGPhoneView *me = self;
    _timer = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
        if (me.window.sheetParent) { [me update]; return; }
        [me letGo];   // closed
        [t invalidate];
    }];
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    [self update];
}

- (void)letGo {
    if (_opened) [self.phone close];
    _opened = NO;
}

- (NSString *)settingFor:(id<MGPhotoSource>)phone { return [@"photos of " stringByAppendingString:phone.name]; }

/// The folder used last time for this phone, so that the next visit only brings what is new.
- (void)update {
    if (self.follows && self.phone.state == MGPhoneAway) {
        id<MGPhotoSource> other = MGPhones.shared.phones.firstObject;
        if (other != self.phone) { [self letGo]; self.phone = other; }
    }
    if (self.phone && !_opened) { _opened = YES; [self.phone open]; }
    if (!self.folderChosen) {
        NSString *name = [self.phone.name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        self.folder = (self.phone ? [NSUserDefaults.standardUserDefaults stringForKey:[self settingFor:self.phone]] : nil) ?: [self.start stringByAppendingPathComponent:name ?: L(@"Photos from a phone")];
    }
    MGPhoneState state = self.phone ? self.phone.state : MGPhoneAway;
    NSArray<MGPhoto *> *photos = state == MGPhoneReady ? self.phone.photos : nil;
    NSString *text = MGPhoneMessage(state);
    if (state == MGPhoneAway) text = L(@"Connect the phone with a cable. iPhone: unlock it and tap “Trust”. Android: choose “Transfer photos (PTP)” in the USB message.");
    if (photos) {
        int64_t size = 0;
        for (MGPhoto *p in photos) size += p->size;
        text = photos.count ? [NSString stringWithFormat:L(@"Photos and films: %@ · %@"), MGFormatCount(photos.count), MGFormatBytes(size)] : L(@"There are no photos on this phone.");
    }
    if (![_state.stringValue isEqualToString:text]) _state.stringValue = text;
    NSString *name = self.phone.name ?: L(@"Waiting for a phone");
    if (![_name.stringValue isEqualToString:name]) {
        _name.stringValue = name;
        _icon.image = MGPhoneIcon([(id)self.phone isKindOfClass:MGPhone.class] && ((MGPhone *)self.phone).isCamera, 52);
    }
    NSString *whole = self.folder.stringByAbbreviatingWithTildeInPath;
    _path.toolTip = whole;   // the end says more than the beginning
    _path.stringValue = whole.length < 40 ? whole : [@"…" stringByAppendingPathComponent:[NSString pathWithComponents:[whole.pathComponents subarrayWithRange:NSMakeRange(whole.pathComponents.count - 2, 2)]]];
    if (_bar.hidden != (state != MGPhoneListing)) _bar.hidden = state != MGPhoneListing;
    _bar.fraction = -1;
    BOOL cloud = photos && self.phone.usesCloud;
    if (_cloud.hidden == cloud) _cloud.hidden = !cloud;
    self.goButton.enabled = photos.count > 0;
}

- (void)choose {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = panel.canCreateDirectories = YES;
    panel.canChooseFiles = NO;
    panel.directoryURL = [NSURL fileURLWithPath:[NSFileManager.defaultManager fileExistsAtPath:self.folder] ? self.folder : self.start];
    __weak MGPhoneView *me = self;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        if (answer != NSModalResponseOK) return;
        me.folder = panel.URL.path;
        me.folderChosen = YES;
        [me update];
    }];
}
@end

@implementation MGMain (Phone)

- (void)photosFromPhone:(id)sender { [self photosFrom:nil]; }

- (void)photosFrom:(id<MGPhotoSource>)phone {
    NSString *start = self.active.place.isLocalFolder ? self.active.path : [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"];
    MGPhoneView *view = [[MGPhoneView alloc] initWithFolder:start];
    view.follows = !phone;
    view.phone = phone ?: MGPhones.shared.phones.firstObject;
    __block __weak NSWindow *sheet;
    __weak MGMain *me = self;
    __weak MGPhoneView *shown = view;
    MGButton *copy = [MGButton title:L(@"Copy") run:^{
        MGPhoneView *v = shown;
        id<MGPhotoSource> source = v.phone;
        NSArray<MGPhoto *> *photos = source.photos;
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        BOOL months = v.months.state == NSControlStateValueOn;
        [d setBool:months forKey:@"photosByMonth"];
        [d setObject:v.folder forKey:[v settingFor:source]];
        [me importPhotos:photos from:source to:v.folder byMonth:months];   // holds the phone before the window lets it go
        MGEndSheet(sheet);
    }];
    view.goButton = copy;
    copy.enabled = NO;
    sheet = MGSheet(self.window, @"iphone", L(@"Photos from a phone"), view, NSMakeSize(PhoneWidth + 40, 100), @[copy, [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
}

- (void)importPhotos:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)phone to:(NSString *)folder byMonth:(BOOL)byMonth {
    [self.queue add:[MGImport photos:photos from:phone to:folder byMonth:byMonth completion:^(MGJob *job, NSArray<MGMissed *> *missed) {
        [self.history record:job.action];
        [self reloadBoth];
        if (missed.count && job.state == MGJobFailed) [self showMissed:missed from:phone to:folder byMonth:byMonth];
    }]];
}

/// Every photo that did not come, with the reason, and a way to try just these again.
- (void)showMissed:(NSArray<MGMissed *> *)missed from:(id<MGPhotoSource>)phone to:(NSString *)folder byMonth:(BOOL)byMonth {
    NSMutableString *list = [NSMutableString string];
    for (MGMissed *m in missed) [list appendFormat:@"%@ (%@)\n    %@\n", m.photo->name, MGFormatBytes(m.photo->size), m.reason];
    NSTextField *note = MGNote(L(@"Everything else has arrived. These files have not:"));
    NSScrollView *text = MGTextArea(list, NO);
    [text.heightAnchor constraintGreaterThanOrEqualToConstant:220].active = YES;
    __block __weak NSWindow *sheet;
    __weak MGMain *me = self;
    MGButton *again = [MGButton title:L(@"Try Again") run:^{
        MGEndSheet(sheet);
        [me importPhotos:[missed valueForKey:@"photo"] from:phone to:folder byMonth:byMonth];
    }];
    NSStackView *content = MGColumn(@[note, text]);
    [text.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
    sheet = MGSheet(self.window, @"exclamationmark.triangle", [NSString stringWithFormat:L(@"Not copied: %@"), MGFormatCount(missed.count)], content, NSMakeSize(520, 360),
                    @[again, [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
}
@end
