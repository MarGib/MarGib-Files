#import "MGGitTyped.h"

NSArray<NSString *> *MGGitWordsIn(NSString *text, unichar *sign) {
    NSMutableArray *words = [NSMutableArray array];
    NSMutableString *word = nil;
    text = MGTrimmed(text);
    if (sign) *sign = 0;
    NSUInteger end = text.length;
    unichar quote = 0;
    for (NSUInteger i = 0; i < end; i++) {
        unichar c = [text characterAtIndex:i];
        if (!quote && [NSCharacterSet.whitespaceCharacterSet characterIsMember:c]) {
            if (word) [words addObject:word];
            word = nil;
            continue;
        }
        if (!quote && c < 128 && strchr("|><;&$`\n\r", c)) { if (sign) *sign = c; return nil; }
        if (!word) word = [NSMutableString string];
        if (c == quote || (!quote && (c == '\'' || c == '"'))) { quote = quote ? 0 : c; continue; }
        if (c == '\\' && quote != '\'') {
            if (++i == end) return nil;
            c = [text characterAtIndex:i];
            // Between double quotation marks only these lose their meaning.
            if (quote && !(c < 128 && strchr("\"\\$`", c))) [word appendString:@"\\"];
        }
        [word appendFormat:@"%C", c];
    }
    if (quote) return nil;
    if (word) [words addObject:word];
    if ([words.firstObject isEqualToString:@"git"]) [words removeObjectAtIndex:0];
    return words;
}

NSString *MGGitQuoted(NSString *word) {
    static NSCharacterSet *special;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *plain = NSCharacterSet.alphanumericCharacterSet.mutableCopy;
        [plain addCharactersInString:@"-_./:@%+=,^~{}#[]*?!"];
        special = plain.invertedSet;
    });
    if (word.length && [word rangeOfCharacterFromSet:special].location == NSNotFound) return word;
    return [NSString stringWithFormat:@"'%@'", [word stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''" options:NSLiteralSearch range:NSMakeRange(0, word.length)]];
}

#pragma mark - Options

/// Options that are followed by a word of their own: the short ones, and the long ones.
static NSArray<NSString *> *WithWord(NSString *command) {
    static NSDictionary<NSString *, NSArray *> *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *paths = @[@"", @"--pathspec-from-file --chmod"], *join = @[@"mFsX", @"--message --file --strategy --strategy-option --cleanup --into-name"],
                *pick = @[@"msX", @"--mainline --strategy --strategy-option --cleanup"];
        all = @{ @"commit": @[@"mFCct", @"--message --file --author --date --template --reuse-message --reedit-message --fixup --squash --trailer --cleanup"],
            @"clean": @[@"e", @"--exclude"], @"push": @[@"o", @"--push-option --repo --receive-pack --exec"], @"checkout": @[@"bB", @"--orphan --conflict --pathspec-from-file"],
            @"switch": @[@"cC", @"--create --force-create --orphan --conflict"], @"restore": @[@"s", @"--source --conflict --pathspec-from-file"],
            @"reset": paths, @"rm": paths, @"add": paths, @"branch": @[@"u", @"--set-upstream-to --sort --format --points-at"],
            @"tag": @[@"mFu", @"--message --file --local-user --sort --format --cleanup"], @"rebase": @[@"sXxC", @"--onto --strategy --strategy-option --exec --whitespace"],
            @"merge": join, @"pull": join, @"revert": pick, @"cherry-pick": pick, @"stash": @[@"m", @"--message --pathspec-from-file"], @"notes": @[@"mFCc", @"--ref --message --file"] };
    });
    return all[command] ?: @[@"", @""];
}

/// Whether `typed` stands for one of the names.
static BOOL Means(NSString *typed, NSArray<NSString *> *names) {
    for (NSString *name in names) if ([name isEqualToString:typed] || (typed.length > 2 && MGAfter(name, typed))) return YES;
    return NO;
}

@implementation MGGitOptions {
    NSMutableArray<NSArray<NSString *> *> *_values;
}

