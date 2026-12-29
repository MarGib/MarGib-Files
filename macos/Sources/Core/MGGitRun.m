#import "MGGitParts.h"
#import <poll.h>
#import <signal.h>
#import <spawn.h>
#import <sys/wait.h>

static const NSTimeInterval Patience = 5;   // how long Git may tidy up after it was asked to stop
static NSTimeInterval Now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

#pragma mark - Processes

/// Starts a program without a terminal of its own, so nothing can ask in the one this program was started from, and as the
/// head of a group, so that its helpers can be stopped together with it. The three ends are for input, output and errors.
static pid_t Start(NSString *program, NSArray<NSString *> *arguments, NSDictionary<NSString *, NSString *> *surroundings, NSString *folder, BOOL hasInput, BOOL joins, int ends[3], int *problem) {
    int pipes[3][2] = { { -1, -1 }, { -1, -1 }, { -1, -1 } };
    for (int i = hasInput ? 0 : 1; i < 3; i++) if (pipe(pipes[i])) *problem = errno;
    for (int i = 0; i < 6; i++) if (pipes[i / 2][i % 2] >= 0) fcntl(pipes[i / 2][i % 2], F_SETFD, FD_CLOEXEC);
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    sigset_t signals;
    sigemptyset(&signals);
    posix_spawnattr_setsigmask(&attributes, &signals);
    sigaddset(&signals, SIGPIPE);
    sigaddset(&signals, SIGINT);
    posix_spawnattr_setsigdefault(&attributes, &signals);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"   // the new name exists only since macOS 26
    posix_spawn_file_actions_addchdir_np(&actions, folder.fileSystemRepresentation);
#pragma clang diagnostic pop
    if (hasInput) posix_spawn_file_actions_adddup2(&actions, pipes[0][0], 0);
    else posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, pipes[1][1], 1);
    posix_spawn_file_actions_adddup2(&actions, pipes[joins ? 1 : 2][1], 2);
    char **argv = calloc(arguments.count + 2, sizeof *argv), **envp = calloc(surroundings.count + 1, sizeof *envp);
    argv[0] = strdup(program.fileSystemRepresentation);
    for (NSUInteger i = 0; i < arguments.count; i++) argv[i + 1] = strdup(arguments[i].UTF8String);
    NSUInteger n = 0;
    for (NSString *name in surroundings) envp[n++] = strdup([NSString stringWithFormat:@"%@=%@", name, surroundings[name]].UTF8String);
    pid_t pid = -1;
    if (!*problem) *problem = posix_spawn(&pid, argv[0], &actions, &attributes, argv, envp);
    for (char **all = argv; *all; all++) free(*all);
    for (char **all = envp; *all; all++) free(*all);
    free(argv);
    free(envp);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    for (int i = 0; i < 3; i++) {
        int theirs = pipes[i][i ? 1 : 0], ours = pipes[i][i ? 0 : 1];
        if (theirs >= 0) close(theirs);
        if (*problem && ours >= 0) close(ours);
        ends[i] = *problem ? -1 : ours;
        if (ends[i] >= 0) { fcntl(ends[i], F_SETFL, O_NONBLOCK); fcntl(ends[i], F_SETNOSIGPIPE, 1); }
    }
    return *problem ? -1 : pid;
}

static NSMutableDictionary *Surroundings(NSString *program, NSString *folder, BOOL changes) {
    NSMutableDictionary *all = NSProcessInfo.processInfo.environment.mutableCopy;
    for (NSString *name in all.allKeys) if ([name hasPrefix:@"GIT_"]) [all removeObjectForKey:name];
    all[@"GIT_TERMINAL_PROMPT"] = @"0";
    all[@"LANGUAGE"] = @"en";
    all[@"LC_ALL"] = @"en_US.UTF-8";   // otherwise a search for "żółw" would not find "ŻÓŁW"
    if (!changes) all[@"GIT_OPTIONAL_LOCKS"] = @"0";
    // Git must not go on to a repository above, whose settings nobody has looked at.
    all[@"GIT_CEILING_DIRECTORIES"] = folder.stringByDeletingLastPathComponent;
    // An application that was started from the Dock does not have the folders where Homebrew puts helpers such as git-lfs.
    all[@"PATH"] = [NSString stringWithFormat:@"%@:%@:/opt/homebrew/bin:/usr/local/bin", all[@"PATH"] ?: @"/usr/bin:/bin:/usr/sbin:/sbin", program.stringByDeletingLastPathComponent];
    return all;
}

