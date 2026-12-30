#import "MGBackupLook.h"
#import "MGLocalization.h"
#import "MGTools.h"
#import "MGWebLook.h"
#import <fts.h>
#import <sys/resource.h>
#import <sys/stat.h>

BOOL (^MGBackupIsOnlyThere)(NSString *path);

@implementation MGBackupFile
@end

static BOOL IsAway(const struct stat *st, NSString *path) { return (st->st_flags & SF_DATALESS) || (MGBackupIsOnlyThere && MGBackupIsOnlyThere(path)); }

/// Every ordinary file below a folder. `seen` answers NO to leave out a file, or a folder with everything in it.
static BOOL Walk(NSString *top, BOOL (^cancelled)(void), NSMutableArray<NSString *> *closed, BOOL (^seen)(NSString *relative, FTSENT *e)) {
    const char *root = top.fileSystemRepresentation;
    size_t length = strlen(root);
    FTS *walk = fts_open((char *[]){ (char *)root, NULL }, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    BOOL whole = YES;
    for (FTSENT *e; walk && (e = fts_read(walk));) @autoreleasepool {
        if (cancelled && cancelled()) { whole = NO; break; }
        const char *rest = e->fts_path + MIN(length, strlen(e->fts_path));
        while (*rest == '/') rest++;
        if (e->fts_info == FTS_DP || (!*rest && e->fts_info == FTS_D)) continue;
        NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:rest length:strlen(rest)];
        if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS) { [closed addObject:[MGWebRecord keyOf:name] ?: @""]; continue; }
        if (!seen(name, e) && e->fts_info == FTS_D) fts_set(walk, e, FTS_SKIP);
    }
    if (walk) fts_close(walk);
    return whole;
}

NSDictionary<NSString *, MGWebSide *> *MGBackupFilesIn(NSString *folder, BOOL encrypted, NSString *without, BOOL deep, NSMutableArray<NSString *> *closed, BOOL (^cancelled)(void)) {
    int policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    // Lists of folders are fetched when the user asks for it. No file is opened here in any case.
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, deep ? IOPOL_MATERIALIZE_DATALESS_FILES_ON : IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    NSMutableDictionary<NSString *, MGWebSide *> *files = [NSMutableDictionary dictionary];
    BOOL whole = Walk(folder, cancelled, closed, ^BOOL(NSString *name, FTSENT *e) {
        NSString *key = [MGWebRecord keyOf:name];
        if (e->fts_info == FTS_D) return !(without && e->fts_level == 1 && [key isEqualToString:without]);
        if (e->fts_info != FTS_F || !key || [name.lastPathComponent hasPrefix:@".mg-"] || [name.lastPathComponent isEqualToString:@".DS_Store"]) return NO;
        if (encrypted) { if (![key hasSuffix:@".mgenc"]) return NO; key = [key substringToIndex:key.length - 6]; }
        MGWebSide *s = files[key] = [MGWebSide new];
        s->name = name;
        s->size = e->fts_statp->st_size;
        s->time = e->fts_statp->st_mtimespec.tv_sec;
        s->mode = e->fts_statp->st_mode & 07777;
        s->link = IsAway(e->fts_statp, [folder stringByAppendingPathComponent:name]);   // here: only in the cloud
        return YES;
    });
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy);
    return whole ? files : nil;
}

BOOL MGBackupIsForeign(MGBackup *b, MGBackupPlace *place, NSDictionary<NSString *, MGWebSide *> *files) {
    if (!b.isEncrypted) return NO;
    NSDictionary *record = place.record.all, *begun = place.record.begun;
    for (NSString *key in files) @autoreleasepool {
        if (record[key] || begun[key] || files[key]->link) continue;
        NSData *salt = [MGTools saltOf:[place.folder stringByAppendingPathComponent:files[key]->name]];
        if (salt && ![salt isEqual:b.salt]) return YES;
    }
    return NO;
}
NSString *MGBackupForeignText(MGBackupPlace *place) {
    return [NSString stringWithFormat:L(@"The folder of this copy in %@ holds files with another password, so nothing is copied there. Change the password in the settings of the backup, then a new folder begins."), place.title];
}

/// What is known of one cloud.
@interface MGBackupSeen : NSObject {
@public
    MGBackupPlace *place;
    BOOL there, foreign;
    NSDictionary<NSString *, MGWebSide *> *files;
    NSMutableDictionary<NSString *, NSString *> *low;   // the keys by their small letters
    NSMutableArray<NSString *> *closed;
    NSDictionary<NSString *, MGWebEntry *> *record, *left, *begun;
    NSMutableSet<NSString *> *used;
}
@end
@implementation MGBackupSeen
@end

