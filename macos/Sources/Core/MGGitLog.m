#import "MGGitLog.h"
#import "MGGitParts.h"
#import <stdatomic.h>

#pragma mark - Lanes

typedef struct { __strong NSString *waits; uint8_t color; } Lane;

@implementation MGGitGraph {
    NSString *_head;
    Lane *_open;            // a lane without a commit to wait for is free
    NSUInteger _count, _room;
    uint32_t _written;      // lanes that were handed over
    NSMutableData *_rows, *_lanes;
}

- (instancetype)initWithHead:(NSString *)head {
    self = [super init];
    _head = head;
    _rows = [NSMutableData data];
    _lanes = [NSMutableData data];
    return self;
}
- (void)dealloc {
    for (NSUInteger i = 0; i < _room; i++) _open[i].waits = nil;
    free(_open);
}

- (NSUInteger)lane {
    for (NSUInteger i = 0; i < _count; i++) if (!_open[i].waits) return i;
    if (_count == _room) {
        NSUInteger room = MAX(16, 2 * _room);
        Lane *more = (Lane *)calloc(room, sizeof(Lane));
        for (NSUInteger i = 0; i < _count; i++) { more[i] = _open[i]; _open[i].waits = nil; }
        free(_open);
        _open = more;
        _room = room;
    }
    return _count++;
}

/// By its place, so those next to each other are never the same.
- (uint8_t)colorAt:(NSUInteger)lane { return _head ? 1 + lane % (MGGitColors - 1) : lane % MGGitColors; }

- (void)add:(MGGitCommit *)commit {
    MGGitRowLanes row = { .at = _written + (uint32_t)(_lanes.length / sizeof(MGGitLane)) };
    __block MGGitRowLanes *r = &row;
    void (^say)(NSUInteger, uint8_t, MGGitWay) = ^(NSUInteger column, uint8_t color, MGGitWay way) {
        if (column >= MGGitLanes) { r->more = YES; return; }
        [self->_lanes appendBytes:&(MGGitLane){ column, color, way } length:sizeof(MGGitLane)];
        r->count++;
    };
    NSUInteger here = NSNotFound;
    for (NSUInteger i = 0; i < _count; i++) {
        if (!_open[i].waits) continue;
        BOOL mine = [_open[i].waits isEqualToString:commit.identifier];
        say(i, _open[i].color, mine ? MGGitIn : MGGitPass);
        if (!mine) continue;
        if (here == NSNotFound) { here = i; continue; }
        if (_head && !_open[i].color) _open[here].color = 0;   // the current branch goes on in its colour
        _open[i].waits = nil;
    }
    BOOL isHead = _head && (!commit.identifier.length || [commit.identifier isEqualToString:_head]);
    if (here == NSNotFound) {
        here = [self lane];
        _open[here].color = isHead ? 0 : [self colorAt:here];
    }
    if (isHead) _open[here].color = 0;
    row.column = here;
    row.color = _open[here].color;
    if (here >= MGGitLanes) row.more = YES;
    // The first one goes on in this lane; the others join the lane that waits for them already, or begin one.
    _open[here].waits = commit.parents.firstObject;
    if (commit.parents.count) say(here, row.color, MGGitOut);
    for (NSUInteger p = 1; p < commit.parents.count; p++) {
        NSString *parent = commit.parents[p];
        NSUInteger there = NSNotFound;
        for (NSUInteger i = 0; i < _count && there == NSNotFound; i++) if (_open[i].waits && [_open[i].waits isEqualToString:parent]) there = i;
        if (there == here) continue;
        if (there == NSNotFound) {
            there = [self lane];
            _open[there].color = [self colorAt:there];
            _open[there].waits = parent;
        }
        say(there, _open[there].color, MGGitOut);
    }
    while (_count && !_open[_count - 1].waits) _count--;
    [_rows appendBytes:&row length:sizeof row];
}

- (void)take:(NSMutableData *)rows lanes:(NSMutableData *)lanes {
    [rows appendData:_rows];
    [lanes appendData:_lanes];
    _written += _lanes.length / sizeof(MGGitLane);
    _rows.length = _lanes.length = 0;
}
@end

#pragma mark - Reading