#pragma mark - Program

@implementation MGGitProgram
static MGGitProgram *found;
static BOOL looked;
static NSString *tooOld;

+ (NSString *)tooOld { @synchronized (self) { return found ? nil : tooOld; } }

+ (instancetype)find {
    @synchronized (self) {
        if (!looked) {
            for (NSString *path in @[@"/opt/homebrew/bin/git", @"/usr/local/bin/git", @"/Library/Developer/CommandLineTools/usr/bin/git", @"/Applications/Xcode.app/Contents/Developer/usr/bin/git"])
                if (!found) found = [self at:path];
            looked = YES;
        }
        return found;
    }
}
+ (void)forget { @synchronized (self) { looked = NO; found = nil; tooOld = nil; } }

+ (instancetype)at:(NSString *)path {
    if (access(path.fileSystemRepresentation, X_OK)) return nil;
    MGGitCall *call = [MGGitCall new];
    call.folder = @"/";
    call.limit = 10;
    MGGitAnswer *answer = [call start:path arguments:@[@"--version"] error:nil];
    MGGitProgram *program = [self new];
    int version[2];
    if (![self version:version in:MGUTF8(answer.output)] || version[0] * 1000 + version[1] < 2026) {
        if (answer.output.length && [self version:version in:MGUTF8(answer.output)]) @synchronized (self) { tooOld = [NSString stringWithFormat:@"%d.%d", version[0], version[1]]; }
        return nil;
    }
    program->_path = path; program->_major = version[0]; program->_minor = version[1];
    return program;
}

/// "git version 2.43.0", on other systems with something after the numbers.
+ (BOOL)version:(int[2])version in:(NSString *)text {
    NSString *numbers = MGAfter(MGTrimmed(text), @"git version ");
    return numbers && sscanf(numbers.UTF8String, "%d.%d", version, version + 1) == 2;
}
@end

#pragma mark - Answers

@implementation MGGitAnswer

/// Knows an error by the English words of Git.
+ (MGGitReason)reason:(NSString *)text {
    NSArray<NSArray *> *signs = @[
        @[@(MGGitNotOwner), @"detected dubious ownership", @"unsafe repository"], @[@(MGGitBusy), @".lock': File exists"],
        @[@(MGGitServerKey), @"Host key verification failed", @"REMOTE HOST IDENTIFICATION HAS CHANGED"],
        @[@(MGGitLogin), @"Authentication failed", @"could not read Username", @"could not read Password", @"Permission denied (", @"Repository not found",
          @"returned error: 401", @"returned error: 403"],
        @[@(MGGitUnreachable), @"Could not resolve host", @"Failed to connect", @"Connection refused", @"Connection timed out", @"Operation timed out",
          @"Network is unreachable", @"No route to host", @"Connection reset"],
        @[@(MGGitBothSides), @"Not possible to fast-forward"],
        @[@(MGGitNoAuthor), @"Please tell me who you are", @"no email was given", @"no name was given", @"empty ident name", @"useConfigOnly"],
        @[@(MGGitGone), @"does not appear to be a git repository"], @[@(MGGitNoServer), @"No configured push destination", @"no upstream configured", @"HEAD does not point to a branch"],
        @[@(MGGitRefused), @"hook declined", @"protected branch"]];
    for (NSArray *list in signs)
        for (NSUInteger i = 1; i < list.count; i++) if (MGHas(text, list[i])) return [list[0] integerValue];
    return MGGitUnknown;
}

+ (NSArray<NSString *> *)endangered:(NSString *)text {
    NSMutableArray *files = [NSMutableArray array];
    if (MGHas(text, @"would be overwritten by") || MGHas(text, @"would be removed by") || MGHas(text, @"would lose untracked files"))
        for (NSString *line in MGSplit(text, @"\n", NSUIntegerMax)) if (MGAfter(line, @"\t")) [files addObject:MGAfter(line, @"\t")];
    return files;
}