static BOOL Below(NSArray<NSString *> *folders, NSString *key) {
    for (NSString *f in folders) if (!f.length || [key isEqualToString:f] || ([key hasPrefix:f] && [key characterAtIndex:f.length] == '/')) return YES;
    return NO;
}
static BOOL Near(int64_t a, int64_t b) { return llabs(a - b) <= 2; }

@implementation MGBackupLook

+ (instancetype)at:(MGBackup *)b deep:(BOOL)deep cancelled:(BOOL (^)(void))cancelled {
    MGBackupLook *look = [self new];
    look->_backup = b;
    look->_mark = b.mark;
    NSArray<MGBackupPlace *> *places = b.places;
    NSUInteger n = places.count;
    int policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);

    // This Mac.
    NSMutableDictionary<NSString *, MGBackupFile *> *here = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *skipped = [NSMutableArray array], *closed = [NSMutableArray array], *missing = [NSMutableArray array];
    BOOL whole = YES;
    for (NSUInteger i = 0; whole && i < b.sources.count; i++) {
        NSString *source = b.sources[i], *label = b.labels[i];
        NSMutableArray<NSString *> *shut = [NSMutableArray array];
        NSUInteger before = here.count;
        struct stat st;
        __block BOOL any = NO;
        BOOL there = !stat(source.fileSystemRepresentation, &st) && S_ISDIR(st.st_mode);
        if (there) whole = Walk([source stringByAppendingString:@"/"], cancelled, shut, ^BOOL(NSString *name, FTSENT *e) {
            NSString *inside = [MGWebRecord keyOf:name];
            if (!inside) return NO;
            any = YES;
            NSString *key = [NSString stringWithFormat:@"%@/%@", label, inside];
            if ([b skips:key]) { look->_left++; if (skipped.count < 100) [skipped addObject:key]; return NO; }
            if (e->fts_info == FTS_D) return YES;
            if (e->fts_info == FTS_SL || e->fts_info == FTS_SLNONE) { look->_links++; return NO; }
            if (e->fts_info != FTS_F) return NO;
            MGBackupFile *f = [MGBackupFile new];
            f->key = key;
            f->path = [source stringByAppendingPathComponent:name];
            f->size = e->fts_statp->st_size;
            f->time = (int64_t)e->fts_statp->st_mtimespec.tv_sec * NSEC_PER_SEC + e->fts_statp->st_mtimespec.tv_nsec;
            f->onlyThere = IsAway(e->fts_statp, f->path);
            f->secret = b.secrets == MGBackupSecretsUnasked && [MGWeb isSecret:inside.lastPathComponent];
            here[f->key] = f;
            look->_bytes += f->size;
            return YES;
        });
        for (NSString *s in shut) [closed addObject:s.length ? [NSString stringWithFormat:@"%@/%@", label, s] : label];
        // An empty folder may be a disk that is not connected.
        if (!there || (!any && here.count == before)) [missing addObject:label];
    }
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy);
    if (!whole) return nil;
    look->_count = here.count;

    // The clouds, all at the same time.
    NSMutableArray<MGBackupSeen *> *seen = [NSMutableArray array];
    for (MGBackupPlace *p in places) { MGBackupSeen *s = [MGBackupSeen new]; s->place = p; [seen addObject:s]; }
    __block BOOL stopped = NO;
    dispatch_apply(n, DISPATCH_APPLY_AUTO, ^(size_t i) { @autoreleasepool {
        MGBackupSeen *s = seen[i];
        s->closed = [NSMutableArray array];
        s->used = [NSMutableSet set];
        s->record = s->place.record.all;
        s->left = s->place.left.all;
        s->begun = s->place.record.begun;
        s->there = s->place.isThere;
        s->files = s->there ? MGBackupFilesIn(s->place.folder, b.isEncrypted, b.earlier.precomposedStringWithCanonicalMapping, deep, s->closed, cancelled) : @{};
        if (!s->files) { stopped = YES; return; }
        s->foreign = MGBackupIsForeign(b, s->place, s->files);
        // A folder that was never made is no folder that cannot be read.
        struct stat st;
        if (s->there && stat(s->place.folder.fileSystemRepresentation, &st)) [s->closed removeAllObjects];
        s->low = [NSMutableDictionary dictionaryWithCapacity:s->files.count];
        for (NSString *key in s->files) s->low[key.lowercaseString] = key;
    } });
    if (stopped) return nil;

    NSMutableIndexSet *away = [NSMutableIndexSet indexSet], *emptied = [NSMutableIndexSet indexSet], *foreign = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < n; i++) {
        if (seen[i]->foreign) [foreign addIndex:i];
        if (!seen[i]->there) [away addIndex:i];
        else if (!seen[i]->files.count && !seen[i]->closed.count && seen[i]->record.count) [emptied addIndex:i];
    }

    NSMutableArray<MGBackupFile *> *all = [NSMutableArray array];
    NSMutableSet<NSString *> *changed = [NSMutableSet set];
    for (MGBackupFile *f in here.allValues) @autoreleasepool {
        BOOL differs = NO;
        for (NSUInteger i = 0; i < n; i++) {
            f->states[i] = [look stateOf:f in:seen[i] at:i here:here];
            differs |= f->states[i] != MGBackupSame && f->states[i] != MGBackupLeft;
            if (f->states[i] == MGBackupChanged) [changed addObject:f->key];
        }
        if (differs) [all addObject:f]; else look->_same++;
    }
    // Deleted here. Of what cannot be read nothing is known.
    NSArray<NSString *> *unknown = [closed arrayByAddingObjectsFromArray:missing];
    NSMutableDictionary<NSString *, MGBackupFile *> *gone = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *known = [NSMutableSet set];
    for (NSUInteger i = 0; i < n; i++) {
        MGBackupSeen *s = seen[i];
        for (NSString *key in s->record) {
            [known addObject:key];
            if (here[key] || !s->there || Below(unknown, key) || Below(s->closed, key)) continue;
            MGWebSide *t = [s->used containsObject:key] ? nil : s->files[key];
            if (!t) { if (![emptied containsIndex:i]) [s->place.record set:nil at:key]; continue; }
            NSUInteger slash = [key rangeOfString:@"/"].location;
            // Of a folder that is not in the backup any more, and of what the rules leave out now, nothing was deleted.
            if (slash == NSNotFound || ![b.labels containsObject:[key substringToIndex:slash]]) continue;
            BOOL out = NO;
            for (NSUInteger c = slash + 2; !out && c <= key.length; c++) if (c == key.length || [key characterAtIndex:c] == '/') out = [b skips:[key substringToIndex:c]];
            if (out) continue;
            MGBackupFile *f = gone[key];
            if (!f) {
                f = gone[key] = [MGBackupFile new];
                f->key = key;
                f->size = s->record[key]->size;
                f->time = s->record[key]->time;
                for (NSUInteger k = 0; k < n; k++) { f->states[k] = MGBackupNone; f->thereSize[k] = -1; }
            }
            f->states[i] = MGBackupGone;
            f->thereSize[i] = t->size;
            f->thereTime[i] = t->time;
            f->names[i] = t->name;
        }
    }
    [all addObjectsFromArray:gone.allValues];
    look->_files = [all sortedArrayUsingComparator:^(MGBackupFile *x, MGBackupFile *y) { return [x->key compare:y->key options:NSCaseInsensitiveSearch | NSNumericSearch]; }];
    look->_away = away;
    look->_emptied = emptied;
    look->_foreign = foreign;
    look->_skipped = [skipped sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    look->_closed = closed;
    look->_missing = missing;
    look->_alarm = Alarm(here, known, changed);
    return look;
}

