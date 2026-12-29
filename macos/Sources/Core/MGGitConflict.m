#import "MGGitConflict.h"
#import "MGGitJoin.h"
#import <sys/stat.h>

enum { Largest = 5 << 20 };   // larger files are taken whole from one side

@interface MGGitClash () {
@public
    NSString *_ids[3];   // mine, the other one, and what both began with
    long _modes[3];
    BOOL _turned;
}
@property NSString *path;
@end
@implementation MGGitClash
- (NSString *)key { return [NSString stringWithFormat:@"%@ %@ %@ %@ %d", _path, _ids[0], _ids[1], _ids[2], _turned]; }
- (BOOL)has:(MGGitWhose)side { return _ids[side] != nil; }
- (BOOL)isRepository { for (int i = 0; i < 3; i++) if (_ids[i] && _modes[i] == 0160000) return YES; return NO; }
@end

@interface MGGitPiece ()
@property NSString *same, *mine, *base, *other;
@end
@implementation MGGitPiece
- (NSString *)both { return [NSString stringWithFormat:@"%@%@%@", _mine, !_mine.length || MGBefore(_mine, @"\n") || !_other.length ? @"" : @"\n", _other]; }
@end

@interface MGGitMerged () {
@public
    BOOL _hasMark, _wide;
    struct timespec _modified;
}
@property NSArray<MGGitPiece *> *pieces;
@end
@implementation MGGitMerged
- (NSString *)key { return [NSString stringWithFormat:@"%ld.%ld", _modified.tv_sec, _modified.tv_nsec]; }
@end

/// Text with simple ends of lines. nil for what is better taken whole. `ends`: 0 for none, 1 for \n, 2 for \r\n.
static NSString *Text(NSData *data, BOOL *hasMark, int *ends) {
    const char *bytes = data.bytes;
    NSUInteger size = data.length, all = 0, wide = 0, returns = 0;
    BOOL mark = size > 2 && !memcmp(bytes, "\xEF\xBB\xBF", 3);
    if (!data || size > Largest || (size && memchr(bytes, 0, size))) return nil;
    for (NSUInteger i = 0; i < size; i++) {
        if (bytes[i] == '\r') returns++;
        if (bytes[i] == '\n') { all++; if (i && bytes[i - 1] == '\r') wide++; }
    }
    if (returns != wide || (wide && wide != all)) return nil;
    if (hasMark) *hasMark = mark;
    if (ends) *ends = !all ? 0 : wide ? 2 : 1;
    NSString *text = [[NSString alloc] initWithData:mark ? [data subdataWithRange:NSMakeRange(3, size - 3)] : data encoding:NSUTF8StringEncoding];
    return wide ? [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n" options:NSLiteralSearch range:NSMakeRange(0, text.length)] : text;
}

/// Lines that begin like those with which Git marks a conflict.
static BOOL HasMarks(NSString *text) {
    for (NSString *line in MGSplit(text, @"\n", NSUIntegerMax)) {
        if (!MGAfter(line, @"<<<<<<<")) continue;
        NSUInteger i = 7;
        while (i < line.length && [line characterAtIndex:i] == '<') i++;
        if (i < line.length && [line characterAtIndex:i] == ' ') return YES;
    }
    return NO;
}

/// The output of "git merge-file" with marks of this length, longer than anything like them in the text.
static NSArray<MGGitPiece *> *Pieces(NSString *output, NSUInteger size, NSArray<NSString *> *sides) {
    NSMutableArray<NSString *> *marks = [NSMutableArray array];
    for (NSString *sign in @[@"<", @"|", @"=", @">"]) [marks addObject:[@"" stringByPaddingToLength:size withString:sign startingAtIndex:0]];
    NSMutableArray<MGGitPiece *> *all = [NSMutableArray array];
    NSMutableString *same = [NSMutableString string];
    NSArray<NSMutableString *> *parts = nil;
    NSUInteger now = 0;
    void (^end)(void) = ^{ if (!same.length) return; MGGitPiece *p = [MGGitPiece new]; p.same = same.copy; [all addObject:p]; same.string = @""; };
    NSArray<NSString *> *lines = MGSplit(output, @"\n", NSUIntegerMax);
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = i + 1 < lines.count ? [lines[i] stringByAppendingString:@"\n"] : lines[i];
        NSUInteger mark = 0;
        while (mark < 4 && !MGAfter(line, marks[mark])) mark++;
        if (mark == 0) { end(); parts = @[[NSMutableString string], [NSMutableString string], [NSMutableString string]]; now = 0; }
        else if (mark == 3 && parts) {
            MGGitPiece *p = [MGGitPiece new];
            p.mine = parts[0]; p.base = parts[1]; p.other = parts[2];
            [all addObject:p];
            parts = nil;
        }
        else if (mark < 3 && parts) now = mark;
        else [(parts ? parts[now] : same) appendString:line];
    }
    if (same.length) { end(); return all; }
    // Git ends the last line, even where the file does not.
    MGGitPiece *last = all.lastObject;
    NSString *(^cut)(NSString *, NSString *) = ^(NSString *part, NSString *whole) { return MGBefore(whole, @"\n") ? part : MGBefore(part, @"\n") ?: part; };
    if (last.mine) { last.mine = cut(last.mine, sides[0]); last.base = cut(last.base, sides[1]); last.other = cut(last.other, sides[2]); }
    return all;
}

