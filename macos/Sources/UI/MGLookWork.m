// Names, Trash and the other panel, from the window for looking. Everything goes into the history of the program and can be taken back.
#import "MGFileOps.h"
#import "MGCopyTo.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import "MGLook.h"
#import "MGMain.h"
#import "MGServerSpace.h"
#import "MGTransfer.h"
#import <objc/runtime.h>

/// What was done in this window: only that is taken back here. And where files stood that are gone.
@interface MGLookPast : NSObject
@property NSHashTable<MGAction *> *own;
@property NSMutableDictionary<NSString *, NSNumber *> *places;
@property NSArray<NSString *> *companions;
@property NSUInteger ticket;
@property BOOL saving;
@property BOOL takesBack;
@end
@implementation MGLookPast
- (instancetype)init {
    if ((self = [super init])) { _own = [NSHashTable weakObjectsHashTable]; _places = [NSMutableDictionary dictionary]; }
    return self;
}
@end

/// The name that was given last, for the next number.
static NSString *lastName;

@implementation MGLook (Work)

- (MGLookPast *)past {
    static char key;
    MGLookPast *past = objc_getAssociatedObject(self, &key);
    if (!past) objc_setAssociatedObject(self, &key, past = [MGLookPast new], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return past;
}

#pragma mark Names

- (BOOL)canName {
    MGItem *it = self.list.current.item;
    if (!it || self.list.current.gone || !MGLook.app) return NO;
    return !it->isRemote || ([MGServerSpace at:it.path] && ![[MGServerSpace at:it.path] refuses:MGNeedWrite]);
}

- (void)startNaming {
    if (!self.canName || self.bar.naming) { if (!self.canName) NSBeep(); return; }
    MGItem *it = self.list.current.item;
    MGLookPast *past = self.past;
    MGLookNaming *naming = [MGLookNaming new];
    __weak MGLook *me = self;
    BOOL next = self.list.index + 1 < self.list.files.count;
    past.companions = nil;
    past.saving = NO;
    NSUInteger ticket = ++past.ticket;
    [naming name:it->name companions:nil hasNext:next];
    naming.changed = ^{ [me checkName]; };
    naming.cancelled = ^{ [me endNaming]; };
    naming.saved = ^(NSInteger by) { [me saveThen:by]; };
    naming.field.identifier = it->name;
    self.bar.naming = naming;
    [self showNaming];
    [self suggest];
    if (it->isRemote) return;
    NSString *path = it.path;
    __block NSArray *found;
    MGBackground(^{ found = [MGCompanions of:path]; }, ^{
        MGLook *s = me;
        if (s.past.ticket != ticket || s.bar.naming != naming || !found.count) return;
        s.past.companions = found;
        NSString *typed = naming.field.stringValue;
        NSRange marked = naming.field.currentEditor.selectedRange;
        [naming name:it->name companions:found hasNext:next];
        // What was typed meanwhile stays.
        if (![typed isEqualToString:naming.field.stringValue]) naming.field.stringValue = typed;
        if (naming.field.currentEditor) naming.field.currentEditor.selectedRange = marked;
        [s showNaming];
    });
}
- (void)showNaming {
    MGLookNaming *naming = self.bar.naming;
    self.window.contentView.needsLayout = YES;
    [self.window.contentView layoutSubtreeIfNeeded];
    if (naming.field.currentEditor) return;
    [self.window makeFirstResponder:naming.field];
    [naming.field.currentEditor selectAll:nil];
}

- (void)endNaming {
    self.past.ticket++;
    self.past.saving = NO;
    self.bar.naming = nil;
    self.window.contentView.needsLayout = YES;
    [self.window makeFirstResponder:self.picture];
}

/// The reason stands below the name while it is typed, not only after Return.
- (void)checkName {
    MGLookNaming *naming = self.bar.naming;
    MGItem *it = self.list.current.item;
    NSString *name = naming.value;
    NSUInteger ticket = ++self.past.ticket;
    NSError *error = name.length ? [MGFileOps validateName:name] : nil;
    if (error || !name.length || [name isEqualToString:it->name] || it->isRemote) { [naming say:error.localizedDescription instead:nil]; return; }
    NSString *old = it.path, *folder = it->directory;
    __block NSString *instead;
    MGBackground(^{
        NSString *path = [folder stringByAppendingPathComponent:name];
        if ([MGFileOps exists:path] && ![MGFileOps isSameFile:path as:old]) instead = [MGCompanions freeName:name in:folder] ?: @"";
    }, ^{
        if (self.past.ticket != ticket || self.bar.naming != naming) return;
        [naming say:instead ? L(@"There is already a file with this name.") : nil instead:instead.length ? instead : nil];
        self.window.contentView.needsLayout = YES;
    });
}

- (void)saveThen:(NSInteger)by {
    [self finishNaming:^(BOOL good) {
        if (!good) return;
        NSUInteger at = self.list.index;
        if (by) [self go:by];
        // The keyboard stays in the name while one file after the other gets one.
        if (by && self.list.index != at) [self startNaming];
    }];
}

- (void)finishNaming:(void (^)(BOOL))then {
    MGLookNaming *naming = self.bar.naming;
    MGLookPast *past = self.past;
    if (!naming) { then(YES); return; }
    if (past.saving) return;
    MGItem *it = self.list.current.item;
    NSString *name = naming.value, *path = it.path;
    if (!name.length || [name isEqualToString:it->name]) { [self endNaming]; then(YES); return; }
    NSError *error = [MGFileOps validateName:name];
    if (!error && [MGLook.app.queue touches:path]) error = MGError(L(@"This file is being copied now."));
    if (error) { [naming say:error.localizedDescription instead:nil]; [self showNaming]; then(NO); return; }
    past.saving = YES;
    past.ticket++;
    naming.field.editable = NO;
    NSArray *companions = naming.along.state == NSControlStateValueOn ? past.companions : nil;
    MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Rename"), it->name]];
    MGServerSpace *server = [MGServerSpace at:path];
    NSString *folder = it->directory, *to = [folder stringByAppendingPathComponent:name];
    __block NSError *problem;
    __block NSString *instead;
    __block BOOL good;
    MGBackground(^{
        NSError *e = nil;
        if (server) { good = [server rename:path to:to error:&e]; if (good) [action moved:path to:to]; }
        else good = [MGCompanions rename:path to:name with:companions action:action error:&e];
        if (!good && e.code == EEXIST && [e.domain isEqualToString:NSPOSIXErrorDomain] && !server) {
            instead = [e.userInfo[NSFilePathErrorKey] isEqualToString:to] || !e.userInfo[NSFilePathErrorKey] ? [MGCompanions freeName:name in:folder] : nil;
            if (instead) e = MGError(L(@"There is already a file with this name."));
        }
        problem = e;
    }, ^{
        past.saving = NO;
        if (!good) {
            naming.field.editable = YES;
            [naming say:problem.localizedDescription instead:instead];
            [self showNaming];
            then(NO);
            return;
        }
        if (self.bar.naming == naming) [self endNaming];
        lastName = name.stringByDeletingPathExtension;
        [self did:action];
        [MGLook.app reloadShowing:@[to]];
        [self say:[NSString stringWithFormat:L(@"Renamed: %@"), name] button:L(@"Undo") run:^{ [self takeBack:YES]; }];
        then(YES);
    });
}

- (void)did:(MGAction *)action {
    [self.past.own addObject:action];
    [MGLook.app.history record:action];
}

/// At most three names that may be meant.
- (void)suggest {
    MGLookNaming *naming = self.bar.naming;
    MGItem *it = self.list.current.item;
    MGMedia *media = self.media;
    if (!naming) return;
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
    void (^add)(NSString *) = ^(NSString *name) {
        name = [MGCompanions clean:name];
        if (name.length && ![name isEqualToString:it->name.stringByDeletingPathExtension]) [names addObject:name];
    };
    if (it->kind == MGKindAudio) {
        if (media.artist && media.title) add([NSString stringWithFormat:@"%@ - %@", media.artist, media.title]);
        if (media.track.length && media.title) add([NSString stringWithFormat:@"%02d %@", media.track.intValue, media.title]);
        if (media.title) add(media.title);
    } else {
        if (lastName) add([MGCompanions next:lastName]);
        if (media.day) add(media.day);
    }
    [naming suggest:[names.array subarrayWithRange:NSMakeRange(0, MIN(names.count, 3u))]];
    self.window.contentView.needsLayout = YES;
}

#pragma mark Trash and the other panel

/// The file with those that belong to it. They go together.
- (void)together:(void (^)(NSArray<NSString *> *paths))then {
    MGLookFile *file = self.list.current;
    NSString *path = file.path;
    __block NSArray *all;
    MGBackground(^{ all = [@[path] arrayByAddingObjectsFromArray:[MGCompanions of:path]]; }, ^{ if (self.list.current == file && !file.gone) then(all); });
}

- (void)trash {
    if (!self.bar.trash.enabled || self.window.attachedSheet) { NSBeep(); return; }
    [self together:^(NSArray<NSString *> *paths) {
        if (![NSUserDefaults.standardUserDefaults boolForKey:@"confirmDelete"]) { [self trash:paths permanently:NO]; return; }
        MGAsk(self.window, [NSString stringWithFormat:L(@"Move to Trash: %@?"), paths[0].lastPathComponent], [self names:paths], @[L(@"Move to Trash"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) [self trash:paths permanently:NO]; });
    }];
}
- (NSString *)names:(NSArray<NSString *> *)paths { return [[paths valueForKey:@"lastPathComponent"] componentsJoinedByString:@"\n"]; }

- (void)trash:(NSArray<NSString *> *)paths permanently:(BOOL)permanently {
    NSString *name = paths[0].lastPathComponent;
    MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Move to Trash"), name]];
    __block NSError *error;
    __block NSArray<NSString *> *left;
    [self letGo];
    MGBackground(^{ NSError *e; left = [MGFileOps remove:paths permanently:permanently action:action error:&e]; error = e; }, ^{
        [self did:action];
        [MGLook.app reloadBoth];
        if (permanently && !error) [self drop:paths[0]];
        if (error) { [self show]; [self say:error.localizedDescription button:nil run:nil]; return; }
        if (left.count) {
            [self show];
            MGAsk(self.window, [NSString stringWithFormat:L(@"Delete permanently: %@?"), left[0].lastPathComponent],
                  [NSString stringWithFormat:@"%@ %@\n\n%@", L(@"This disk has no Trash."), L(@"This cannot be undone."), [self names:left]], @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) [self trash:left permanently:YES]; });
            return;
        }
        [self say:[NSString stringWithFormat:permanently ? L(@"Deleted: %@") : L(@"In the Trash: %@"), name] button:permanently ? nil : L(@"Undo") run:^{ [self takeBack:YES]; }];
    });
}

