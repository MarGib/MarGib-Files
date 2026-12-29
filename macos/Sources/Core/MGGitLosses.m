#import "MGGitTyped.h"
#import "MGGitJoin.h"
#import "MGGitShelf.h"
#import <sys/stat.h>

const NSUInteger MGGitMostLost = 200;
static NSString *const Names0 = @"diff --name-only -z --no-renames --no-ext-diff";
static NSString *const Heads = @"refs/heads/", *const Tags = @"refs/tags/";

@interface MGGitLoss ()
@property MGGitDanger danger;
@property NSArray<NSString *> *files, *covered, *names, *ends;
@property NSArray<MGGitCommit *> *commits;
@property NSUInteger sent;
@property BOOL isUnknown, canUndo;
@end
@implementation MGGitLoss
+ (instancetype)of:(MGGitDanger)danger {
    MGGitLoss *l = [self new];
    l.danger = danger; l.canUndo = YES;
    l.files = l.covered = l.names = l.ends = @[];
    l.commits = @[];
    return l;
}
+ (instancetype)unknown:(MGGitDanger)danger { MGGitLoss *l = [self of:danger]; l.isUnknown = YES; l.canUndo = NO; return l; }
+ (instancetype)final:(MGGitDanger)danger { MGGitLoss *l = [self of:danger]; l.canUndo = NO; return l; }
- (BOOL)isEqual:(MGGitLoss *)l {
    return [l isKindOfClass:MGGitLoss.class] && _danger == l.danger && _sent == l.sent && _isUnknown == l.isUnknown && _canUndo == l.canUndo && [_files isEqual:l.files]
        && [_covered isEqual:l.covered] && [_names isEqual:l.names] && [_ends isEqual:l.ends] && [[_commits valueForKey:@"identifier"] isEqual:[l.commits valueForKey:@"identifier"]];
}
- (NSUInteger)hash { return _danger; }
- (BOOL)isSomething { return _files.count || _covered.count || _commits.count || _isUnknown; }
@end

static BOOL Exists(NSString *path) { struct stat st; return !lstat(path.fileSystemRepresentation, &st); }
static NSString *Whole(NSString *name, NSString *under) { return MGAfter(name, @"refs/") ? name : [under stringByAppendingString:name]; }
static NSString *Short(NSString *name) { return MGAfter(name, Heads) ?: MGAfter(name, Tags) ?: name; }
static NSArray *Shorts(NSArray<NSString *> *names) { NSMutableArray *all = [NSMutableArray array]; for (NSString *n in names) [all addObject:Short(n)]; return all; }
static NSArray *Plus(NSArray *a, NSArray *b) { return b ? [a arrayByAddingObjectsFromArray:b] : a; }

/// A name as Git prints it, with signs of its own between quotation marks.
static NSString *Unquoted(NSString *text) {
    NSString *inner = text.length > 1 ? MGBefore(MGAfter(text, @"\""), @"\"") : nil;
    if (!inner) return text;
    NSMutableData *name = [NSMutableData data];
    for (const char *at = inner.UTF8String; *at; at++) {
        char c = *at;
        if (c == '\\' && at[1]) {
            c = *++at;
            const char *known = "abtnvfr", *found = strchr(known, c);
            if (found) c = "\a\b\t\n\v\f\r"[found - known];
            else if (c >= '0' && c <= '3' && at[1] && at[2]) { c = (char)((c - '0') * 64 + (at[1] - '0') * 8 + at[2] - '0'); at += 2; }
        }
        [name appendBytes:&c length:1];
    }
    return [[NSString alloc] initWithData:name encoding:NSUTF8StringEncoding];
}

/// Finds out what one command takes away. The first thing that goes wrong is kept, and whatever is asked after it finds nothing.
@interface MGGitJudge : NSObject {
@public
    NSError *_problem;
}
@end
@implementation MGGitJudge {
    MGGit *_git;
    NSString *_folder, *_root;
    MGGitTyped *_typed;
    MGGitOptions *_o;
}