- (MGBackupState)stateOf:(MGBackupFile *)f in:(MGBackupSeen *)s at:(NSUInteger)i here:(NSDictionary<NSString *, MGBackupFile *> *)here {
    MGWebEntry *e = s->record[f->key];
    BOOL unchanged = e && e->size == f->size && e->time == f->time;
    f->thereSize[i] = -1;
    if (!s->there) return unchanged ? MGBackupSame : e ? MGBackupChanged : MGBackupNew;
    MGWebSide *t = s->files[f->key];
    if (!t) {
        // The case of a letter may be another one there.
        NSString *other = s->low[f->key.lowercaseString];
        if (other && !here[other]) t = s->files[other];
        if (t) [s->used addObject:other];
    }
    if (!t) {
        if ([s->place refuses:_backup.isEncrypted ? [f->key stringByAppendingString:@".mgenc"] : f->key]) return MGBackupRefused;
        if (Below(s->closed, f->key)) return unchanged ? MGBackupSame : e ? MGBackupChanged : MGBackupOdd;   // the list of that folder is not on this Mac
        return e ? MGBackupMissing : MGBackupNew;
    }
    f->thereSize[i] = t->size;
    f->thereTime[i] = t->time;
    f->names[i] = t->name;
    MGWebEntry *begun = s->begun[f->key];
    if (begun) {
        // The program ended just after this file had arrived, before that was written down.
        if (begun->thereSize == t->size && Near(begun->thereTime, t->time)) {
            [s->place.record set:e = begun at:f->key];
            unchanged = e->size == f->size && e->time == f->time;
        }
        [s->place.record ended:f->key];
    }
    if (!e) {
        // Copied from here before this list existed, for example by an earlier system on this Mac.
        int64_t size = _backup.isEncrypted ? [MGTools encryptedSize:f->size] : f->size;
        if (s->foreign || t->size != size || !Near(t->time, f->time / (int64_t)NSEC_PER_SEC)) return [self isLeft:f in:s at:i] ? MGBackupLeft : MGBackupOther;
        [self note:f in:s at:i sum:nil];
        return MGBackupSame;
    }
    BOOL same = e->thereSize == t->size && Near(e->thereTime, t->time);
    if (!same && e->thereSize == t->size && !t->link && e->sum) {
        // Some programs give a file another time when they have sent it.
        same = [MGWebSum([s->place.folder stringByAppendingPathComponent:t->name]) isEqualToString:e->sum];
        if (same) {
            MGWebEntry *new = [MGWebEntry new];
            new->size = e->size; new->time = e->time; new->mode = e->mode; new->when = e->when; new->sum = e->sum;
            new->thereSize = t->size; new->thereTime = t->time;
            [s->place.record set:new at:f->key];
        }
    }
    if (same) return unchanged ? MGBackupSame : MGBackupChanged;
    return [self isLeft:f in:s at:i] ? MGBackupLeft : MGBackupOdd;
}