/// The file is gone, and the next one is shown.
- (void)drop:(NSString *)path {
    NSUInteger at = [self.list indexOf:path];
    if (at == NSNotFound) return;
    BOOL shown = at == self.list.index;
    self.past.places[path] = @(at);
    if (shown) [self letGo];
    if (![self.list remove:path]) { [self.window close]; return; }
    [self.side refresh];
    if (shown) [self show]; else [self tellName];
}

- (NSString *)otherFolder {
    MGMain *app = MGLook.app;
    MGPanel *other = !self.panel ? nil : self.panel == app.left ? app.right : app.left;
    MGItem *it = self.list.current.item;
    if (!other.place.isLocalFolder || !it || it->isRemote || [other.path isEqualToString:it->directory]) return nil;
    return other.path;
}

- (void)toOther:(BOOL)move {
    NSString *folder = self.otherFolder;
    if (!folder || self.list.current.gone || self.window.attachedSheet) { NSBeep(); return; }
    [self together:^(NSArray<NSString *> *paths) {
        if (move) [self letGo];
        [MGLook.app transfer:paths to:folder move:move on:self.window done:^(MGJob *job) {
            if (job) [self.past.own addObject:job.action];
            if (!job || job.state != MGJobDone) { if (move) [self show]; if (job.detail) [self say:job.detail button:nil run:nil]; return; }
            // Skipped, because the same file is there already.
            if (move && [self.list.current.path isEqualToString:paths[0]] && !self.here) [self show];
            [self say:[NSString stringWithFormat:move ? L(@"Moved to %@") : L(@"Copied to %@"), folder.lastPathComponent] button:L(@"Undo") run:^{ [self takeBack:YES]; }];
        }];
    }];
}

