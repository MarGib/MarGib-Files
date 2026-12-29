#import "MGGitSuggest.h"
#import "MGGitShelf.h"
#import "MGLocalization.h"
#import <stdatomic.h>

const NSUInteger MGGitMostSuggestions = 8;
static BOOL OneOf(NSString *word, NSString *all) { return [MGWords(all) containsObject:word]; }

@implementation MGGitTypingAt
+ (instancetype)in:(NSString *)text {
    MGGitTypingAt *t = [self new];
    // The start of the last word, outside of quotation marks.
    NSUInteger end = text.length, start = end;
    NSMutableString *word = [NSMutableString string];
    unichar quote = 0;
    BOOL isWord = NO;
    for (NSUInteger i = 0; i < end; i++) {
        unichar c = [text characterAtIndex:i];
        if (!quote && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c]) { isWord = NO; start = end; word.string = @""; continue; }
        if (!isWord) { isWord = YES; start = i; }
        if (c == quote) quote = 0;
        else if (!quote && (c == '\'' || c == '"')) quote = c;
        else if (c == '\\' && quote != '\'') { if (++i < end) [word appendFormat:@"%C", [text characterAtIndex:i]]; }
        else [word appendFormat:@"%C", c];
    }
    t->_start = start; t->_word = word; t->_command = @"";
    NSString *earlier = [text substringToIndex:start];
    NSArray<NSString *> *before = MGGitWordsIn(earlier, NULL) ?: @[];
    NSUInteger at = 0;
    while (at < before.count && [before[at] hasPrefix:@"-"]) at++;
    if (at == before.count) {
        // At the beginning the habit is no command yet.
        BOOL isHabit = !MGTrimmed(earlier).length && [word isEqualToString:@"git"];
        t->_wanted = isHabit || [word hasPrefix:@"-"] ? MGGitWantsNothing : MGGitWantsCommand;
        return t;
    }
    NSString *command = t->_command = before[at];
    MGGitOptions *o = [MGGitOptions of:[before subarrayWithRange:NSMakeRange(at + 1, before.count - at - 1)] command:command];
    t->_isAfterDashes = o.paths != nil;
    t->_wanted = o.paths ? MGGitWantsFile : [word hasPrefix:@"-"] ? MGGitWantsOption
        : OneOf(command, @"switch merge rebase branch cherry-pick") ? MGGitWantsBranch
        : OneOf(command, @"checkout log diff show reset revert tag") ? MGGitWantsVersion
        : OneOf(command, @"push fetch pull") ? (o.plain.count ? MGGitWantsServerBranch : MGGitWantsServer)
        : [command isEqualToString:@"stash"] && OneOf(o.plain.firstObject ?: @"", @"apply pop drop show") ? MGGitWantsShelved
        : OneOf(command, @"add restore rm mv blame commit") ? MGGitWantsFile : MGGitWantsNothing;
    return t;
}
@end

@implementation MGGitSuggestion
- (instancetype)initWith:(MGGitSort)sort name:(NSString *)name about:(NSString *)about time:(time_t)time found:(NSRange)found line:(NSString *)line {
    self = [super init];
    _sort = sort; _name = name; _about = about; _time = time; _found = found; _line = line;
    return self;
}
@end