+ (instancetype)of:(NSArray<NSString *> *)words command:(NSString *)command {
    MGGitOptions *o = [self new];
    NSArray<NSString *> *known = WithWord(command), *longOnes = MGWords(known[1]);
    NSMutableArray *plain = [NSMutableArray array], *names = [NSMutableArray array];
    NSMutableString *letters = [NSMutableString string];
    o->_values = [NSMutableArray array];
    for (NSUInteger i = 0; i < words.count; i++) {
        NSString *word = words[i], *name, *value;
        if ([word isEqualToString:@"--"]) { o->_paths = [words subarrayWithRange:NSMakeRange(i + 1, words.count - i - 1)]; break; }
        if (MGAfter(word, @"--")) {
            [names addObject:word];
            if (MGCut(word, @"=", NO, &name, &value)) [o->_values addObject:@[name, value]];
            else if ([longOnes containsObject:word] && i + 1 < words.count) [o->_values addObject:@[word, words[++i]]];
        } else if (word.length > 1 && MGAfter(word, @"-")) {
            for (NSUInteger k = 1; k < word.length; k++) {
                NSString *letter = [word substringWithRange:NSMakeRange(k, 1)];
                [letters appendString:letter];
                if (!MGHas(known[0], letter)) continue;
                NSString *rest = [word substringFromIndex:k + 1];
                [o->_values addObject:@[[@"-" stringByAppendingString:letter], rest.length ? rest : ++i < words.count ? words[i] : @""]];
                break;
            }
        } else [plain addObject:word];
    }
    o->_plain = plain; o->_names = names; o->_letters = letters;
    return o;
}

- (BOOL)has:(NSString *)letters or:(NSString *)names {
    for (NSUInteger i = 0; i < _letters.length; i++) if (MGHas(letters, [_letters substringWithRange:NSMakeRange(i, 1)])) return YES;
    NSArray *all = _names.count ? MGWords(names) : nil;
    for (NSString *typed in _names) if (Means(MGSplit(typed, @"=", 2)[0], all)) return YES;
    return NO;
}
- (NSString *)value:(NSString *)names {
    for (NSArray<NSString *> *pair in _values.reverseObjectEnumerator) if (Means(pair[0], MGWords(names))) return pair[1];
    return nil;
}
@end

#pragma mark - Commands

@implementation MGGitTyped
- (instancetype)initWith:(NSArray<NSString *> *)words name:(NSUInteger)at {
    self = [super init];
    _before = [words subarrayWithRange:NSMakeRange(0, at)];
    _name = at < words.count ? words[at] : @"";
    _rest = at < words.count ? [words subarrayWithRange:NSMakeRange(at + 1, words.count - at - 1)] : @[];
    _options = [MGGitOptions of:_rest command:_name];
    return self;
}
- (BOOL)isHelp { return [_rest.firstObject isEqualToString:@"--help"] || [_rest isEqual:@[@"-h"]]; }
- (NSArray *)words { return [[_before arrayByAddingObjectsFromArray:_name.length ? @[_name] : @[]] arrayByAddingObjectsFromArray:_rest]; }
@end