- (instancetype)initWith:(MGGit *)git typed:(MGGitTyped *)typed folder:(NSString *)folder {
    self = [super init];
    _git = git; _typed = typed; _folder = folder; _o = typed.options; _root = git.place.root;
    return self;
}

#pragma mark Questions

- (NSData *)run:(MGGitCall *)call {
    if (_problem) return NSData.data;
    NSError *problem;
    NSData *output = [call run:&problem];
    if (!output) _problem = problem ?: MGGitError(MGGitUnknown, nil);
    return output ?: NSData.data;
}
/// In the folder where the command runs, so that patterns mean the same.
- (NSData *)ask:(NSString *)command with:(NSArray *)more { return [self run:[_git call:Plus(Plus(_typed.before, MGWords(command)), more) within:_folder]]; }

- (NSString *)commit:(NSString *)name {
    if (_problem) return nil;
    NSError *problem;
    // "-" stands for the branch before.
    NSString *commit = [_git commitOf:[name isEqualToString:@"-"] ? @"@{-1}" : name error:&problem];
    if (!commit) _problem = problem;
    return commit;
}
- (BOOL)exists:(NSString *)reference {
    if (_problem) return NO;
    NSError *problem;
    NSString *target = [_git targetOf:reference error:&problem];
    if (!target) _problem = problem;
    return target.length > 0;
}

/// Known files that differ from a commit, or without one from what is prepared.
- (NSArray<NSString *> *)changedFrom:(NSString *)tree within:(NSArray *)paths {
    return MGParts([self ask:Names0 with:Plus(tree ? @[@"--ignore-submodules=dirty", tree, @"--"] : @[@"--ignore-submodules=dirty", @"--"], paths)]);
}
/// Files on the disk that Git does not know, and that a commit has.
- (NSArray<NSString *> *)coveredBy:(NSString *)tree within:(NSArray *)paths {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *path in MGParts([self ask:Names0 with:Plus(@[@"--cached", @"--diff-filter=D", tree, @"--"], paths)])) {
        struct stat st;
        if (!lstat(MGJoined(_root, path).fileSystemRepresentation, &st) && !S_ISDIR(st.st_mode)) [all addObject:path];
    }
    return all;
}

- (NSArray<MGGitCommit *> *)log:(NSArray<NSString *> *)what {
    if (_problem) return @[];
    NSError *problem;
    NSArray *all = [_git log:Plus(Plus(@[[NSString stringWithFormat:@"--max-count=%lu", (unsigned long)MGGitMostLost]], what), @[@"--"]) error:&problem];
    if (!all) _problem = problem;
    return all ?: @[];
}
/// Commits that are left behind when the present branch goes to another one, and how many of them are sent.
- (MGGitLoss *)leaving:(NSString *)from for:(NSString *)target loss:(MGGitLoss *)loss {
    loss.commits = [self log:target ? @[from, @"--not", target] : @[from]];
    NSUInteger own = [self log:Plus(@[from, @"--not", @"--remotes"], target ? @[target] : nil)].count;
    loss.sent = loss.commits.count > own ? loss.commits.count - own : 0;
    return loss;
}
/// Commits that only these names lead to.
- (NSArray<MGGitCommit *> *)onlyIn:(NSArray<NSString *> *)names kept:(NSString *)kept {
    if (!names.count) return @[];
    NSMutableArray *words = names.mutableCopy;
    [words addObject:@"--not"];
    for (NSString *under in @[Heads, Tags]) {
        for (NSString *name in names) if (MGAfter(name, under)) [words addObject:[@"--exclude=" stringByAppendingString:name]];
        [words addObject:[NSString stringWithFormat:@"--glob=%@*", under]];
    }
    [words addObject:@"--remotes"];
    if (kept.length) [words addObject:kept];
    // The present branch keeps its own commits, unless it is the one that moves.
    if (![names containsObject:[Heads stringByAppendingString:_git.branch]]) [words addObject:@"HEAD"];
    return [self log:words];
}

#pragma mark Commands