/// What the most used commands are for, in the order of MGGitCommon.
static NSArray<NSString *> *Commands(void) {
    return @[L(@"show what has changed|git"), L(@"show the history|git"), L(@"show the differences line by line|git"), L(@"choose files for the next commit|git"), L(@"record the chosen changes|git"),
             L(@"send commits to the server|git"), L(@"get commits and take them over|git"), L(@"look what is new on the server|git"), L(@"change to another branch|git"),
             L(@"list, create or delete branches|git"), L(@"change to a branch or bring files back|git"), L(@"take over the work of a branch|git"), L(@"bring back files as they were|git"),
             L(@"put changes aside for later|git"), L(@"show a commit or a file in a version|git"), L(@"move commits onto another branch|git"), L(@"move the branch to another commit|git"),
             L(@"undo a commit with a new one|git"), L(@"mark a version|git"), L(@"show who changed each line|git"), L(@"take over single commits|git"), L(@"list or change servers|git"),
             L(@"delete files that Git does not know|git"), L(@"delete files, also from Git|git"), L(@"rename or move a file|git"), L(@"search in the files of the repository|git"),
             L(@"show where branches have been|git"), L(@"find the commit that broke something|git"), L(@"read or change settings|git"), L(@"more working folders for one repository|git")];
}
/// The most used options of a command: name, words, name, words.
static NSArray<NSString *> *Options(NSString *command) {
    NSString *files = L(@"with changed files|git"), *names = L(@"only names of files|git"), *discard = L(@"throw changes away|git"), *begin = L(@"go back to where it began|git"), *tags = L(@"with all tags|git");
    return @{
        @"status": @[@"--short", L(@"only one line for each file|git"), @"--branch", L(@"with the branch and its distance|git"), @"--ignored", L(@"with ignored files|git")],
        @"log": @[@"--oneline", L(@"one line for each commit|git"), @"--graph", L(@"with lines for the branches|git"), @"--all", L(@"of all branches|git"), @"--stat", files,
                  @"--patch", L(@"with all differences|git"), @"--author=", L(@"only of one person|git"), @"--since=", L(@"only from a date on|git"), @"--grep=", L(@"with a word in the description|git"),
                  @"--follow", L(@"also from before a file was renamed|git")],
        @"show": @[@"--stat", files, @"--name-only", names],
        @"diff": @[@"--staged", L(@"of what is prepared for the commit|git"), @"--stat", files, @"--name-only", names, @"--word-diff", L(@"word by word|git"),
                   @"--ignore-all-space", L(@"without differences in spaces|git")],
        @"add": @[@"--all", L(@"all changes, also deleted files|git"), @"--update", L(@"only files that Git knows|git"), @"--dry-run", L(@"only show what would happen|git")],
        @"commit": @[@"--message=", L(@"with this description|git"), @"--all", L(@"all changes in known files|git"), @"--amend", L(@"correct the last commit|git"), @"--no-edit", L(@"keep the description|git")],
        @"push": @[@"--set-upstream", L(@"remember the branch of the server|git"), @"--force-with-lease", L(@"write over, unless there is something new|git"),
                   @"--force", L(@"write over whatever is there|git"), @"--tags", tags, @"--delete", L(@"delete a branch on the server|git")],
        @"pull": @[@"--rebase", L(@"own commits on top|git"), @"--ff-only", L(@"only if there is nothing to join|git")],
        @"fetch": @[@"--all", L(@"from all servers|git"), @"--prune", L(@"forget branches that were deleted there|git"), @"--tags", tags],
        @"switch": @[@"--create", L(@"create a branch and change to it|git"), @"--detach", L(@"look at a version without a branch|git"), @"--discard-changes", discard],
        @"checkout": @[@"--force", discard],
        @"branch": @[@"--all", L(@"with branches of the server|git"), @"--delete", L(@"delete a branch that is taken over|git"), @"--move", L(@"rename a branch|git"),
                     @"--merged", L(@"only those that are taken over|git")],
        @"merge": @[@"--no-ff", L(@"always with a commit of its own|git"), @"--squash", L(@"as one change that is not recorded yet|git"), @"--abort", begin],
        @"rebase": @[@"--continue", L(@"go on after solving conflicts|git"), @"--abort", begin, @"--onto", L(@"onto another commit|git")],
        @"restore": @[@"--staged", L(@"take out of the next commit|git"), @"--source=", L(@"from another version|git")],
        @"reset": @[@"--soft", L(@"keep files and what is prepared|git"), @"--mixed", L(@"keep files|git"), @"--hard", discard],
        @"stash": @[@"--include-untracked", L(@"with new files|git")],
        @"tag": @[@"--delete", L(@"delete a tag|git"), @"--list", L(@"only show|git")],
        @"clean": @[@"--dry-run", L(@"only show what would happen|git")],
        @"rm": @[@"--cached", L(@"only from Git, the file stays|git")],
    }[command];
}

