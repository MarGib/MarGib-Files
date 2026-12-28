#import "MGLine.h"

@implementation MGLine {
    NSCondition *_turn;
    BOOL _busy;
    int _waiting[MGRankCount];
    double _copied, _lookFrom;   // when the last piece of a copy came, and when somebody may look again
}

+ (MGLine *)to:(id)phone {
    static NSMapTable *lines;
    @synchronized (self) {
        lines = lines ?: [NSMapTable mapTableWithKeyOptions:NSMapTableWeakMemory | NSMapTableObjectPointerPersonality valueOptions:NSMapTableStrongMemory];
        MGLine *line = [lines objectForKey:phone];
        if (!line) [lines setObject:line = [MGLine new] forKey:phone];
        return line;
    }
}

- (instancetype)init {
    if ((self = [super init])) { _turn = [NSCondition new]; _copied = -1e9; }
    return self;
}

- (BOOL)isCopying { return _waiting[MGRankCopy] || CFAbsoluteTimeGetCurrent() - _copied < 1; }
- (BOOL)copying { [_turn lock]; BOOL copying = self.isCopying; [_turn unlock]; return copying; }

- (BOOL)isTurnOf:(MGRank)rank {
    BOOL mayLook = CFAbsoluteTimeGetCurrent() >= _lookFrom || !self.isCopying;
    BOOL (^may)(MGRank) = ^(MGRank r) { return (BOOL)(r == MGRankCheck || r == MGRankCopy || mayLook); };
    if (_busy || !may(rank)) return NO;
    for (MGRank r = 0; r < rank; r++) if (_waiting[r] && may(r)) return NO;
    return YES;
}

- (BOOL)rank:(MGRank)rank unless:(BOOL (^)(void))cancelled ask:(void (^)(void))ask {
    [_turn lock];
    _waiting[rank]++;
    BOOL given = NO;
    while (!(given = cancelled && cancelled()) && ![self isTurnOf:rank]) [_turn waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    _waiting[rank]--;
    if (given) { [_turn broadcast]; [_turn unlock]; return NO; }
    _busy = YES;
    [_turn unlock];
    double start = CFAbsoluteTimeGetCurrent();
    ask();
    [_turn lock];
    _busy = NO;
    double now = CFAbsoluteTimeGetCurrent();
    if (rank == MGRankCopy) _copied = now;
    else if (rank != MGRankCheck && self.isCopying) _lookFrom = now + 4 * (now - start);
    [_turn broadcast];
    [_turn unlock];
    return YES;
}
@end