#pragma mark Undo

- (void)takeBack:(BOOL)undo {
    MGMain *app = MGLook.app;
    MGAction *next = undo ? app.history.undoable : app.history.redoable;
    if (!next || !self.past.own.count) { NSBeep(); return; }
    if (![self.past.own containsObject:next] && !(objc_getAssociatedObject(next, "look") == self)) { [self say:L(@"The last change was made elsewhere. Undo it in the panel.") button:nil run:nil]; return; }
    self.past.takesBack = YES;
    [app performUndo:undo];
}

/// Files got other names or places, here, in a panel or by Undo.
- (void)filesMoved:(NSNotification *)n {
    MGAction *action = n.userInfo[@"action"];
    BOOL undone = [n.userInfo[@"undone"] boolValue];
    MGAction *from = n.userInfo[@"from"];
    if (from && [self.past.own containsObject:from]) [self.past.own addObject:action];
    NSString *show = nil;
    BOOL current = NO, names = NO;
    NSString *before = self.list.current.path;
    NSMutableDictionary *played = [[NSUserDefaults.standardUserDefaults dictionaryForKey:@"played"] mutableCopy];
    for (MGStep *s in undone ? action.steps.reverseObjectEnumerator.allObjects : action.steps) {
        NSString *old = undone ? s->to : s->from, *new = undone ? s->from : s->to;
        if (s->kind == MGStepMoved && old && new && played[old]) { played[new] = played[old]; [played removeObjectForKey:old]; [NSUserDefaults.standardUserDefaults setObject:played forKey:@"played"]; }
        if (s->kind == MGStepMoved && [old.stringByDeletingLastPathComponent isEqualToString:new.stringByDeletingLastPathComponent]) {
            NSUInteger at = [self.list indexOf:old];
            if (at == NSNotFound) continue;
            [self.list moved:old to:new];
            names = YES;
            show = show ?: new;
            current |= at == self.list.index;
        } else if (s->kind == MGStepMoved || s->kind == MGStepTrashed) {
            BOOL back = undone && self.past.places[s->from];
            if (back) {
                MGItem *it = [MGItem itemAtPath:s->from];
                if (!it) continue;
                [self.list insert:it at:self.past.places[s->from].unsignedIntegerValue];
                names = YES;
                show = show ?: s->from;
            } else if (!undone) [self drop:s->from];
        }
    }
    if (self.window.visible == NO) return;
    if (names) [self.side refresh];
    if (current) [self renamedTo:self.list.current.path from:before];
    if (current && self.isLost && !self.list.current.gone) [self show];   // the old name was seen to be gone before the new one was known
    BOOL jumps = self.past.takesBack && show;
    self.past.takesBack = NO;
    if (jumps && [self.list indexOf:show] != self.list.index) [self goTo:[self.list indexOf:show]];
    else if (names) [self tellName];
}

@end