/// Collects what fits. Hits at the beginning of a name come first, otherwise the order stays.
@interface MGGitCollected : NSObject {
@public
    NSString *text;
    MGGitTypingAt *at;
    NSMutableArray<MGGitSuggestion *> *first, *others;
}
@end
@implementation MGGitCollected
- (BOOL)isFull { return first.count >= MGGitMostSuggestions; }
- (void)add:(MGGitSort)sort :(NSString *)name :(NSString *)about :(time_t)time {
    if (self.isFull) return;   // more would never be seen
    NSString *word = at.word;
    NSRange found = word.length ? [name rangeOfString:word options:NSCaseInsensitiveSearch | NSLiteralSearch] : NSMakeRange(0, 0);
    // The very same thing helps nobody.
    if (found.location == NSNotFound || (sort != MGGitSortCommand && [name isEqualToString:word])) return;
    NSMutableArray<MGGitSuggestion *> *list = found.location ? others : first;
    if (list.count >= MGGitMostSuggestions) return;
    NSString *dashes = sort == MGGitSortFile && !at.isAfterDashes && [name hasPrefix:@"-"] ? @"-- " : @"";
    NSString *line = [NSString stringWithFormat:@"%@%@%@%@", [text substringToIndex:at.start], dashes, MGGitQuoted(name), [name hasSuffix:@"="] ? @"" : @" "];
    for (MGGitSuggestion *s in list) if ([s.line isEqualToString:line]) return;
    [list addObject:[[MGGitSuggestion alloc] initWith:sort name:name about:about time:time found:found line:line]];
}
- (NSArray<MGGitSuggestion *> *)all {
    NSArray *all = [first arrayByAddingObjectsFromArray:others];
    return all.count > MGGitMostSuggestions ? [all subarrayWithRange:NSMakeRange(0, MGGitMostSuggestions)] : all;
}
@end

@implementation MGGitSuggester {
    MGGit *_git;
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *_options;
    NSString *_folder;       // of the files
    NSData *_files, *_small;   // their names with a zero byte after each, and the same in small letters
    NSArray<NSString *> *_shelf;
    atomic_bool _isOld;
}
@synthesize names = _names;

- (instancetype)initWithGit:(MGGit *)git {
    self = [super init];
    _git = git;
    _options = [NSMutableDictionary dictionary];
    return self;
}
- (void)forget { atomic_store(&_isOld, true); }
- (void)check { if (atomic_exchange(&_isOld, false)) { _files = nil; _shelf = nil; } }

- (MGGitNames *)names { if (!_names) _names = [_git names:nil]; return _names; }