- (MGGitLoss *)judge {
    NSString *name = _typed.name, *first = _o.plain.firstObject ?: @"";
    BOOL (^is)(NSString *) = ^BOOL(NSString *names) { return [MGWords(names) containsObject:name]; };
    MGGitLoss *(^unknown)(void) = ^{ return [MGGitLoss unknown:MGGitDangerUnknown]; };
    BOOL (^isThere)(NSString *) = ^BOOL(NSString *path) { return path.length && Exists(MGJoined(self->_folder, path)); };
    BOOL isForced = [_o has:@"f" or:@"--force"], isTrial = [_o has:@"n" or:@"--dry-run"];
    if (isThere([_o value:@"--output"])) return unknown();
    if (is(@"reset")) return [self reset];
    if (is(@"checkout switch")) return [self checkout:is(@"switch")];
    if (is(@"restore")) return [self restore];
    if (is(@"clean")) return [self clean];
    if (is(@"push")) return isTrial ? nil : [self push];
    if (is(@"branch")) return [self branch];
    if (is(@"tag")) return [self tag];
    if (is(@"stash")) return [self stash];
    if (is(@"rm")) return [self rm];
    if (is(@"commit") && [_o has:@"" or:@"--amend"] && ![_o has:@"" or:@"--dry-run"]) {
        NSString *head = [self commit:@"HEAD"];
        if (!head || ![_git isSent:head]) return nil;
        MGGitLoss *loss = [MGGitLoss of:MGGitDangerRewrite];
        loss.commits = [self log:@[@"--no-walk", head]];
        loss.sent = 1;
        return loss;
    }
    if (is(@"rebase")) return [_o has:@"" or:@"--continue --abort --skip --quit --show-current-patch"] ? nil : [self rebase];
    if ((is(@"reflog") && [MGWords(@"expire delete") containsObject:first] && !isTrial) || (is(@"gc") && [_o has:@"" or:@"--prune"]) || (is(@"prune") && !isTrial)
        || (is(@"update-ref") && [_o has:@"d" or:@"--stdin"])) return [MGGitLoss final:MGGitDangerRescue];
    if ((is(@"worktree") && [first isEqualToString:@"remove"] && isForced) || (is(@"submodule") && [MGWords(@"deinit update") containsObject:first] && isForced)
        || (is(@"mv checkout-index apply") && [_o has:@"f" or:@"--force --unsafe-paths"]) || (is(@"read-tree") && [_o has:@"u" or:@"--reset"])
        || (is(@"sparse-checkout replace") && isForced)) return unknown();
    if (is(@"archive format-patch") && [_o has:@"o" or:@""] && isThere(first)) return unknown();
    if (is(@"bundle") && _o.plain.count > 1 && isThere(_o.plain[1])) return unknown();
    return nil;
}

/// Adds whether there is a copy, and leaves out what loses nothing.
- (MGGitLoss *)discard:(MGGitLoss *)loss {
    if (loss.files.count && !_problem) loss.canUndo = [_git copyOfChanges] != nil;
    return loss.isSomething ? loss : nil;
}

- (MGGitLoss *)reset {
    NSString *head = [self commit:@"HEAD"], *to = [self commit:_o.plain.firstObject ?: @"HEAD"];
    BOOL isHard = [_o has:@"" or:@"--hard"];
    if (!head) return isHard ? [MGGitLoss unknown:MGGitDangerDiscard] : nil;
    if (!to || _o.paths.count || _o.plain.count > 1) return nil;
    if (!isHard && ![_o has:@"" or:@"--merge"]) {
        MGGitLoss *loss = [self leaving:head for:to loss:[MGGitLoss of:MGGitDangerRewrite]];
        return loss.sent ? loss : nil;
    }
    MGGitLoss *loss = [self leaving:head for:to loss:[MGGitLoss of:MGGitDangerDiscard]];
    loss.files = isHard ? [self changedFrom:@"HEAD" within:nil] : MGParts([self ask:Names0 with:@[@"--cached", @"HEAD", @"--"]]);
    loss.covered = [self coveredBy:to within:nil];
    return [self discard:loss];
}

