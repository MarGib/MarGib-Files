#import "MGGitRepo.h"
#import <CoreServices/CoreServices.h>
#import <stdatomic.h>

NSNotificationName const MGGitChanged = @"MGGitChanged", MGGitInstalled = @"MGGitInstalled";
static _Atomic(BOOL) missing;

@implementation MGGitLook
+ (instancetype)at:(NSString *)folder {
    MGGitPlace *place = [NSUserDefaults.standardUserDefaults boolForKey:@"git"] ? [MGGitPlace find:folder] : nil;
    return [self at:folder of:place];
}
+ (instancetype)at:(NSString *)folder of:(MGGitPlace *)place {
    NSString *inside = [place relative:folder];
    if (!inside) return nil;
    MGGitLook *look = [self new];
    look->_place = place;
    look->_folder = inside;
    look->_head = [place head:&look->_isDetached];
    look->_address = [place.config addressFor:look->_isDetached ? nil : look->_head];
    look->_unfinished = place.unfinished;
    look->_lastFetch = place.lastFetch;
    look->_time = CFAbsoluteTimeGetCurrent();
    return look;
}
@end

@interface MGGitRepo ()
- (void)filesChanged;
@end

static void Changed(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) {
    // New objects come before everything that matters, and the journals after it.
    for (size_t i = 0; i < count; i++) {
        const char *path = ((char **)paths)[i];
        if (!strstr(path, "/objects/") && !strstr(path, "/logs/")) { [(__bridge MGGitRepo *)info filesChanged]; return; }
    }
}

@implementation MGGitRepo {
    dispatch_queue_t _queue;
    FSEventStreamRef _stream;
    NSString *_folder;
    NSCache<NSString *, NSSet<NSString *> *> *_ignored;
    BOOL _asked, _asking, _again, _waiting;
}

+ (BOOL)isMissing { return missing; }

+ (instancetype)with:(MGGitLook *)look {
    static NSMapTable<NSString *, MGGitRepo *> *all;
    if (!all) all = [NSMapTable strongToWeakObjectsMapTable];
    if (!look) return nil;
    MGGitRepo *repo = [all objectForKey:look.place.root];
    if (![repo.place isEqual:look.place]) {
        repo = [[self alloc] initWithPlace:look.place];
        [all setObject:repo forKey:look.place.root];
    }
    // A panel may come with what it remembers of a folder.
    if (!repo->_look || look.time > repo->_look.time) repo->_look = look;
    return repo;
}

- (instancetype)initWithPlace:(MGGitPlace *)place {
    self = [super init];
    _place = place;
    _folder = @"";
    _choices = [NSMutableDictionary dictionary];
    _parts = [NSMutableDictionary dictionary];
    _ignored = [NSCache new];
    _ignored.countLimit = 200;
    _queue = dispatch_queue_create("git", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(filesChanged) name:MGGitInstalled object:nil];
    FSEventStreamContext context = { .info = (__bridge void *)self };
    NSArray *folders = [place.own isEqualToString:place.common] ? @[place.own] : @[place.own, place.common];
    _stream = FSEventStreamCreate(NULL, Changed, &context, (__bridge CFArrayRef)folders, kFSEventStreamEventIdSinceNow, 0.3, kFSEventStreamCreateFlagNone);
    if (_stream) {
        FSEventStreamSetDispatchQueue(_stream, dispatch_get_main_queue());
        FSEventStreamStart(_stream);
    }
    return self;
}
- (void)dealloc {
    if (!_stream) return;
    FSEventStreamStop(_stream);
    FSEventStreamInvalidate(_stream);
    FSEventStreamRelease(_stream);
}

- (NSString *)branch { return _status.branch ?: _look.head ?: [_status.commit substringToIndex:MIN(_status.commit.length, 7u)]; }
- (BOOL)hasServer { return _look.address.kind != MGGitServerNone && !_look.isDetached && !(_status && !_status.branch); }

- (void)filesChanged { if (_asked) [self refresh]; }
- (void)refresh { [self refresh:_folder]; }

- (void)refresh:(NSString *)folder {
    _folder = [folder copy] ?: @"";
    if (_asking) { _again = YES; return; }
    if (!_asked) { _asked = YES; [self ask]; return; }
    if (_waiting) return;
    _waiting = YES;
    __weak MGGitRepo *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        MGGitRepo *repo = me;
        if (!repo) return;
        repo->_waiting = NO;
        if (repo->_asking) repo->_again = YES; else [repo ask];
    });
}

- (void)ask {
    _asking = YES;
    NSString *folder = _folder;
    __block MGGitLook *look;
    __block MGGit *git = _git;
    __block MGGitStatus *status;
    __block NSError *problem;
    [self run:^{
        NSError *error;
        MGGitPlace *place = [MGGitPlace find:self->_place.root];
        look = [place isEqual:self->_place] ? [MGGitLook at:place.root of:place] : nil;
        if (!look) return;
        if (!git) {
            MGGitProgram *program = MGGitProgram.find;
            missing = !program;
            git = [[MGGit alloc] initWithPlace:self->_place program:program trust:MGGitTrust.shared];
        }
        status = [git status:folder error:&error];
        problem = error;
    } then:^{
        self->_asking = NO;
        self->_look = look;
        self->_git = git;
        // What was known stays when Git was only too slow this time, or somebody else was at work.
        if (status || problem.code == MGGitNotTrusted || problem.code == MGGitNotOwner || !git) self->_status = status;
        self->_problem = status ? nil : problem;
        [NSNotificationCenter.defaultCenter postNotificationName:MGGitChanged object:self];
        if (!self->_again) return;
        self->_again = NO;
        [self refresh:self->_folder];
    }];
}

- (void)run:(void (^)(void))work then:(void (^)(void))then {
    dispatch_async(_queue, ^{
        @autoreleasepool { work(); }
        dispatch_async(dispatch_get_main_queue(), then);
    });
}

- (NSSet<NSString *> *)ignoredIn:(NSString *)folder { return [_ignored objectForKey:folder]; }
- (void)ignoredIn:(NSString *)folder names:(NSArray<NSString *> *)names then:(void (^)(void))then {
    MGGit *git = _git;
    __block NSSet *found;
    [self run:^{ found = [git ignoredIn:folder names:names error:nil]; } then:^{
        if (found) [self->_ignored setObject:found forKey:folder];
        then();
    }];
}
@end
