#import "NCHistory.h"
#import "NCIcons.h"
#import "NCLocalization.h"
#import "NCMain.h"
#import "NCPhone.h"
#import "NCVisuals.h"

/// What the window shows; follows the phone while it is open.
@interface NCPhoneView : NSStackView
@property id<NCPhotoSource> phone;
@property BOOL follows;   // takes whichever phone comes
@property (copy) NSString *folder;
@property BOOL folderChosen;
@property (copy) NSString *start;
@property NCButton *goButton;
- (NSString *)settingFor:(id<NCPhotoSource>)phone;
@property (readonly) NSSwitch *months;
@end

@implementation NCPhoneView {
    NSImageView *_icon;
    NSTextField *_name, *_state, *_path, *_cloud;
    NCProgressBar *_bar;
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
    _name = NCLabel(@"", nil);
    _name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _state = NCNote(@" ");
    _bar = [NCProgressBar new];
    _bar.look = NCProgressActive;
    NSStackView *text = NCColumn(@[_name, _state, _bar]);
    text.spacing = 5;
    NSStackView *top = NCRow(@[_icon, text]);
    top.alignment = NSLayoutAttributeTop;
    top.spacing = 14;
    _state.preferredMaxLayoutWidth = PhoneWidth - 72;
    _path = NCLabel(@"", nil);
    __weak NCPhoneView *me = self;
    NCButton *choose = [NCButton title:L(@"Choose…") run:^{ [me choose]; }];
    _months = NCToggle(L(@"A folder for every month"), [NSUserDefaults.standardUserDefaults boolForKey:@"photosByMonth"]);
    NSView *card = NCCard(L(@"Where to"), @[@[L(@"Folder"), NCRow(@[_path, choose])], @[L(@"A folder for every month"), _months]]);
    NSTextField *note = NCNote(L(@"Photos that are already in the folder are skipped. If the cable comes loose or the phone locks itself, copying waits and goes on where it stopped."));
    _cloud = NCNote(L(@"iCloud Photos is on in this phone. Originals that are only in iCloud cannot be copied over the cable."));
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
    __weak NCPhoneView *me = self;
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

- (NSString *)settingFor:(id<NCPhotoSource>)phone { return [@"photos of " stringByAppendingString:phone.name]; }

/// The folder used last time for this phone, so that the next visit only brings what is new.
- (void)update {
    if (self.follows && self.phone.state == NCPhoneAway) {
        id<NCPhotoSource> other = NCPhones.shared.phones.firstObject;
        if (other != self.phone) { [self letGo]; self.phone = other; }
    }
    if (self.phone && !_opened) { _opened = YES; [self.phone open]; }
    if (!self.folderChosen) {
        NSString *name = [self.phone.name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        self.folder = (self.phone ? [NSUserDefaults.standardUserDefaults stringForKey:[self settingFor:self.phone]] : nil) ?: [self.start stringByAppendingPathComponent:name ?: L(@"Photos from a phone")];
    }
    NCPhoneState state = self.phone ? self.phone.state : NCPhoneAway;
    NSArray<NCPhoto *> *photos = state == NCPhoneReady ? self.phone.photos : nil;
    NSString *text = NCPhoneMessage(state);
    if (state == NCPhoneAway) text = L(@"Connect the phone with a cable. iPhone: unlock it and tap “Trust”. Android: choose “Transfer photos (PTP)” in the USB message.");
    if (photos) {
        int64_t size = 0;
        for (NCPhoto *p in photos) size += p->size;
        text = photos.count ? [NSString stringWithFormat:L(@"Photos and films: %@ · %@"), NCFormatCount(photos.count), NCFormatBytes(size)] : L(@"There are no photos on this phone.");
    }
    if (![_state.stringValue isEqualToString:text]) _state.stringValue = text;
    NSString *name = self.phone.name ?: L(@"Waiting for a phone");
    if (![_name.stringValue isEqualToString:name]) {
        _name.stringValue = name;
        _icon.image = NCPhoneIcon([(id)self.phone isKindOfClass:NCPhone.class] && ((NCPhone *)self.phone).isCamera, 52);
    }
    NSString *whole = self.folder.stringByAbbreviatingWithTildeInPath;
    _path.toolTip = whole;   // the end says more than the beginning
    _path.stringValue = whole.length < 40 ? whole : [@"…" stringByAppendingPathComponent:[NSString pathWithComponents:[whole.pathComponents subarrayWithRange:NSMakeRange(whole.pathComponents.count - 2, 2)]]];
    if (_bar.hidden != (state != NCPhoneListing)) _bar.hidden = state != NCPhoneListing;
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
    __weak NCPhoneView *me = self;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        if (answer != NSModalResponseOK) return;
        me.folder = panel.URL.path;
        me.folderChosen = YES;
        [me update];
    }];
}
@end