@implementation MGGit (Conflict)

- (NSArray<MGGitClash *> *)clashes:(NSError **)error {
    MGUnfinished what = self.place.unfinished;
    NSData *output = [[self ask:MGWords(@"ls-files --unmerged -z")] run:error];
    if (!output) return nil;
    NSMutableArray<MGGitClash *> *all = [NSMutableArray array];
    for (NSString *line in MGParts(output)) {
        NSString *facts, *path;
        if (!MGCut(line, @"\t", NO, &facts, &path)) continue;
        NSArray<NSString *> *words = MGSplit(facts, @" ", 3);
        if (words.count < 3) continue;
        MGGitClash *file = all.lastObject;
        if (![file.path isEqualToString:path]) {
            file = [MGGitClash new];
            file.path = path;
            file->_turned = what == MGUnfinishedNone || what == MGUnfinishedRebase;
            [all addObject:file];
        }
        NSInteger stage = words[2].integerValue;
        int side = stage == 1 ? 2 : (stage == 2) != file->_turned ? 0 : 1;
        file->_ids[side] = words[1];
        file->_modes[side] = strtol(words[0].UTF8String, NULL, 8);
    }
    return all;
}

- (NSData *)blob:(NSString *)identifier error:(NSError **)error { return identifier ? [[self ask:@[@"cat-file", @"blob", identifier]] run:error] : NSData.data; }
- (NSData *)contentsOf:(MGGitClash *)file side:(MGGitWhose)side error:(NSError **)error { return file->_ids[side] ? [self blob:file->_ids[side] error:error] : nil; }

