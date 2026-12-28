#import "MGPhoneWindow.h"
#import "MGLocalization.h"
#import "MGPhone.h"

@implementation MGPhoneWork {
    NSMutableArray<MGImport *> *_running;
    BOOL _looking, _lookAgain;
}

+ (MGPhoneWork *)shared {
    static MGPhoneWork *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [self new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) { _running = [NSMutableArray array]; _unfinished = @[]; }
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
        if (i.end != MGImportStopped) [MGPhoneWindow follow:i];   // hours may have passed, so the result does not just vanish
    }];
    [_running addObject:import];
    [self.app.queue add:import];
    return import;
}

- (void)copy:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)phone to:(NSString *)folder order:(MGOrder *)order then:(void (^)(MGImport *))then {
    MGJournal *journal = [MGJournal new];
    journal.phone = phone.identity;
    journal.phoneName = phone.name;
    journal.target = folder;
    journal.order = order;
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
    MGImport *import = [self start:journal from:phone ?: [MGPhones.shared phone:journal.phone name:journal.phoneName]];
    [self.app placesChanged];
    return import;
}

- (void)leaveThen:(MGBlock)done {
    for (MGImport *i in _running) [i leave];
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 8;   // a phone that does not answer must not keep the program
    [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *t) {
        if (self->_running.count && CFAbsoluteTimeGetCurrent() < limit) return;
        [t invalidate];
        done();
    }];
}
@end

@implementation MGMain (Phone)
- (void)photosFromPhone:(id)sender { [self photosFrom:nil]; }
- (void)photosFrom:(id<MGPhotoSource>)phone { [MGPhoneWindow show:phone]; }
@end