+ (BOOL)progress:(NSString *)line step:(MGGitStep *)step percent:(int *)percent {
    NSString *name, *rest;
    if (!MGCut(MGAfter(line, @"remote: ") ?: line, @":", NO, &name, &rest)) return NO;
    NSNumber *known = @{ @"Receiving objects": @(MGGitReceiving), @"Unpacking objects": @(MGGitReceiving), @"Writing objects": @(MGGitSending),
        @"Resolving deltas": @(MGGitFinishing), @"Updating files": @(MGGitFinishing), @"Enumerating objects": @(MGGitPreparing),
        @"Counting objects": @(MGGitPreparing), @"Compressing objects": @(MGGitPreparing) }[name];
    char sign = 0;
    if (!known || sscanf(rest.UTF8String, " %d%c", percent, &sign) != 2 || sign != '%' || *percent < 0 || *percent > 100) return NO;
    *step = known.integerValue;
    return YES;
}

- (NSError *)problem {
    NSArray *files = [MGGitAnswer endangered:_errors];
    if (files.count) return [NSError errorWithDomain:MGGitDomain code:MGGitWouldOverwrite userInfo:files.count > 8 ? @{ @"files": files, @"details": MGTrimmed(_errors) } : @{ @"files": files }];
    return MGGitError([MGGitAnswer reason:_errors], MGTrimmed(_errors));
}
@end

#pragma mark - Calls

@implementation MGGitCall {
@public
    MGGit *_git;
}

- (instancetype)init { self = [super init]; _most = NSUIntegerMax; return self; }

- (NSData *)run:(NSError **)error {
    MGGitAnswer *answer = [self answer:error];
    if (!answer) return nil;
    if (answer.code == 0 || answer.isCut) return answer.output;
    if (error) *error = answer.problem;
    return nil;
}

- (MGGitAnswer *)answer:(NSError **)error { return [_git check:_changes error:error] ? [self runUnchecked:error] : nil; }

/// The whole command line after the name of the program.
- (NSArray *)line:(NSArray *)command {
    NSMutableArray *line = [NSMutableArray array];
    if (!_changes) [line addObject:@"--no-optional-locks"];
    if (!_notLiteral) [line addObject:@"--literal-pathspecs"];
    [line addObjectsFromArray:@[@"--no-pager", @"-c", @"core.fsmonitor=false", @"-c", @"safe.bareRepository=explicit", @"-c", @"submodule.recurse=false"]];
    // When macOS moves a file to the cloud and back it is still the same file; Git would read all of them again.
    if (_git.place.inCloud) [line addObjectsFromArray:@[@"-c", @"core.trustctime=false", @"-c", @"core.checkStat=minimal"]];
    return [line arrayByAddingObjectsFromArray:command];
}

/// Only for the question whether a repository can be trusted.
- (MGGitAnswer *)runUnchecked:(NSError **)error {
    // A colon divides the folders that Git may not enter, so there it is asked where it would work.
    if (MGHas((_top ?: _folder).stringByDeletingLastPathComponent, @":")) {
        MGGitAnswer *top = [self start:_git.program.path arguments:[self line:@[@"rev-parse", @"--show-toplevel"]] error:error];
        if (!top) return nil;
        if (top.code || ![(MGBefore(MGUTF8(top.output), @"\n") ?: @"") isEqualToString:_top ?: _folder]) {
            if (error) *error = top.problem;
            return nil;
        }
    }
    return [self start:_git.program.path arguments:[self line:_arguments] error:error];
}