- (MGGitMerged *)merged:(MGGitClash *)file error:(NSError **)error {
    if (!file->_ids[0] || !file->_ids[1]) return nil;
    for (int i = 0; i < 3; i++) if (file->_ids[i] && (file->_modes[i] & 0170000) != 0100000) return nil;
    MGGitMerged *merged = [MGGitMerged new];
    NSString *mine, *other, *base, *now = nil;
    int ends = 0, otherEnds = 0, nowEnds = 0;
    for (int i = 0; i < 3; i++) {
        NSData *data = [self blob:file->_ids[i] error:error];
        if (!data) return nil;
        NSString *text = Text(data, i ? NULL : &merged->_hasMark, i == 0 ? &ends : i == 1 ? &otherEnds : NULL);
        if (!text) return nil;
        if (i == 0) mine = text; else if (i == 1) other = text; else base = text;
    }
    NSString *path = MGJoined(self.place.root, file.path);
    struct stat st;
    if (!lstat(path.fileSystemRepresentation, &st) && S_ISREG(st.st_mode) && st.st_size <= 2 * Largest) {
        merged->_modified = st.st_mtimespec;
        now = Text([NSData dataWithContentsOfFile:path], NULL, &nowEnds);
    }
    // The settings can ask for other ends on the disk than in the history.
    merged->_wide = (nowEnds ?: ends ?: otherEnds) == 2;
    if (now && !HasMarks(now)) {   // somebody has solved it in an editor
        MGGitPiece *p = [MGGitPiece new];
        p.same = now;
        merged.pieces = @[p];
        return merged;
    }
    NSUInteger size = 31;
    for (NSString *text in @[mine, base, other]) for (NSString *line in MGSplit(text, @"\n", NSUIntegerMax)) {
        unichar first = line.length ? [line characterAtIndex:0] : 0;
        if (first != '<' && first != '|' && first != '=' && first != '>') continue;
        NSUInteger run = 1;
        while (run < line.length && [line characterAtIndex:run] == first) run++;
        size = MAX(size, run);
    }
    size++;
    NSString *folder = [self ownFolder:error];
    NSArray *names = @[MGJoined(folder, @"mine"), MGJoined(folder, @"base"), MGJoined(folder, @"other")], *texts = @[mine, base, other];
    BOOL written = folder != nil;
    for (NSUInteger i = 0; i < 3 && written; i++) written = [texts[i] writeToFile:names[i] atomically:NO encoding:NSUTF8StringEncoding error:error];
    // Without a common version the lines that both have are found only without it.
    NSArray *command = @[@"-c", @"merge.conflictStyle=merge", @"merge-file", @"--stdout", [NSString stringWithFormat:@"--marker-size=%lu", (unsigned long)size]];
    if (file->_ids[2]) command = [command arrayByAddingObject:@"--diff3"];
    MGGitAnswer *answer = written ? [[self ask:[command arrayByAddingObjectsFromArray:names]] answer:error] : nil;
    for (NSString *name in names) unlink(name.fileSystemRepresentation);
    if (!answer) return nil;
    if (answer.code < 0 || answer.code > 127) { if (error) *error = answer.problem; return nil; }
    merged.pieces = Pieces(MGUTF8(answer.output), size, texts);
    return merged;
}

- (BOOL)accept:(NSString *)path error:(NSError **)error { return [[self act:@"add" on:@[path]] run:error] != nil; }

- (BOOL)solve:(MGGitClash *)file merged:(MGGitMerged *)merged text:(NSString *)text error:(NSError **)error {
    if (![self check:YES error:error]) return NO;
    NSString *path = MGJoined(self.place.root, file.path), *part = [NSString stringWithFormat:@"%@/.%@", path.stringByDeletingLastPathComponent, NSUUID.UUID.UUIDString];
    struct stat st = { 0 };
    BOOL there = !lstat(path.fileSystemRepresentation, &st);
    if ((there && !S_ISREG(st.st_mode)) || st.st_mtimespec.tv_sec != merged->_modified.tv_sec || st.st_mtimespec.tv_nsec != merged->_modified.tv_nsec) {
        if (error) *error = [NSError errorWithDomain:MGGitDomain code:MGGitMeanwhile userInfo:@{ @"files": @[file.path] }];
        return NO;
    }
    if (merged->_wide) text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n" options:NSLiteralSearch range:NSMakeRange(0, text.length)];
    NSMutableData *data = [NSMutableData dataWithBytes:"\xEF\xBB\xBF" length:merged->_hasMark ? 3 : 0];
    [data appendData:[text dataUsingEncoding:NSUTF8StringEncoding]];
    if (![data writeToFile:part options:0 error:error]) return NO;
    if ((there && chmod(part.fileSystemRepresentation, st.st_mode & 07777)) || rename(part.fileSystemRepresentation, path.fileSystemRepresentation)) {
        if (error) *error = MGPosixError(errno, path);
        unlink(part.fileSystemRepresentation);
        return NO;
    }
    return [self accept:file.path error:error];
}

- (BOOL)take:(MGGitWhose)side of:(MGGitClash *)file error:(NSError **)error {
    if ([file has:side]) {
        BOOL ours = (side == MGGitMine) != file->_turned;
        return [[self act:ours ? @"checkout --quiet --ours" : @"checkout --quiet --theirs" on:@[file.path]] run:error] && [self accept:file.path error:error];
    }
    if (![self check:YES error:error]) return NO;
    NSString *path = MGJoined(self.place.root, file.path);
    if ([MGFileOps exists:path] && ![MGFileOps trash:path error:error]) return NO;
    return [[self act:@"rm --quiet --cached" on:@[file.path]] run:error] != nil;
}
@end