/// What the thread that reads and the main thread share.
@interface MGGitWish : NSObject { @public _Atomic(NSUInteger) wanted; _Atomic(BOOL) stopped; NSCondition *more; }
@end
@implementation MGGitWish
- (instancetype)init { self = [super init]; more = [NSCondition new]; return self; }
- (void)want:(NSUInteger)count { [more lock]; if (count > wanted) wanted = count; [more signal]; [more unlock]; }
- (void)stop { [more lock]; stopped = YES; [more signal]; [more unlock]; }
@end

static const char *LastZero(const char *bytes, NSUInteger length) {
    while (length-- > 0) if (!bytes[length]) return bytes + length;
    return NULL;
}
NSString *const MGGitLogFormat = @"--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s";

@implementation MGGitLog {
    MGGit *_git;
    MGGitWish *_wish, *_finding;
    NSMutableArray<MGGitCommit *> *_all;
    NSMutableData *_rows, *_lanes;
}

- (instancetype)initWithGit:(MGGit *)git {
    self = [super init];
    _git = git;
    _path = @"";
    _all = [NSMutableArray array];
    _rows = [NSMutableData data];
    _lanes = [NSMutableData data];
    return self;
}
- (void)dealloc { [_wish stop]; [_finding stop]; }
- (NSArray<MGGitCommit *> *)commits { return _all; }
- (BOOL)hasGraph { return !_path.length && !_mail.length; }

- (MGGitRowLanes)row:(NSUInteger)index lanes:(const MGGitLane **)lanes {
    if ((index + 1) * sizeof(MGGitRowLanes) > _rows.length) return (MGGitRowLanes){ 0 };
    MGGitRowLanes row = ((const MGGitRowLanes *)_rows.bytes)[index];
    if (lanes) *lanes = (const MGGitLane *)_lanes.bytes + row.at;
    return row;
}

/// The command for these commits. `head` is missing before the first commit.
- (NSArray<NSString *> *)command:(NSArray<NSString *> *)options head:(NSString *)head {
    NSMutableArray *all = [MGWords(@"log --no-show-signature --no-color --no-decorate --encoding=UTF-8 -z") mutableCopy];
    [all addObjectsFromArray:options];
    if (_mail.length && ![options containsObject:@"--fixed-strings"]) [all addObjectsFromArray:@[@"--regexp-ignore-case", @"--fixed-strings"]];
    if (_mail.length) [all addObject:[@"--author=" stringByAppendingString:_mail]];
    if (_isFile) [all addObject:@"--follow"]; else [all addObject:@"--topo-order"];
    // Otherwise Git leaves out the side of a merge whose version of the folder was not taken.
    if (_path.length && !_isFile) [all addObject:@"--full-history"];
    if (_from) [all addObject:_from];
    else {
        [all addObjectsFromArray:@[@"--branches", @"--remotes", @"--tags"]];
        if (head) [all addObject:head];
    }
    [all addObject:@"--"];
    if (_path.length) [all addObject:_path];
    return all;
}