- (MGGitAnswer *)start:(NSString *)program arguments:(NSArray *)arguments error:(NSError **)error {
    if (_stop && _stop()) { if (error) *error = MGGitError(MGGitCancelled, nil); return nil; }
    NSMutableData *input = [NSMutableData dataWithData:_input ?: NSData.data];
    for (NSString *name in _names) { const char *text = name.UTF8String; [input appendBytes:text length:strlen(text) + 1]; }
    int ends[3], problem = 0;
    NSMutableDictionary *surroundings = Surroundings(program, _top ?: _folder, _changes);
    [surroundings addEntriesFromDictionary:_surroundings];
    pid_t pid = Start(program, arguments, surroundings, _folder, _names || _input, _joinsErrors, ends, &problem);
    if (problem) { if (error) *error = MGPosixError(problem, program); return nil; }

    MGGitAnswer *answer = [MGGitAnswer new];
    answer.output = [NSMutableData data];
    NSMutableData *errors = [NSMutableData data], *line = [NSMutableData data];
    NSUInteger sent = 0;
    NSTimeInterval begun = Now(), stopped = 0, ended = 0;
    NSError *why = nil;   // it is being stopped
    BOOL forced = NO;
    int status = 0;
    char *part = malloc(1 << 16);
    while (YES) {
        // The end of the outputs wakes this up at once; the clock is only for what nobody announces.
        struct pollfd wait[3] = { { ends[0], POLLOUT, 0 }, { ends[1], POLLIN, 0 }, { ends[2], POLLIN, 0 } };
        BOOL open = ends[1] >= 0 || ends[2] >= 0;
        if (open || ends[0] >= 0) poll(wait, 3, 50);
        else if (!ended) usleep(500);
        if (wait[0].revents) {
            ssize_t size = sent < input.length ? write(ends[0], (const char *)input.bytes + sent, MIN(input.length - sent, 1u << 16)) : 0;
            if (size > 0) sent += size;
            // Git may end before it has read everything, and that is no error of its own.
            if (sent == input.length || (size < 0 && errno != EAGAIN && errno != EINTR)) { close(ends[0]); ends[0] = -1; }
        }
        for (int i = 1; i < 3; i++) {
            if (!wait[i].revents) continue;
            ssize_t size = read(ends[i], part, 1 << 16);
            if (size < 0 && (errno == EAGAIN || errno == EINTR)) continue;
            if (size <= 0) { close(ends[i]); ends[i] = -1; continue; }
            if (i == 1 && _received) { _received(part, size); continue; }
            NSMutableData *all = i == 1 ? answer.output : errors;
            NSUInteger most = i == 1 ? _most : 1 << 20;
            if (all.length <= most) [all appendBytes:part length:size];
            if (all.length > most && i == 1) {
                answer.isCut = YES;
                if (!stopped) { stopped = Now(); kill(pid, SIGTERM); killpg(pid, SIGTERM); }
            }
            if (i == 2 && _progress) for (ssize_t at = 0; at < size; at++) {
                if (part[at] != '\r' && part[at] != '\n') { [line appendBytes:part + at length:1]; continue; }
                MGGitStep step;
                int percent;
                if ([MGGitAnswer progress:MGUTF8(line) step:&step percent:&percent]) _progress(step, percent);
                line.length = 0;
            }
        }
        if (!ended && waitpid(pid, &status, WNOHANG) == pid) ended = Now();
        // Something that a hook left running can hold the outputs open for as long as it likes.
        if (ended && ((ends[1] < 0 && ends[2] < 0) || Now() - ended > 1)) break;
        if (ended) continue;
        if (stopped) {
            if (!forced && Now() - stopped > Patience) { forced = YES; kill(pid, SIGKILL); killpg(pid, SIGKILL); }
            continue;
        }
        if (_stop && _stop()) why = MGGitError(MGGitCancelled, nil);
        else if (_limit > 0 && Now() - begun > _limit) why = MGGitError(MGGitTooLong, nil);
        if (why) { stopped = Now(); kill(pid, SIGTERM); killpg(pid, SIGTERM); }
    }
    free(part);
    for (int i = 0; i < 3; i++) if (ends[i] >= 0) close(ends[i]);
    answer.code = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    if (answer.output.length > _most) answer.output.length = _most;
    answer.errors = MGUTF8(errors);
    // What was finished in spite of the wish to stop is finished.
    if (why && answer.code) { if (error) *error = why; return nil; }
    return answer;
}
@end

#pragma mark - Repositories

@implementation MGGit {
    MGGitTrust *_trust;
}

- (instancetype)initWithPlace:(MGGitPlace *)place program:(MGGitProgram *)program trust:(MGGitTrust *)trust {
    if (!place || !program) return nil;
    self = [super init];
    _place = place; _program = program; _trust = trust;
    return self;
}

