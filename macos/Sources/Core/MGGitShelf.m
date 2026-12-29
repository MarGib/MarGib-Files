#import "MGGitShelf.h"
#import "MGGitUndo.h"

static NSString *const Shelf = @"refs/stash";
NSString *const MGGitComingBack = @"margib-coming-back";

@interface MGGitShelved ()
@property NSString *words;      // those of Git, with which it can be put back
@property (readonly) NSString *news;   // the commit with files that Git did not know
@end
@implementation MGGitShelved
- (instancetype)initWith:(MGGitCommit *)commit {
    self = [super init];
    _commit = commit;
    _words = commit.subject;
    NSString *own = MGAfter(_words, @"On "), *given = MGAfter(_words, @"WIP on "), *branch = @"", *message = _words;
    if (MGCut(own ?: given, @": ", NO, &branch, &message) && given) message = @"";
    _message = message;
    _branch = [branch isEqualToString:@"(no branch)"] ? @"" : branch;
    return self;
}
- (NSString *)news { return _commit.parents.count > 2 ? _commit.parents[2] : nil; }
@end

@implementation MGGit (Shelf)

- (NSArray<MGGitShelved *> *)shelved:(NSError **)error {
    NSData *output = [[self ask:@[@"stash", @"list", @"-z", @"--no-show-signature", @"--format=%H%x1f%P%x1f%an%x1f%ae%x1f%ct%x1f%gs"]] run:error];
    if (!output) return nil;
    NSMutableArray *all = [NSMutableArray array];
    for (MGGitCommit *c in [MGGitCommit parse:output]) [all addObject:[[MGGitShelved alloc] initWith:c]];
    return all;
}

- (NSArray<NSString *> *)conflicts:(NSError **)error {
    NSData *output = [[self ask:MGWords(@"diff --name-only --diff-filter=U --no-ext-diff -z --")] run:error];
    return output ? [NSOrderedSet orderedSetWithArray:MGParts(output)].array : nil;
}

- (BOOL)isMorePrepared:(NSArray<MGGitChange *> *)chosen {
    NSData *output = [[self ask:MGWords(@"diff --cached --name-only --no-renames --no-ext-diff -z --")] run:nil];
    NSMutableSet *mine = [NSMutableSet set];
    for (MGGitChange *c in chosen) [mine addObjectsFromArray:c.paths];
    for (NSString *path in MGParts(output)) if (![mine containsObject:path]) return YES;
    return NO;
}

- (BOOL)shelve:(NSArray<MGGitChange *> *)chosen message:(NSString *)message none:(BOOL *)none error:(NSError **)error {
    if (none) *none = chosen && !chosen.count;
    if (chosen && !chosen.count) return YES;
    NSString *before = [self checkFinished:error] ? [self targetOf:Shelf error:error] : nil;
    if (!before) return NO;
    NSMutableArray *moved = [NSMutableArray array], *all = [NSMutableArray array];
    for (MGGitChange *c in chosen) {
        [all addObjectsFromArray:c.paths];
        if (c.from || c.sign == MGSignDeleted) [moved addObjectsFromArray:c.paths];
    }
    // Git finds no file by a name that is already gone from its list.
    if (moved.count && ![[self act:@"reset --quiet" on:moved] run:error]) return NO;
    MGGitCall *push = chosen ? [self act:@"stash push --quiet --include-untracked" on:all] : [self act:MGWords(@"stash push --quiet --include-untracked")];
    if (message.length) push.arguments = [push.arguments arrayByAddingObject:[@"--message=" stringByAppendingString:message]];
    // Without paths Git itself removes the new files, by a path that is not meant word for word.
    push.notLiteral = !chosen;
    if (![push run:error]) return NO;
    if (none) *none = [[self targetOf:Shelf error:nil] isEqualToString:before];
    return YES;
}

- (BOOL)shelveAndSwitchTo:(MGGitBranch *)branch error:(NSError **)error {
    BOOL none;
    if (![self shelve:nil message:nil none:&none error:error]) return NO;
    if ([self switchTo:branch error:error]) return YES;
    MGGitShelved *entry = none ? nil : [self shelved:nil].firstObject;
    if (entry && [self bringBack:entry error:nil] == MGGitUnshelvedWhole) [self forget:entry error:nil];
    return NO;
}

- (NSArray<MGGitChange *> *)filesOfShelved:(MGGitShelved *)entry error:(NSError **)error {
    NSArray *files = [self filesOf:entry.commit error:error];
    if (!files || !entry.news) return files;
    NSString *nothing = [self nothing:error];
    NSArray<MGGitChange *> *new = nothing ? [self changesFrom:nothing to:entry.news paths:nil error:error] : nil;
    if (!new) return nil;
    for (MGGitChange *c in new) c.isUntracked = YES;
    return [[files arrayByAddingObjectsFromArray:new] sortedArrayUsingComparator:^NSComparisonResult(MGGitChange *a, MGGitChange *b) { return [a.path compare:b.path options:NSLiteralSearch]; }];
}
- (MGGitDiff *)diff:(MGGitChange *)file inShelved:(MGGitShelved *)entry error:(NSError **)error {
    if (!file.isUntracked) return [self diff:file in:entry.commit error:error];
    MGGitChange *new = [MGGitChange code:@"A." link:NO path:file.path from:nil];
    return [self diff:new in:[entry.commit called:entry.news parents:@[]] error:error];
}

- (MGGitUnshelved)unshelve:(MGGitShelved *)entry keep:(BOOL)keep error:(NSError **)error {
    MGGitUnshelved done = [self bringBack:entry error:error];
    if (done == MGGitUnshelvedWhole && !keep) [self dropShelved:entry error:nil];
    return done;
}

