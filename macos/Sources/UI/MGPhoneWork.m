#import "MGPhoneWindow.h"
#import "MGCopyTo.h"
#import "MGLocalization.h"
#import "MGPhone.h"
#import "MGPhoneSpace.h"
#import "MGFileOps.h"
#import "MGPhotoFolder.h"

@implementation MGPhoneWork {
    NSMutableArray<MGImport *> *_running;
    NSMutableArray<MGErase *> *_erasing;
    BOOL _looking, _lookAgain;
}

+ (MGPhoneWork *)shared {
    static MGPhoneWork *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [self new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) { _running = [NSMutableArray array]; _erasing = [NSMutableArray array]; _unfinished = @[]; }
    return self;
}
- (NSArray *)running { return _running.copy; }

- (BOOL)isRunning:(MGJournal *)journal {
    for (MGImport *i in _running) if ([i.journal.path isEqualToString:journal.path]) return YES;
    return NO;
}

- (void)lookAround {
    if (_looking) { _lookAgain = YES; return; }
    _looking = YES;
    NSMutableDictionary<NSString *, MGJournal *> *known = [NSMutableDictionary dictionary];
    for (MGJournal *j in _unfinished) known[j.path] = j;
    NSMutableArray<MGJournal *> *found = [NSMutableArray array];
    NSMutableSet<NSString *> *reachable = [NSMutableSet set];
    MGBackground(^{
        for (NSString *path in [MGJournal unfinishedIn:MGJournal.folder]) {
            MGJournal *j = known[path] ?: [MGJournal open:path];
            if (!j) continue;
            [found addObject:j];
            if ([j targetOn:MGCopyDisk.real]) [reachable addObject:path];
        }
    }, ^{
        self->_looking = NO;
        [found filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGJournal *j, id _) { return ![self isRunning:j]; }]];
        [found sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"started" ascending:NO]]];
        self->_unfinished = found;
        for (MGJournal *j in found.copy) {
            if (j.stopped || ![reachable containsObject:j.path]) continue;
            MGPhotoFolder *card = [MGPhotoFolder known:j.phone];
            if (card && [MGFileOps isFolder:card.path]) { [self goOn:j from:card]; continue; }
            for (MGPhone *phone in MGPhones.shared.phones) if ([phone.identity isEqualToString:j.phone]) { [self goOn:j from:phone]; break; }
        }
        [self.app placesChanged];
        if (self->_lookAgain) { self->_lookAgain = NO; [self lookAround]; }
    });
}

- (MGImport *)start:(MGJournal *)journal from:(id<MGPhotoSource>)phone {
    MGImport *import = [MGImport importInto:journal from:phone disk:MGCopyDisk.real completion:^(MGImport *i) {
        [self->_running removeObjectIdenticalTo:i];
        MGMain *app = self.app;
        if (i.end == MGImportLeft) return;
        [app.history record:i.action];
        [app reloadBoth];
        [self lookAround];
        // Copying from a panel is work like any other; only when something went wrong there is a word about it.
        BOOL whole = i.end == MGImportDone && !i.failed.count;
        if (whole && i.journal.moves && i.verified) { [self free:i in:app.window]; return; }
        BOOL quiet = i.journal.order.layout == MGLayoutBelow && whole;
        if (i.end != MGImportStopped && !quiet) [MGPhoneWindow follow:i];   // hours may have passed, so the result does not just vanish
    }];
    [_running addObject:import];
    [self.app.queue add:import];
    return import;
}

- (void)copy:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)phone to:(NSString *)folder order:(MGOrder *)order move:(BOOL)move then:(void (^)(MGImport *))then {
    MGJournal *journal = [MGJournal new];
    journal.phone = phone.identity;
    journal.phoneName = phone.name;
    journal.target = folder;
    journal.order = order;
    journal.moves = move;
    __block NSError *error = nil;
    [phone open];   // the window may let it go meanwhile
    MGBackground(^{
        journal.volume = [MGCopyDisk.real volumeOf:folder];
        journal.mount = [MGCopyDisk.real mountOf:journal.volume] ?: @"/";
        NSError *e = nil;
        if (![journal beginWith:photos in:MGJournal.folder error:&e]) error = e;
    }, ^{
        if (error) MGShowError(self.app.window, error);
        then(error ? nil : [self start:journal from:phone]);
        [phone close];
    });
}

- (MGImport *)goOn:(MGJournal *)journal from:(id<MGPhotoSource>)phone {
    for (MGImport *i in _running) if ([i.journal.path isEqualToString:journal.path]) return i;
    _unfinished = [_unfinished filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGJournal *j, id _) { return ![j.path isEqualToString:journal.path]; }]];
    MGImport *import = [self start:journal from:phone ?: [MGPhotoFolder known:journal.phone] ?: [MGPhones.shared phone:journal.phone name:journal.phoneName]];
    [self.app placesChanged];
    return import;
}