- (MGGitLoss *)checkout:(BOOL)isSwitch {
    NSString *created = [_o value:isSwitch ? @"-C --force-create" : @"-B"], *first = _o.plain.firstObject;
    BOOL isForced = [_o has:@"f" or:@"--force --discard-changes"];
    if (created && !isForced && [self exists:Whole(created, Heads)]) {   // the branch with this name goes somewhere else
        MGGitLoss *loss = [MGGitLoss of:MGGitDangerBranch];
        loss.names = @[Short(created)];
        loss.commits = [self onlyIn:@[Whole(created, Heads)] kept:[self commit:first ?: @"HEAD"]];
        if (loss.commits.count) return loss;
    }
    NSString *tree = first ? [self commit:first] : nil;
    NSArray *files = _o.paths ?: tree ? [_o.plain subarrayWithRange:NSMakeRange(1, _o.plain.count - 1)] : _o.plain;
    if (isSwitch || created || [_o has:@"bdt" or:@"--orphan --detach --track"]) files = @[];
    // The branch of a server with this name is meant when there is no such file.
    else if (!_o.paths && !tree && _o.plain.count == 1 && !Exists(MGJoined(_folder, first)) && [first rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?:["]].location == NSNotFound) files = @[];
    if ([_o has:@"" or:@"--pathspec-from-file"]) return [MGGitLoss unknown:MGGitDangerDiscard];
    if (files.count) return [self take:files from:tree];
    if (!isForced) return nil;
    MGGitLoss *loss = [MGGitLoss of:MGGitDangerDiscard];
    loss.files = [self changedFrom:@"HEAD" within:nil];
    if (tree) loss.covered = [self coveredBy:tree within:nil];
    if (created && [self exists:Whole(created, Heads)]) {
        loss.names = @[Short(created)];
        loss.commits = [self onlyIn:@[Whole(created, Heads)] kept:tree ?: [self commit:@"HEAD"]];
    }
    return [self discard:loss];
}

/// Files that are taken from a commit, or without one from what is prepared.
- (MGGitLoss *)take:(NSArray<NSString *> *)paths from:(NSString *)tree {
    MGGitLoss *loss = [MGGitLoss of:MGGitDangerDiscard];
    if (!tree) loss.files = [self changedFrom:nil within:paths];
    else {
        NSSet *different = [NSSet setWithArray:[self changedFrom:tree within:paths]];
        loss.files = [[self changedFrom:@"HEAD" within:paths] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *path, NSDictionary *bindings) { return [different containsObject:path]; }]];
        loss.covered = [self coveredBy:tree within:paths];
    }
    return [self discard:loss];
}

- (MGGitLoss *)restore {
    BOOL isStaged = [_o has:@"S" or:@"--staged"];
    if (isStaged && ![_o has:@"W" or:@"--worktree"]) return nil;
    if ([_o has:@"" or:@"--pathspec-from-file"]) return [MGGitLoss unknown:MGGitDangerDiscard];
    NSArray *files = Plus(_o.plain, _o.paths);
    if (!files.count) return nil;
    NSString *source = [_o value:@"-s --source"] ?: isStaged ? @"HEAD" : nil;
    return [self take:files from:source ? [self commit:source] ?: source : nil];
}

- (MGGitLoss *)clean {
    MGGitAnswer *setting = [[_git ask:MGWords(@"config --type=bool --get clean.requireForce")] answer:nil];
    BOOL needsForce = ![MGTrimmed(MGUTF8(setting.output) ?: @"") isEqualToString:@"false"];
    if ([_o has:@"n" or:@"--dry-run"] || (needsForce && ![_o has:@"f" or:@"--force"])) return nil;
    MGGitLoss *loss = [MGGitLoss final:MGGitDangerClean];
    loss.isUnknown = [_o has:@"q" or:@"--quiet"];
    NSMutableArray *files = [NSMutableArray array];
    // With --quiet nothing is listed.
    for (NSString *line in MGSplit(MGUTF8([self ask:@"-c core.quotePath=false clean -n" with:_typed.rest]) ?: @"", @"\n", NSUIntegerMax)) {
        NSString *name = MGAfter(line, @"Would remove ");
        if (!name) continue;
        name = Unquoted(name);
        NSString *path = name ? MGJoined(_folder, name) : nil;
        // Only names; a link on the way stays what it is.
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *part in path.pathComponents) if ([part isEqualToString:@".."]) [parts removeLastObject]; else if (![part isEqualToString:@"."]) [parts addObject:part];
        NSString *file = MGAfter([NSString pathWithComponents:parts], [_root stringByAppendingString:@"/"]);
        if (file.length) [files addObject:file];
        else loss.isUnknown = YES;
    }
    loss.files = files;
    return loss.isSomething ? loss : nil;
}