- (void)read:(NSUInteger)count {
    if (_wish) { [_wish want:count]; return; }
    MGGitWish *wish = _wish = [MGGitWish new];
    [wish want:count];
    MGGit *git = _git;
    BOOL hasChanges = _hasChanges, graph = self.hasGraph;
    __weak MGGitLog *me = self;
    NSArray *(^command)(NSString *) = ^(NSString *head) { return [me command:@[MGGitLogFormat] head:head]; };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        NSString *head = [git commitOf:@"HEAD" error:&error];
        MGGitGraph *lanes = graph ? [[MGGitGraph alloc] initWithHead:head] : nil;
        __block NSMutableArray<MGGitCommit *> *fresh = [NSMutableArray array];
        __block NSUInteger known = 0, told = 0;
        void (^tell)(BOOL, NSError *) = ^(BOOL isDone, NSError *problem) {
            NSArray *commits = fresh;
            NSMutableData *rows = [NSMutableData data], *parts = [NSMutableData data];
            [lanes take:rows lanes:parts];
            fresh = [NSMutableArray array];
            told = known;
            dispatch_async(dispatch_get_main_queue(), ^{
                MGGitLog *log = me;
                if (!log || log->_wish != wish || wish->stopped) return;
                [log->_all addObjectsFromArray:commits];
                [log->_rows appendData:rows];
                [log->_lanes appendData:parts];
                log->_isDone = isDone;
                log->_problem = problem;
                if (log.changed) log.changed();
            });
        };
        void (^add)(NSArray<MGGitCommit *> *) = ^(NSArray<MGGitCommit *> *commits) {
            for (MGGitCommit *c in commits) [lanes add:c];
            [fresh addObjectsFromArray:commits];
            known += commits.count;
        };
        if (error) { tell(YES, error); return; }
        if (hasChanges) add(@[[MGGitCommit changesOn:head]]);
        NSArray *arguments = command(head);
        if (!arguments) return;
        MGGitCall *call = [git ask:arguments];
        NSMutableData *rest = [NSMutableData data];
        call.stop = ^{ return (BOOL)wish->stopped; };
        call.received = ^(const char *bytes, NSUInteger length) {
            const char *end = LastZero(bytes, length);
            if (!end) { [rest appendBytes:bytes length:length]; return; }
            @autoreleasepool {
                [rest appendBytes:bytes length:end + 1 - bytes];
                add([MGGitCommit parse:rest]);
                [rest replaceBytesInRange:NSMakeRange(0, rest.length) withBytes:end + 1 length:bytes + length - end - 1];
                // The first ones at once, and then fewer and larger parts, because each of them makes work for the window.
                if (known - told >= (told ? 4000 : 200) || known >= wish->wanted) tell(NO, nil);
            }
            [wish->more lock];
            while (known >= wish->wanted && !wish->stopped) [wish->more wait];
            [wish->more unlock];
        };
        BOOL good = [call run:&error] != nil;
        if (good || !MGHas(error.gitDetails, @"does not have any commits yet")) tell(YES, good ? nil : error); else tell(YES, nil);
    });
}

- (void)stop { [_wish stop]; [self stopFinding]; self.changed = nil; }

#pragma mark Searching

- (void)stopFinding { [_finding stop]; _finding = nil; }

- (void)find:(NSString *)text by:(MGGitSearch)how found:(void (^)(NSArray<NSString *> *, BOOL, NSError *))found {
    [self stopFinding];
    MGGitWish *wish = _finding = [MGGitWish new];
    MGGit *git = _git;
    void (^tell)(NSArray *, BOOL, NSError *) = ^(NSArray *commits, BOOL isDone, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (!wish->stopped) found(commits, isDone, error); });
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error;
        if (how == MGGitSearchName) {
            NSString *commit = [git commitOf:text error:&error];
            tell(commit ? @[commit] : @[], YES, error);
            return;
        }
        NSString *head = [git commitOf:@"HEAD" error:&error];
        NSMutableArray<NSArray *> *commands = [NSMutableArray array];
        if (how == MGGitSearchChanges) {
            NSString *plain = [[NSRegularExpression regularExpressionWithPattern:@"[.\\[\\]{}()\\\\*+?|^$]" options:0 error:nil] stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"\\\\$0"];
            // Without --no-textconv Git would run a program that the repository names.
            [commands addObject:@[@"--regexp-ignore-case", @"--no-ext-diff", @"--no-textconv", [@"-G" stringByAppendingString:plain]]];
        } else {
            // Both in one command would have to be true at the same time. With a person chosen, the author is known already.
            [commands addObject:@[@"--regexp-ignore-case", @"--fixed-strings", [@"--grep=" stringByAppendingString:text]]];
            if (!self->_mail.length) [commands addObject:@[@"--regexp-ignore-case", @"--fixed-strings", [@"--author=" stringByAppendingString:text]]];
        }
        for (NSArray *options in commands) {
            if (error) break;
            MGGitCall *call = [git ask:[self command:[@[@"--format=%H"] arrayByAddingObjectsFromArray:options] head:head]];
            NSMutableData *rest = [NSMutableData data];
            call.stop = ^{ return (BOOL)wish->stopped; };
            call.received = ^(const char *bytes, NSUInteger length) {
                [rest appendBytes:bytes length:length];
                const char *end = LastZero(rest.bytes, rest.length);
                if (!end) return;
                NSUInteger whole = end + 1 - (const char *)rest.bytes;
                tell(MGParts([rest subdataWithRange:NSMakeRange(0, whole)]), NO, nil);
                [rest replaceBytesInRange:NSMakeRange(0, whole) withBytes:NULL length:0];
            };
            [call run:&error];
        }
        tell(@[], YES, error);
    });
}
@end