- (void)free:(MGImport *)import in:(NSWindow *)parent {
    if (import.erase) return;
    MGErase *erase = import.erase = [MGErase of:import.journal from:import.source disk:MGCopyDisk.real];
    MGMain *app = self.app;
    [_erasing addObject:erase];
    void (^leave)(NSString *) = ^(NSString *why) {
        import.erase = nil;
        [self->_erasing removeObjectIdenticalTo:erase];
        if (why) MGAlert(parent.visible ? parent : app.window, erase.title, why);
    };
    __block BOOL known = NO, second = NO;
    MGBackground(^{ if ((known = [erase plan])) second = MGHasSecondCopy(import.journal); }, ^{
        if (erase.state == MGJobCancelled) { leave(nil); return; }
        if (!known) { leave(erase.text); return; }
        if (!erase.ready.count) {
            NSMutableOrderedSet *reasons = [NSMutableOrderedSet orderedSet];
            for (NSNumber *against in erase.staying.allValues) [reasons addObject:MGWhyItStays(against.integerValue)];
            leave([[@[L(@"None of these files can be deleted from the phone now.")] arrayByAddingObjectsFromArray:reasons.array] componentsJoinedByString:@"\n\n"]);
            return;
        }
        if (!parent.visible) { leave(nil); return; }   // closed while the list was read
        MGPhoneAskToErase(parent, erase, second, ^(BOOL yes) {
            if (!yes || erase.state == MGJobCancelled) { leave(nil); return; }
            [app.queue add:erase];
            MGBackground(^{ [erase run]; }, ^{
                [self->_erasing removeObjectIdenticalTo:erase];
                if (erase.deleted.count || erase.unknown) [app.history forget:import.action];   // the copy is the only one now
                [app reloadBoth];
                if (erase.isWhole && import.journal.moves) [app toast:erase.result];
                else [MGPhoneWindow follow:import];
            });
        });
    });
}

- (BOOL)isErasing:(MGErase *)erase { return erase && [_erasing containsObject:erase]; }

- (void)leaveThen:(MGBlock)done {
    for (MGImport *i in _running) [i leave];
    for (MGErase *e in _erasing) [e cancel];   // after the file that is under way
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 8;   // a phone that does not answer must not keep the program
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *t) {
        if ((self->_running.count || self->_erasing.count) && CFAbsoluteTimeGetCurrent() < limit) return;
        [t invalidate];
        done();
    }];
}
@end

@implementation MGMain (Phone)
- (void)photosFromPhone:(id)sender { [self photosFrom:nil]; }
- (void)photosFrom:(id<MGPhotoSource>)phone { [MGPhoneWindow show:phone]; }

- (void)copyFromPhone:(NSArray<MGItem *> *)items to:(NSString *)folder move:(BOOL)move {
    MGPhoneSpace *space = (MGPhoneSpace *)self.active.place.space;
    for (MGItem *it in items) if ([space isAlbum:it.path]) { [self photosFrom:space.source]; return; }   // for everything there is a window that sorts
    MGOrder *order = [MGOrder new];
    order.layout = MGLayoutBelow;
    order.base = [space inside:self.active.path];
    __block NSArray<MGPhoto *> *photos = nil;
    NSMutableArray<NSArray<MGItem *> *> *pairs = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSArray<MGItem *> *> *taken = [NSMutableDictionary dictionary];   // by number of the photo
    __block int64_t needed = 0, free = 0;
    MGBackground(^{
        photos = [space photosOf:items];
        [MGDirectory spaceAt:folder free:&free];
        NSUInteger n = 0;
        for (MGPhoto *p in photos) {
            needed += MAX(0, p->size);
            MGItem *old = [MGItem itemAtPath:[[folder stringByAppendingPathComponent:[order folderFor:p taken:0 film:NO]] stringByAppendingPathComponent:MGSafeName(p->name)]];
            if (old && !old->isFolder) {
                MGItem *new = [MGItem itemWithName:p->name directory:space.key folder:NO];
                new->isRemote = YES;
                new->size = MAX(0, p->size);
                new->sizeKnown = YES;
                new->modified = p->date;
                [pairs addObject:taken[@(n)] = @[new, old]];
            }
            n++;
        }
    }, ^{
        if (!photos.count) { [self toast:L(@"There are no photos on this phone.")]; return; }
        if (free > 0 && needed > free) { MGAlert(self.window, [NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(needed), MGFormatBytes(free)], nil); return; }
        void (^start)(MGConflict) = ^(MGConflict conflict) {
            NSArray<MGPhoto *> *chosen = photos;
            if (conflict != MGConflictKeepBoth) chosen = [photos objectsAtIndexes:[photos indexesOfObjectsPassingTest:^BOOL(MGPhoto *p, NSUInteger n, BOOL *stop) {
                NSArray<MGItem *> *pair = taken[@(n)];
                return !pair || conflict == MGConflictReplace || (conflict == MGConflictReplaceOlder && MGIsOlder(pair[1]->modified, pair[0]->modified));
            }]];
            order.replaces = conflict == MGConflictReplace || conflict == MGConflictReplaceOlder;
            if (chosen.count) [MGPhoneWork.shared copy:chosen from:space.source to:folder order:order move:move then:^(MGImport *import) {}];
        };
        if (pairs.count) [self askAbout:pairs in:folder then:start]; else start(MGConflictKeepBoth);
    });
}
@end