- (MGGitLoss *)rm {
    if ([_o has:@"n" or:@"--cached --dry-run"] || _problem) return nil;
    // Where Git refuses, there is nothing to ask about.
    NSError *problem;
    MGGitAnswer *trial = [[_git call:Plus(Plus(_typed.before, @[@"rm", @"-n"]), _typed.rest) within:_folder] answer:&problem];
    if (!trial) _problem = problem;
    if (!trial || trial.code) return nil;
    if ([_o has:@"" or:@"--pathspec-from-file"]) return [MGGitLoss unknown:MGGitDangerRemove];
    MGGitLoss *loss = [MGGitLoss of:MGGitDangerRemove];
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *path in MGParts([self ask:@"ls-files -z --full-name --" with:Plus(_o.plain, _o.paths)])) if (Exists(MGJoined(_root, path))) [files addObject:path];
    loss.files = files;
    return files.count ? loss : nil;
}

- (MGGitLoss *)rebase {
    BOOL isRoot = [_o has:@"" or:@"--root"];
    NSUInteger second = isRoot ? 0 : 1;
    NSString *head = [self commit:_o.plain.count > second ? _o.plain[second] : @"HEAD"], *to = isRoot ? nil : [self commit:_o.plain.firstObject ?: @"@{upstream}"];
    if (!head || (!isRoot && !to)) return nil;
    // Nothing is written anew when the branch stands on the other one already.
    if (to && ![_o has:@"f" or:@"--force-rebase --no-ff --onto"] && [[_git commonOf:to and:head error:nil] isEqualToString:to]) return nil;
    MGGitLoss *loss = [self leaving:head for:to loss:[MGGitLoss of:MGGitDangerRewrite]];
    return loss.sent ? loss : nil;
}

- (MGGitLoss *)stash {
    NSString *what = _o.plain.firstObject;
    if (_problem || !([what isEqualToString:@"clear"] || [what isEqualToString:@"drop"])) return nil;
    NSError *problem;
    NSArray *all = [[_git shelved:&problem] valueForKeyPath:@"commit.subject"];
    if (!all) { _problem = problem; return nil; }
    MGGitLoss *loss = [MGGitLoss of:MGGitDangerStash];
    if ([what isEqualToString:@"drop"]) {
        NSString *which = _o.plain.count > 1 ? _o.plain[1] : @"0";
        which = MGBefore(MGAfter(which, @"stash@{"), @"}") ?: which;
        NSUInteger number = (NSUInteger)which.integerValue;
        if (![which isEqualToString:[NSString stringWithFormat:@"%lu", (unsigned long)number]]) return [MGGitLoss unknown:MGGitDangerStash];   // such as "stash@{yesterday}"
        all = number < all.count ? @[all[number]] : @[];
    }
    loss.names = all;
    return all.count ? loss : nil;
}

- (NSArray<NSString *> *)there:(NSArray<NSString *> *)names under:(NSString *)under {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in names) if ([self exists:Whole(name, under)]) [all addObject:Whole(name, under)];
    return all;
}

