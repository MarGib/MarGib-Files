#import "MGUpdateChoice.h"
#import "MGLocalization.h"
#import "MGUpdate.h"

@interface MGUpdateChoice : NSObject
@end

@implementation MGUpdateChoice {
    NSArray<MGUpdateOffer *> *_offers;
    MGUpdateOffer *_picked;   // by the user; until then the highest one is chosen
    NSTextField *_title, *_note;
    NSStackView *_lines, *_all;
    MGButton *_go;
    NSWindow *_sheet;
}

- (MGUpdateOffer *)choice {
    MGUpdateOffer *best = _picked;
    if (!best) for (MGUpdateOffer *o in _offers) if (o.isNewer && (!best || MGCompareVersions(o.newest.version, best.newest.version) == NSOrderedDescending)) best = o;
    return best;
}

- (NSString *)wordsFor:(MGUpdateOffer *)o {
    if (o.isNewer) return [NSString stringWithFormat:@"%@   %@", o.newest.version, o.place.name];
    if (o.newest) return [NSString stringWithFormat:@"%@   %@: %@", o.newest.version, o.place.name, L(@"not newer than yours")];
    return [NSString stringWithFormat:@"%@: %@", o.place.name, o.waiting ? @"…" : o.answered ? L(@"There is no version for this system at this address.") : L(@"no answer")];
}

- (void)show {
    MGUpdateOffer *choice = self.choice;
    BOOL waiting = NO, answered = NO, focus = [_sheet.firstResponder isKindOfClass:NSButton.class] && [(NSView *)_sheet.firstResponder isDescendantOf:_lines];
    for (MGUpdateOffer *o in _offers) { waiting |= o.waiting; answered |= o.answered; }
    _title.stringValue = choice ? L(@"Choose the version to install:") : waiting ? L(@"Looking for a new version…") : answered ? [NSString stringWithFormat:L(@"You have the newest version, %@."), @MG_VERSION]
        : L(@"New versions cannot be checked now. Try again later.");
    NSMutableArray<NSView *> *lines = [NSMutableArray array];
    for (MGUpdateOffer *o in _offers) {
        NSButton *line = [NSButton radioButtonWithTitle:[self wordsFor:o] target:self action:@selector(pick:)];
        line.tag = lines.count;
        line.enabled = o.isNewer;
        line.state = o == choice;
        line.lineBreakMode = NSLineBreakByTruncatingTail;
        line.toolTip = line.title;
        [line setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [lines addObject:line];
    }
    [_lines setViews:lines inGravity:NSStackViewGravityTop];
    if (focus && choice) [_sheet makeFirstResponder:lines[[_offers indexOfObject:choice]]];
    _go.enabled = choice != nil;
}

- (void)pick:(NSButton *)line {
    _picked = _offers[line.tag];
    [self show];
}

- (void)openOn:(NSWindow *)parent look:(BOOL)look closed:(MGBlock)closed {
    MGUpdate *update = MGUpdate.shared;
    _title = MGLabel(@" ", nil);
    _title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    _lines = MGColumn(@[]);
    _lines.spacing = 10;
    _note = MGNote([NSString stringWithFormat:L(@"You have version %@. Folders, tabs, theme and settings stay."), @MG_VERSION]);
    _all = MGColumn(@[_title, _lines, _note]);
    _all.spacing = 14;
    [_title.widthAnchor constraintEqualToAnchor:_all.widthAnchor].active = YES;
    [_note.widthAnchor constraintEqualToAnchor:_all.widthAnchor].active = YES;
    void (^leave)(MGRelease *) = ^(MGRelease *take) {   // the buttons keep this object, and the window keeps the buttons
        MGEndSheet(self->_sheet);
        NSArray *offers = self->_offers;
        self->_sheet = nil;
        self->_go.block = nil;
        if (closed) closed();
        if (take) [update install:take of:offers];
    };
    _go = [MGButton title:L(@"Update and Restart") run:^{ leave(self.choice.newest); }];
    MGButton *later = [MGButton title:L(@"Not Now") run:^{ leave(nil); }];
    _offers = update.offers;
    __weak MGUpdateChoice *me = self;
    if (look) [update checkEach:^(NSArray<MGUpdateOffer *> *offers) { MGUpdateChoice *c = me; if (!c) return; c->_offers = offers; [c show]; } then:nil];
    else [self show];
    _sheet = MGSheet(parent, @"arrow.down.app", [L(@"Check for Updates…") stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"….。 "]], _all, NSMakeSize(500, 100), @[_go, later]);
}
@end

void MGChooseUpdate(NSWindow *parent, BOOL look, MGBlock closed) { [[MGUpdateChoice new] openOn:parent look:look closed:closed]; }