/// Whether a command would open an editor, ask something or start another program.
static MGGitVerdict Terminal(MGGitTyped *typed) {
    if (typed.isHelp) return MGGitVerdictRun;
    NSString *name = typed.name, *first = typed.options.plain.firstObject ?: @"";
    MGGitOptions *o = typed.options;
    BOOL (^is)(NSString *) = ^BOOL(NSString *names) { return [MGWords(names) containsObject:name]; };
    BOOL (^does)(NSString *) = ^BOOL(NSString *words) { return [MGWords(words) containsObject:first]; };
    BOOL isEdited = [o has:@"e" or:@"--edit"], hasWords = [o has:@"mFC" or:@"--message --file --reuse-message --no-edit --fixup"];

    if (is(@"gui gitk citool send-email imap-send instaweb daemon filter-branch shell web--browse credential cvsserver request-pull hook for-each-repo")
        || MGAfter(name, @"credential-") || MGAfter(name, @"remote-") || MGAfter(name, @"sh-")
        || (is(@"bisect") && does(@"run visualize view")) || (is(@"submodule") && does(@"foreach")) || (is(@"help") && [o has:@"w" or:@"--web"])
        || (is(@"rebase") && [o has:@"x" or:@"--exec"]) || (is(@"grep") && [o has:@"O" or:@"--open-files-in-pager"])
        || [o has:@"" or:@"--upload-pack --receive-pack --exec"] || (is(@"clone") && [o has:@"u" or:@""])) return MGGitVerdictPrograms;
    if (is(@"mergetool difftool add--interactive") || (is(@"add stage") && [o has:@"pi" or:@"--patch --interactive"]) || (is(@"commit") && [o has:@"p" or:@"--patch --interactive"])
        || (is(@"checkout restore reset stash") && [o has:@"p" or:@"--patch"]) || (is(@"clean am") && [o has:@"i" or:@"--interactive"])) return MGGitVerdictAsks;
    if ((is(@"add stage config merge pull revert cherry-pick replace") && isEdited)
        || (is(@"commit") && (isEdited || [o has:@"c" or:@"--reedit-message"] || (!hasWords && ![o has:@"" or:@"--dry-run"])))
        || (is(@"rebase") && [o has:@"i" or:@"--interactive --edit-todo"]) || (is(@"tag") && (isEdited || (!hasWords && [o has:@"asu" or:@"--annotate --sign --local-user"])))
        || (is(@"config") && does(@"edit")) || (is(@"notes") && (does(@"edit") || (does(@"add append") && ![o has:@"mFC" or:@"--message --file"])))
        || (is(@"branch") && [o has:@"" or:@"--edit-description"])) return MGGitVerdictEditor;
    return MGGitVerdictRun;
}

NSArray<NSString *> *MGGitCommon(void) {
    return MGWords(@"status log diff add commit push pull fetch switch branch checkout merge restore stash show rebase reset revert tag blame cherry-pick remote clean rm mv grep reflog bisect config worktree");
}

/// So many letters have to be changed to make one word of the other. Two in the wrong order are one mistake.
static NSUInteger Distance(NSString *a, NSString *b) {
    enum { Longest = 40 };
    NSUInteger rows[3][Longest + 1], *before = rows[0], *last = rows[1], *now = rows[2], n = b.length;
    if (a.length > Longest || n > Longest) return NSUIntegerMax;
    for (NSUInteger j = 0; j <= n; j++) last[j] = j;
    for (NSUInteger i = 1; i <= a.length; i++) {
        now[0] = i;
        unichar c = [a characterAtIndex:i - 1];
        for (NSUInteger j = 1; j <= n; j++) {
            now[j] = MIN(MIN(last[j], now[j - 1]) + 1, last[j - 1] + (c != [b characterAtIndex:j - 1]));
            if (i > 1 && j > 1 && c == [b characterAtIndex:j - 2] && [a characterAtIndex:i - 2] == [b characterAtIndex:j - 1]) now[j] = MIN(now[j], before[j - 2] + 1);
        }
        NSUInteger *free = before;
        before = last; last = now; now = free;
    }
    return last[n];
}

@implementation MGGitNames
- (instancetype)initWith:(NSArray<NSArray *> *)lists { self = [super init]; _builtin = lists[0]; _others = lists[1]; _shown = lists[2]; _aliases = lists[3]; return self; }
- (NSString *)like:(NSString *)name {
    // The beginning of a common one is as good as a slip of the finger.
    if (name.length > 2) for (NSString *one in MGGitCommon()) if ([one hasPrefix:name]) return one;
    NSUInteger least = name.length < 5 ? 2 : 3;
    NSString *best = nil;
    for (NSArray *list in @[MGGitCommon(), _aliases, _shown]) for (NSString *one in list) {
        NSUInteger distance = Distance(name, one);
        if (one.length && distance < least) { least = distance; best = one; }
    }
    return best;
}
@end

@implementation MGGit (Typed)