- (MGGitLoss *)tag {
    BOOL isDeleted = [_o has:@"d" or:@"--delete"], isMoved = [_o has:@"f" or:@"--force"];
    if (!(isDeleted || isMoved) || !_o.plain.count) return nil;
    NSArray *names = [self there:isDeleted ? _o.plain : @[_o.plain[0]] under:Tags];
    MGGitLoss *loss = [MGGitLoss of:MGGitDangerTag];
    loss.names = Shorts(names);
    loss.commits = [self onlyIn:names kept:isDeleted ? nil : [self commit:_o.plain.count > 1 ? _o.plain[1] : @"HEAD"]];
    return (isDeleted && names.count) || loss.commits.count ? loss : nil;
}

- (MGGitLoss *)branch {
    // What is remembered of a server comes back with the next fetch.
    if ([_o has:@"r" or:@"--remotes"] || !_o.plain.count) return nil;
    BOOL isForced = [_o has:@"f" or:@"--force"], isDeleted = MGHas(_o.letters, @"D") || (isForced && [_o has:@"d" or:@"--delete"]);
    NSArray *names = @[];
    NSString *kept = nil;
    if (isDeleted) names = _o.plain;
    else if ([_o has:@"MC" or:@""] || (isForced && [_o has:@"mc" or:@"--move --copy"])) {
        names = @[_o.plain.lastObject];
        kept = [self commit:_o.plain.count > 1 ? _o.plain[0] : @"HEAD"];   // the one that takes the name stays
    } else if (isForced && ![_o has:@"dl" or:@"--delete --list"]) {
        names = @[_o.plain[0]];
        kept = [self commit:_o.plain.count > 1 ? _o.plain[1] : @"HEAD"];
    }
    names = [self there:names under:Heads];
    MGGitLoss *loss = [MGGitLoss of:MGGitDangerBranch];
    loss.names = Shorts(names);
    loss.commits = [self onlyIn:names kept:kept];
    return (isDeleted && names.count) || loss.commits.count ? loss : nil;
}