- (MGGitCall *)call:(NSArray *)arguments in:(NSString *)folder {
    MGGitCall *call = [MGGitCall new];
    call->_git = self;
    call.folder = folder;
    call.arguments = arguments;
    return call;
}
- (MGGitCall *)ask:(NSArray *)arguments { return [self call:arguments in:_place.root]; }
- (MGGitCall *)act:(NSString *)command on:(NSArray<NSString *> *)paths {
    MGGitCall *call = [self act:[MGWords(command) arrayByAddingObjectsFromArray:MGWords(@"--pathspec-from-file=- --pathspec-file-nul")]];
    call.names = paths;
    return call;
}
- (NSString *)targetOf:(NSString *)reference error:(NSError **)error {
    MGGitAnswer *answer = [[self ask:@[@"rev-parse", @"--verify", @"--quiet", @"--end-of-options", reference]] answer:error];
    return !answer ? nil : answer.code ? @"" : MGTrimmed(MGUTF8(answer.output));
}
- (MGGitCall *)act:(NSArray *)arguments { MGGitCall *call = [self ask:arguments]; call.changes = YES; return call; }

- (BOOL)check:(BOOL)change error:(NSError **)error {
    NSMutableArray *all = _place.unusual.mutableCopy;
    BOOL (^agreed)(void) = ^{ return (BOOL)(!all.count || [self->_trust has:self->_place found:all]); };
    if (agreed()) {
        if (!change) return YES;
        NSUInteger settings = all.count;
        [all addObjectsFromArray:_place.hooks];
        NSArray *near = [self near:error];
        if (!near) return NO;
        for (MGGitPlace *place in near)
            for (MGGitFound *one in [place.unusual arrayByAddingObjectsFromArray:place.hooks]) [all addObject:[MGGitFound what:one.what hook:one.hook within:place.root]];
        if (all.count == settings || agreed()) return YES;
    }
    if (error) *error = [NSError errorWithDomain:MGGitDomain code:MGGitNotTrusted userInfo:@{ @"found": all }];
    return NO;
}
- (void)trust:(NSArray<MGGitFound *> *)found { [_trust add:_place found:found]; }

/// Repositories inside of this one, and those on this Mac that stand in for a server. A change can make Git work in them as
/// well, and run programs from their settings.
- (NSArray<MGGitPlace *> *)near:(NSError **)error {
    NSMutableArray<MGGitPlace *> *all = [NSMutableArray array], *waiting = [NSMutableArray array];
    MGGitPlace *next = _place;
    while (next) {
        // Inside of an unusual one nothing is run, and it will be asked about anyway.
        if (next == _place || !next.unusual.count) {
            MGGitAnswer *list = [[self call:@[@"ls-files", @"--stage", @"-z"] in:next.root] runUnchecked:error];
            if (!list) return nil;
            const char *at = list.output.bytes, *end = at + list.output.length;
            while (at < end) {   // there can be very many files, and hardly ever a link
                const char *stop = memchr(at, 0, end - at) ?: end;
                const char *tab = stop - at > 7 && !memcmp(at, "160000 ", 7) ? memchr(at, '\t', stop - at) : NULL;
                MGGitPlace *place = tab ? [MGGitPlace at:MGJoined(next.root, MGUTF8([NSData dataWithBytes:tab + 1 length:stop - tab - 1]))] : nil;
                if (place && ![all containsObject:place]) { [all addObject:place]; [waiting addObject:place]; }
                at = stop + 1;
            }
        }
        next = waiting.lastObject;
        if (next) [waiting removeLastObject];
    }
    for (NSString *url in _place.config.addresses) {
        MGGitAddress *address = [MGGitAddress address:url];
        if (address.kind != MGGitServerFolder) continue;
        NSString *folder = MGJoined(_place.root, address.name);
        MGGitPlace *server = [MGGitPlace at:folder] ?: [MGGitPlace bare:folder];
        if (server) [all addObject:server];
    }
    return all;
}

- (BOOL)checkFinished:(NSError **)error {
    if (!_place.unfinished) return YES;
    if (error) *error = MGGitError(MGGitUnfinished, nil);
    return NO;
}
- (NSError *)errorFor:(MGGitReason)reason details:(NSString *)details { return MGGitError(reason, details); }

- (NSString *)branch {
    BOOL detached;
    NSString *name = [_place head:&detached];
    if (name && !detached) return name;
    MGGitAnswer *answer = [[self ask:@[@"symbolic-ref", @"--quiet", @"--short", @"HEAD"]] answer:nil];
    return answer && !answer.code ? MGTrimmed(MGUTF8(answer.output)) : @"";
}
@end