/// The number is asked for at the last moment.
- (BOOL)forget:(MGGitShelved *)entry error:(NSError **)error {
    NSArray<MGGitShelved *> *all = [self shelved:error];
    for (NSUInteger i = 0; i < all.count; i++)
        if ([all[i].commit.identifier isEqualToString:entry.commit.identifier]) return [[self act:@[@"stash", @"drop", @"--quiet", [NSString stringWithFormat:@"stash@{%lu}", (unsigned long)i]]] run:error] != nil;
    return all != nil;
}

- (MGGitUnshelved)bringBack:(MGGitShelved *)entry error:(NSError **)error {
    NSArray *open = [self checkFinished:error] ? [self conflicts:error] : nil;
    if (!open || open.count) { if (open && error) *error = [self errorFor:MGGitUnfinished details:nil]; return MGGitUnshelvedNot; }
    if (entry.news) {   // Git would notice these only after it has changed the other files
        NSData *names = [[self ask:@[@"ls-tree", @"-r", @"-z", @"--name-only", @"--full-tree", entry.news]] run:error];
        if (!names) return MGGitUnshelvedNot;
        NSMutableArray *there = [NSMutableArray array];
        for (NSString *path in MGParts(names)) if ([MGFileOps exists:MGJoined(self.place.root, path)]) [there addObject:path];
        if (there.count) { if (error) *error = [NSError errorWithDomain:MGGitDomain code:MGGitWouldOverwrite userInfo:@{ @"files": there }]; return MGGitUnshelvedNot; }
    }
    NSError *problem;
    NSArray *command = @[@"stash", @"apply", @"--quiet"];
    if ([[self act:[command arrayByAddingObjectsFromArray:@[@"--index", entry.commit.identifier]]] run:&problem]) return MGGitUnshelvedWhole;
    // What was prepared does not fit any more, but the files themselves can.
    if (problem.code == MGGitUnknown && ![self conflicts:nil].count && [[self act:[command arrayByAddingObject:entry.commit.identifier]] run:&problem]) return MGGitUnshelvedWhole;
    if ([self conflicts:nil].count) {
        // Going back means all files of the entry, also those that did fit.
        [[entry.commit.identifier dataUsingEncoding:NSUTF8StringEncoding] writeToFile:MGJoined(self.place.own, MGGitComingBack) atomically:YES];
        return MGGitUnshelvedConflict;
    }
    if (error) *error = problem;
    return MGGitUnshelvedNot;
}

- (MGGitUnshelved)unshelveUnseen:(MGGitShelved *)entry {
    MGGitUnshelved done = [self bringBack:entry error:nil];
    if (done == MGGitUnshelvedWhole) [self forget:entry error:nil];
    return done;
}

/// Files of the entry whose changes did not fit; nil for an error.
- (NSArray<MGGitChange *> *)filesComingBack:(NSError **)error {
    NSString *identifier = MGUTF8(MGSmallFile(MGJoined(self.place.own, MGGitComingBack)));
    if (!identifier.length) return @[];
    NSArray<MGGitShelved *> *all = [self shelved:error];
    for (MGGitShelved *s in all) if ([s.commit.identifier isEqualToString:MGTrimmed(identifier)]) return [self filesOfShelved:s error:error];
    return all ? @[] : nil;
}
- (BOOL)unprepare:(NSArray<MGGitChange *> *)files error:(NSError **)error {
    unlink(MGJoined(self.place.own, MGGitComingBack).fileSystemRepresentation);
    NSMutableArray *paths = [NSMutableArray array];
    for (MGGitChange *c in files) [paths addObjectsFromArray:c.paths];
    return !paths.count || [[self act:@"reset --quiet" on:paths] run:error];
}
- (BOOL)finishShelf:(NSError **)error {
    NSArray *files = [self check:YES error:error] ? [self filesComingBack:error] : nil;
    return files && [self unprepare:files error:error];
}
- (BOOL)throwAway:(NSString *)path error:(NSError **)error { NSString *whole = MGJoined(self.place.root, path); return ![MGFileOps exists:whole] || [MGFileOps trash:whole error:error]; }
- (BOOL)abortShelf:(NSError **)error {
    NSArray<MGGitChange *> *files = [self check:YES error:error] ? [self filesComingBack:error] : nil;
    NSMutableArray<NSString *> *known = files ? [[self conflicts:error] mutableCopy] : nil, *old = [NSMutableArray array];
    if (!known) return NO;
    for (MGGitChange *c in files) {
        if (!c.isUntracked && c.sign != MGSignNew) [known addObjectsFromArray:c.paths];
        else if (![known containsObject:c.path] && ![self throwAway:c.path error:error]) return NO;
    }
    // A file that both sides have added is not in the last version when only the entry has it.
    for (NSString *path in [NSOrderedSet orderedSetWithArray:known]) {
        NSData *last = [[self ask:@[@"ls-tree", @"-z", @"--name-only", @"--full-tree", @"HEAD", @"--", path]] run:error];
        if (!last) return NO;
        if (last.length) { [old addObject:path]; continue; }
        if (![[self act:@"rm --quiet --cached --ignore-unmatch" on:@[path]] run:error] || ![self throwAway:path error:error]) return NO;
    }
    return (!old.count || [[self act:@"restore --quiet --source=HEAD --staged --worktree" on:old] run:error]) && [self unprepare:files error:error];
}

- (BOOL)dropShelved:(MGGitShelved *)entry error:(NSError **)error {
    NSString *before = [self targetOf:Shelf error:error];
    if (!before.length) return before != nil;
    return [self record:MGGitDidDropShelved at:Shelf before:before copy:entry.commit.identifier more:entry.words error:error by:^BOOL(NSError **e) { return [self forget:entry error:e]; }];
}
@end