@implementation NCMain (Phone)

- (void)photosFromPhone:(id)sender { [self photosFrom:nil]; }

- (void)photosFrom:(id<NCPhotoSource>)phone {
    NSString *start = self.active.place.isLocalFolder ? self.active.path : [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"];
    NCPhoneView *view = [[NCPhoneView alloc] initWithFolder:start];
    view.follows = !phone;
    view.phone = phone ?: NCPhones.shared.phones.firstObject;
    __block __weak NSWindow *sheet;
    __weak NCMain *me = self;
    __weak NCPhoneView *shown = view;
    NCButton *copy = [NCButton title:L(@"Copy") run:^{
        NCPhoneView *v = shown;
        id<NCPhotoSource> source = v.phone;
        NSArray<NCPhoto *> *photos = source.photos;
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        BOOL months = v.months.state == NSControlStateValueOn;
        [d setBool:months forKey:@"photosByMonth"];
        [d setObject:v.folder forKey:[v settingFor:source]];
        [me importPhotos:photos from:source to:v.folder byMonth:months];   // holds the phone before the window lets it go
        NCEndSheet(sheet);
    }];
    view.goButton = copy;
    copy.enabled = NO;
    sheet = NCSheet(self.window, @"iphone", L(@"Photos from a phone"), view, NSMakeSize(PhoneWidth + 40, 100), @[copy, [NCButton title:L(@"Close") run:^{ NCEndSheet(sheet); }]]);
}

- (void)importPhotos:(NSArray<NCPhoto *> *)photos from:(id<NCPhotoSource>)phone to:(NSString *)folder byMonth:(BOOL)byMonth {
    [self.queue add:[NCImport photos:photos from:phone to:folder byMonth:byMonth completion:^(NCJob *job, NSArray<NCMissed *> *missed) {
        [self.history record:job.action];
        [self reloadBoth];
        if (missed.count && job.state == NCJobFailed) [self showMissed:missed from:phone to:folder byMonth:byMonth];
    }]];
}

/// Every photo that did not come, with the reason, and a way to try just these again.
- (void)showMissed:(NSArray<NCMissed *> *)missed from:(id<NCPhotoSource>)phone to:(NSString *)folder byMonth:(BOOL)byMonth {
    NSMutableString *list = [NSMutableString string];
    for (NCMissed *m in missed) [list appendFormat:@"%@ (%@)\n    %@\n", m.photo->name, NCFormatBytes(m.photo->size), m.reason];
    NSTextField *note = NCNote(L(@"Everything else has arrived. These files have not:"));
    NSScrollView *text = NCTextArea(list, NO);
    [text.heightAnchor constraintGreaterThanOrEqualToConstant:220].active = YES;
    __block __weak NSWindow *sheet;
    __weak NCMain *me = self;
    NCButton *again = [NCButton title:L(@"Try Again") run:^{
        NCEndSheet(sheet);
        [me importPhotos:[missed valueForKey:@"photo"] from:phone to:folder byMonth:byMonth];
    }];
    NSStackView *content = NCColumn(@[note, text]);
    [text.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
    sheet = NCSheet(self.window, @"exclamationmark.triangle", [NSString stringWithFormat:L(@"Not copied: %@"), NCFormatCount(missed.count)], content, NSMakeSize(520, 360),
                    @[again, [NCButton title:L(@"Close") run:^{ NCEndSheet(sheet); }]]);
}
@end