- (MGGitLoss *)push {
    MGGitConfig *config = _git.place.config;
    NSString *present = _git.branch, *remote = _o.plain.firstObject ?: [_o value:@"--repo"] ?: [config remoteFor:present] ?: @"";
    BOOL isLease = NO;
    for (NSString *name in _o.names) isLease = isLease || MGAfter(name, @"--force-w");
    BOOL isForced = [_o has:@"f" or:@"--force"] || isLease;
    BOOL isMirror = [_o has:@"" or:@"--mirror"], isWhole = isMirror || [_o has:@"" or:@"--prune"], isDeleted = [_o has:@"d" or:@"--delete"];
    BOOL isUnknown = ![config.remotes containsObject:remote];
    NSString *known = [NSString stringWithFormat:@"refs/remotes/%@/", remote];
    NSMutableArray<NSString *> *heads = [NSMutableArray array], *there = [NSMutableArray array];
    for (NSString *name in MGSplit(MGUTF8([self run:[_git ask:@[@"for-each-ref", @"--format=%(refname)", known, Heads]]]) ?: @"", @"\n", NSUIntegerMax)) {
        if (MGAfter(name, Heads)) [heads addObject:MGAfter(name, Heads)];
        else if (MGAfter(name, known) && !MGBefore(name, @"/HEAD")) [there addObject:MGAfter(name, known)];
    }
    // What goes where: [name on the server, commit here].
    NSMutableArray<NSArray<NSString *> *> *moves = [NSMutableArray array];
    NSMutableArray<NSString *> *gone = [NSMutableArray array];
    void (^move)(NSString *, NSString *) = ^(NSString *from, NSString *to) { [moves addObject:@[to, [self commit:from] ?: @""]]; };
    for (NSUInteger i = 1; i < _o.plain.count; i++) {
        NSString *word = _o.plain[i], *plus = MGAfter(word, @"+"), *from, *to;
        BOOL moving = isForced || plus;
        word = plus ?: word;
        if (MGHas(word, @"*")) isUnknown = YES;
        if (MGCut(word, @":", NO, &from, &to)) {
            if (!from.length) { if (to.length) [gone addObject:to]; }
            else if (moving && !isDeleted) move(from, to);
        } else if (isDeleted) [gone addObject:word];
        else if (moving) move(word, [word isEqualToString:@"HEAD"] ? present : word);
    }
    if (isWhole) for (NSString *name in there) if (![heads containsObject:name]) [gone addObject:name];
    if (isMirror || (isForced && [_o has:@"" or:@"--all --branches"])) for (NSString *head in heads) move([Heads stringByAppendingString:head], head);
    else if (isForced && _o.plain.count < 2 && !isWhole && present.length) {
        NSString *itsRemote, *name;
        BOOL follows = [config upstreamOf:present remote:&itsRemote name:&name] && [itsRemote isEqualToString:remote];
        move(@"HEAD", follows ? name : present);
    }
    BOOL isDeleting = gone.count || isMirror;
    if (!isDeleting && !moves.count) return isUnknown && (isForced || isWhole) ? [MGGitLoss unknown:MGGitDangerForce] : nil;

    MGGitLoss *loss = [MGGitLoss final:isDeleting ? MGGitDangerServerDelete : MGGitDangerForce];
    NSString *(^clean)(NSString *) = ^(NSString *name) { return MGAfter(name, Heads) ?: name; };
    NSString *(^tracked)(NSString *) = ^(NSString *name) { return [known stringByAppendingString:clean(name)]; };
    NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet], *ends = [NSMutableOrderedSet orderedSet], *touched = [NSMutableOrderedSet orderedSet];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *name in gone) {
        [names addObject:Short(name)];
        [touched addObject:clean(name)];
        NSString *end = [self commit:tracked(name)];
        if (end) [ends addObject:end];
    }
    for (NSArray<NSString *> *one in moves) {
        if (!isDeleting) [names addObject:Short(one[0])];
        [touched addObject:clean(one[0])];
        if (one[1].length) [kept addObject:one[1]];
        NSString *end = [self commit:tracked(one[0])];
        // Nothing is known about a branch that was never fetched; with a lease Git finds out itself.
        if (!end) isUnknown = isUnknown || !isLease;
        else if (![end isEqualToString:one[1]]) [ends addObject:end];
    }
    // The other branches of the server still lead to their commits after the command.
    for (NSString *name in there) if (![touched containsObject:name]) [kept addObject:tracked(name)];
    loss.names = names.array; loss.ends = ends.array; loss.isUnknown = isUnknown;
    if (ends.count) loss.commits = [self log:Plus(Plus(ends.array, @[@"--not"]), kept)];
    // With a lease Git itself makes sure that nothing unseen gets lost.
    return isDeleting || loss.commits.count || !isLease ? loss : nil;
}
@end

@implementation MGGit (Losses)

- (MGGitLoss *)lossOf:(MGGitTyped *)typed within:(NSString *)folder error:(NSError **)error {
    if (typed.isHelp) return nil;
    MGGitJudge *judge = [[MGGitJudge alloc] initWith:self typed:typed folder:folder];
    MGGitLoss *loss = [judge judge];
    NSError *problem = judge->_problem;
    if (!problem) return loss;
    // The question of trust goes on; whatever else went wrong, nobody knows.
    if (problem.code != MGGitNotTrusted || ![problem.domain isEqualToString:MGGitDomain]) return [MGGitLoss unknown:MGGitDangerUnknown];
    if (error) *error = problem;
    return nil;
}

- (NSString *)copyOfChanges {
    MGGitCall *call = [self act:MGWords(@"-c commit.gpgsign=false stash create")];
    call.surroundings = MGGitOwnName();
    MGGitAnswer *answer = [call answer:nil];
    NSString *copy = answer && !answer.code ? MGTrimmed(MGUTF8(answer.output)) : @"";
    if (!copy.length) return nil;
    // Whether it really has everything.
    MGGitAnswer *differs = [[self ask:@[@"diff", @"--quiet", @"--no-ext-diff", @"--ignore-submodules=all", copy, @"--"]] answer:nil];
    return differs && !differs.code ? copy : nil;
}
@end