- (MGGitCall *)call:(NSArray<NSString *> *)arguments within:(NSString *)folder {
    MGGitCall *call = [self ask:arguments];
    call.folder = folder;
    call.top = self.place.root;
    call.notLiteral = YES;
    return call;
}

- (MGGitNames *)names:(NSError **)error {
    NSMutableArray *lists = [NSMutableArray array];
    for (NSString *what in MGWords(@"builtins others list-mainporcelain alias")) {
        NSData *output = [[self ask:@[[@"--list-cmds=" stringByAppendingString:what]]] run:error];
        if (!output) return nil;
        [lists addObject:[MGUTF8(output) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    }
    return [[MGGitNames alloc] initWith:lists];
}

- (MGGitVerdict)judge:(NSArray<NSString *> *)words names:(MGGitNames *)names typed:(MGGitTyped **)typed word:(NSString **)word like:(NSString **)like error:(NSError **)error {
    // Options before the command that change nothing but the look.
    NSArray *harmless = MGWords(@"--no-pager -P -p --paginate --literal-pathspecs --glob-pathspecs --noglob-pathspecs --icase-pathspecs --no-replace-objects --no-optional-locks --version -v --help -h");
    // An alias inside of an alias inside of an alias; Git itself ends at a circle.
    for (int depth = 0; depth < 10; depth++) {
        NSUInteger at = 0;
        for (; at < words.count && [words[at] hasPrefix:@"-"]; at++) {
            if ([harmless containsObject:words[at]]) continue;
            if (word) *word = MGSplit(words[at], @"=", 2)[0];
            return MGGitVerdictRefused;
        }
        MGGitTyped *made = [[MGGitTyped alloc] initWith:words name:at];
        if (typed) *typed = made;
        if (at == words.count) {
            for (NSString *one in MGWords(@"--version -v --help -h")) if ([words containsObject:one]) return MGGitVerdictRun;
            return MGGitVerdictNothing;
        }
        NSString *name = made.name;
        BOOL isBuiltin = [names.builtin containsObject:name];
        if (!isBuiltin) {
            MGGitAnswer *answer = [[self ask:@[@"config", @"--get", [@"alias." stringByAppendingString:name]]] answer:error];
            if (!answer) return MGGitVerdictNone;
            if (!answer.code) {
                NSString *alias = MGTrimmed(MGUTF8(answer.output));
                // Git divides it without a shell too, so such a sign is only a letter there; here it is not let through.
                NSArray *inner = [alias hasPrefix:@"!"] ? nil : MGGitWordsIn(alias, NULL);
                if (!inner) return MGGitVerdictPrograms;
                words = [[made.before arrayByAddingObjectsFromArray:inner] arrayByAddingObjectsFromArray:made.rest];
                continue;
            }
        }
        MGGitVerdict verdict = Terminal(made);
        if (verdict != MGGitVerdictRun || isBuiltin || [names.shown containsObject:name]) return verdict;
        if ([names.others containsObject:name]) return MGGitVerdictForeign;
        if (word) *word = name;
        if (like) *like = [names like:name];
        return MGGitVerdictNoSuch;
    }
    return MGGitVerdictNothing;
}

- (NSArray<NSString *> *)optionsOf:(NSString *)command names:(MGGitNames *)names {
    // Git says little or nothing about these.
    NSString *own = @{ @"log": @"--oneline --graph --all --stat --patch --author= --since= --until= --grep= --follow --reverse --max-count= --name-only --name-status --merges --no-merges --first-parent --decorate --abbrev-commit --format= --date= --word-diff",
                       @"submodule": @"--init --recursive --remote --quiet" }[[command isEqualToString:@"show"] ? @"log" : command];
    if (own || ![names.builtin containsObject:command]) return own ? MGWords(own) : @[];
    MGGitAnswer *answer = [[self ask:@[command, @"--git-completion-helper"]] answer:nil];
    NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSet];
    if (answer && !answer.code) 
        for (NSString *word in [MGUTF8(answer.output) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) if (word.length > 2 && MGAfter(word, @"--")) [all addObject:word];
    return all.array;
}
@end