- (void)readFilesIn:(NSString *)folder {
    [self check];
    if (_files && [_folder isEqualToString:folder]) return;
    _folder = folder;
    _files = [[_git call:MGWords(@"ls-files -z") within:folder] run:nil] ?: NSData.data;
    _small = [([[NSString alloc] initWithData:_files encoding:NSUTF8StringEncoding].lowercaseString ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    if (!_small.length) _small = _files;   // a name that is no Unicode
}

/// A path as it is typed in a folder. Both begin at the folder of the repository.
static NSString *From(NSString *folder, NSString *path) {
    NSArray<NSString *> *a = folder.length ? folder.pathComponents : @[], *b = path.pathComponents;
    NSUInteger shared = 0;
    while (shared < a.count && shared < b.count && [a[shared] isEqualToString:b[shared]]) shared++;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSUInteger i = shared; i < a.count; i++) [parts addObject:@".."];
    [parts addObjectsFromArray:[b subarrayWithRange:NSMakeRange(shared, b.count - shared)]];
    return [parts componentsJoinedByString:@"/"];
}

- (void)addFiles:(MGGitCollected *)list within:(NSString *)folder {
    NSString *within = [_git.place relative:folder] ?: @"", *about = L(@"changed|git");
    for (NSString *path in self.changed) [list add:MGGitSortFile :From(within, path) :about :0];
    if (list.isFull) return;
    [self readFilesIn:folder];
    // There can be very many, so only names that fit become objects.
    const char *word = list->at.word.lowercaseString.UTF8String, *name = _files.bytes, *end = name + _files.length, *small = _small.bytes, *last = small + _small.length;
    size_t length = strlen(word);
    NSUInteger elsewhere = 0;
    while (name < end && small < last && !list.isFull) {
        const char *stop = memchr(name, 0, end - name) ?: end, *halt = memchr(small, 0, last - small) ?: last;
        const char *hit = length ? memmem(small, halt - small, word, length) : small;
        if (hit && (hit == small || elsewhere++ < MGGitMostSuggestions * 2)) {
            NSString *found = [[NSString alloc] initWithBytes:name length:stop - name encoding:NSUTF8StringEncoding];
            if (found) [list add:MGGitSortFile :found :nil :0];
        }
        name = stop + 1;
        small = halt + 1;
    }
}

- (NSArray<MGGitSuggestion *> *)suggest:(NSString *)text within:(NSString *)folder {
    [self check];
    MGGitCollected *list = [MGGitCollected new];
    MGGitTypingAt *at = [MGGitTypingAt in:text];
    list->text = text; list->at = at;
    list->first = [NSMutableArray array]; list->others = [NSMutableArray array];
    NSString *command = at.command;
    NSArray<NSString *> *options = at.wanted >= MGGitWantsOption && at.wanted <= MGGitWantsVersion ? Options(command) : nil;
    NSArray<MGGitBranch *> *references = self.references;
    void (^add)(MGGitBranch *, NSString *) = ^(MGGitBranch *b, NSString *name) {
        [list add:b.kind == MGGitHere ? MGGitSortBranch : b.kind == MGGitTag ? MGGitSortTag : MGGitSortServerBranch :name :b.author :b.time];
    };
    switch (at.wanted) {
        case MGGitWantsNothing: break;
        case MGGitWantsCommand: {
            NSArray<NSString *> *common = MGGitCommon(), *words = Commands();
            NSMutableOrderedSet<NSString *> *all = [NSMutableOrderedSet orderedSetWithArray:common];
            for (NSArray *more in @[self.names.aliases ?: @[], _names.shown ?: @[], _names.others ?: @[]]) [all addObjectsFromArray:more];
            [all removeObject:@""];
            NSDictionary<NSString *, NSNumber *> *counts = self.counts;
            NSArray<NSString *> *sorted = counts.count ? [all.array sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                return [counts[b] ?: @0 compare:counts[a] ?: @0];
            }] : all.array;
            for (NSString *name in sorted) {
                NSUInteger i = [common indexOfObject:name];
                [list add:MGGitSortCommand :name :i == NSNotFound ? nil : words[i] :0];
            }
            break;
        }
        case MGGitWantsOption:
            for (NSUInteger i = 0; i < options.count; i += 2) [list add:MGGitSortOption :options[i] :options[i + 1] :0];
            if (list.isFull) break;
            if (!_options[command]) _options[command] = [_git optionsOf:command names:self.names];
            for (NSString *name in _options[command]) if ([at.word hasPrefix:@"--no"] || ![name hasPrefix:@"--no-"]) [list add:MGGitSortOption :name :nil :0];
            break;
        case MGGitWantsBranch: case MGGitWantsVersion: {
            NSMutableSet *here = [NSMutableSet set];
            for (MGGitBranch *b in references) if (b.kind == MGGitHere) { [here addObject:b.name]; add(b, b.name); }
            // Git finds a branch of the server by its name alone when it is changed to.
            BOOL changes = OneOf(command, @"switch checkout");
            for (MGGitBranch *b in references) if (b.kind == MGGitThere) add(b, changes && ![here containsObject:b.name] ? b.name : b.shown);
            if (at.wanted == MGGitWantsVersion) {
                for (MGGitBranch *b in references) if (b.kind == MGGitTag) add(b, b.name);
                if (at.word.length && OneOf(command, @"checkout log diff show")) [self addFiles:list within:folder];
            }
            // After the few branches that fit there is room for the most used options, which come before the word.
            NSMutableArray *all = list.all.mutableCopy;
            NSString *before = [text substringToIndex:at.start];
            for (NSUInteger i = 0; i < options.count && all.count < MGGitMostSuggestions / 2 && !MGHas(before, options[i]); i += 2)
                [all addObject:[[MGGitSuggestion alloc] initWith:MGGitSortOption name:options[i] about:options[i + 1] time:0 found:NSMakeRange(0, 0)
                                                            line:[NSString stringWithFormat:@"%@%@ %@", before, options[i], [text substringFromIndex:at.start]]]];
            return all;
        }
        case MGGitWantsServer: {
            MGGitConfig *config = _git.place.config;
            for (NSString *name in config.remotes) [list add:MGGitSortServer :name :[config addressOfRemote:name].name :0];
            break;
        }
        case MGGitWantsServerBranch: {
            MGGitKind kind = [command isEqualToString:@"push"] ? MGGitHere : MGGitThere;
            for (MGGitBranch *b in references) if (b.kind == kind) add(b, b.name);
            break;
        }
        case MGGitWantsShelved:
            if (!_shelf) _shelf = [[_git shelved:nil] valueForKeyPath:@"commit.subject"];
            for (NSUInteger i = 0; i < _shelf.count; i++) [list add:MGGitSortShelved :[NSString stringWithFormat:@"stash@{%lu}", (unsigned long)i] :_shelf[i] :0];
            break;
        case MGGitWantsFile: [self addFiles:list within:folder]; break;
    }
    return list.all;
}
@end