- (BOOL)isLeft:(MGBackupFile *)f in:(MGBackupSeen *)s at:(NSUInteger)i {
    MGWebEntry *e = s->left[f->key];
    return e && e->size == f->size && e->time == f->time;
}
- (void)note:(MGBackupFile *)f in:(MGBackupSeen *)s at:(NSUInteger)i sum:(NSString *)sum {
    MGWebEntry *e = [MGWebEntry new];
    e->size = f->size; e->time = f->time; e->thereSize = f->thereSize[i]; e->thereTime = f->thereTime[i]; e->sum = sum;
    e->when = time(NULL);
    [s->place.record set:e at:f->key];
}

- (NSArray<MGBackupFile *> *)goingTo:(NSUInteger)place {
    return [_files filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGBackupFile *f, id x) { return f->path && !f->onlyThere && !f->secret && MGBackupGoes(f->states[place]); }]];
}

/// Programs that lock files for a ransom change all of them within minutes, and mostly give them a new ending.
static NSString *Alarm(NSDictionary<NSString *, MGBackupFile *> *here, NSSet<NSString *> *known, NSSet<NSString *> *changed) {
    enum { Many = 20 };
    if (!known.count) return nil;
    NSMutableSet<NSString *> *stems = [NSMutableSet set];
    for (NSString *key in known) if (!here[key]) [stems addObject:key.stringByDeletingPathExtension];
    NSCountedSet<NSString *> *endings = [NSCountedSet set];
    if (stems.count) for (NSString *key in here) {
        if ([known containsObject:key] || !key.pathExtension.length) continue;
        NSString *old = key.stringByDeletingPathExtension;   // "a.docx.locked" or "a.locked" instead of "a.docx"
        if (([known containsObject:old] && !here[old]) || [stems containsObject:old]) [endings addObject:key.pathExtension.lowercaseString];
    }
    for (NSString *e in endings) if ([endings countForObject:e] > Many)
        return [NSString stringWithFormat:L(@"%@ files have got the new ending “%@” at once. If it was not you, copy nothing and check this computer."), MGFormatCount([endings countForObject:e]), [@"." stringByAppendingString:e]];
    if (changed.count > Many && changed.count * 10 > known.count * 3)
        return [NSString stringWithFormat:L(@"%@ of %@ files have changed at once. If it was not you, copy nothing and check this computer."), MGFormatCount(changed.count), MGFormatCount(known.count)];
    return nil;
}
@end
