#import "MGPlan.h"
#import <fts.h>
#import <sys/stat.h>

/// The clock of a phone may be in another time zone.
static BOOL IsSameTime(time_t a, time_t b) {
    long long apart = llabs((long long)a - b);
    return apart <= 2 || (apart <= 14 * 3600 && (apart % 900 <= 2 || apart % 900 >= 898));
}

@implementation MGThere
+ (instancetype)at:(NSString *)path {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode)) return nil;
    MGThere *t = [self new];
    t->path = path;
    t->size = st.st_size;
    t->date = st.st_mtimespec;
    return t;
}
- (BOOL)hasDateOf:(MGPhoto *)photo { return photo->date > 0 && IsSameTime(date.tv_sec, photo->date); }
@end

@implementation MGTarget {
    NSMutableDictionary<NSString *, NSMutableArray<MGThere *> *> *_names;
    NSMutableDictionary<NSNumber *, NSMutableArray<MGThere *> *> *_sizes;
    NSMapTable<MGJournal *, NSString *> *_places;   // where the folders of earlier work are now
    uint8_t *_marks;
}
- (const uint8_t *)marks { return _marks; }
- (void)dealloc { free(_marks); }

/// "a (2).jpg" is a copy of "a.jpg", and so is "a 2.jpg" from older versions of this program.
static NSString *WithoutNumber(NSString *name) {
    NSString *stem = name.stringByDeletingPathExtension, *ending = name.pathExtension;
    NSUInteger end = stem.length, digits = 0;
    BOOL closed = end && [stem characterAtIndex:end - 1] == ')';
    end -= closed;
    while (digits < MIN(4, end) && isdigit([stem characterAtIndex:end - digits - 1])) digits++;
    NSString *before = closed ? @" (" : @" ";
    if (!digits || end - digits <= before.length || ![[stem substringToIndex:end - digits] hasSuffix:before]) return nil;
    stem = [stem substringToIndex:end - digits - before.length];
    return ending.length ? [stem stringByAppendingPathExtension:ending] : stem;
}

static void Add(NSMutableDictionary *all, id key, MGThere *t) {
    NSMutableArray *list = all[key];
    if (list) [list addObject:t]; else all[key] = [NSMutableArray arrayWithObject:t];
}

+ (instancetype)read:(NSString *)folder journals:(NSArray<MGJournal *> *)journals phone:(NSString *)phone disk:(MGCopyDisk *)disk cancelled:(BOOL (^)(void))cancelled {
    MGTarget *me = [self new];
    me->_folder = folder;
    me->_volume = [disk volumeOf:folder];
    me->_room = [disk roomAt:folder];
    me->_past = [[MGPast alloc] initWithJournals:journals phone:phone];
    me->_names = [NSMutableDictionary dictionary];
    me->_sizes = [NSMutableDictionary dictionary];
    me->_places = [NSMapTable strongToStrongObjectsMapTable];
    for (MGJournal *j in journals) { NSString *place = [j targetOn:disk]; if (place) [me->_places setObject:place forKey:j]; }
    char *roots[] = { (char *)folder.fileSystemRepresentation, NULL };
    FTS *tree = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    for (FTSENT *e; tree && (e = fts_read(tree));) {
        if (cancelled && cancelled()) break;
        if (e->fts_info == FTS_D && e->fts_level && (e->fts_name[0] == '.' || e->fts_level > 32)) fts_set(tree, e, FTS_SKIP);
        if (e->fts_info != FTS_F || e->fts_name[0] == '.') continue;
        @autoreleasepool {
            NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:e->fts_path length:e->fts_pathlen], *name = path.lastPathComponent;
            if (!MGKindOf(name)) continue;
            MGThere *t = [MGThere new];
            t->path = path;
            t->size = e->fts_statp->st_size;
            t->date = e->fts_statp->st_mtimespec;
            NSString *plain = WithoutNumber(name);
            if (plain) Add(me->_names, MGNameKey(plain), t);
            Add(me->_names, MGNameKey(name), t);
            Add(me->_sizes, @(t->size), t);
        }
    }
    if (tree) fts_close(tree);
    return me;
}

- (NSString *)pathOf:(MGCopy *)copy {
    NSString *place = [_places objectForKey:[_past journalOf:copy]];
    return place && copy->place ? [place stringByAppendingPathComponent:copy->place] : nil;
}

- (MGCopy *)knownCopyOf:(MGPhoto *)photo at:(NSString **)path without:(NSSet<NSString *> *)bad {
    MGCopy *best = nil;
    for (MGCopy *c in [_past copiesOf:photo]) {
        if (![[_past journalOf:c].volume isEqualToString:_volume]) continue;
        NSString *p = [self pathOf:c];
        MGThere *there = [p hasPrefix:[_folder stringByAppendingString:@"/"]] && ![bad containsObject:p] ? [MGThere at:p] : nil;
        if (!there || there->size != c->length) continue;
        BOOL sure = [there hasDateOf:photo];
        if (best && !sure) continue;
        best = c;
        *path = p;
        if (sure) break;
    }
    return best;
}

- (MGThere *)probableCopyOf:(MGPhoto *)photo used:(NSSet<NSString *> *)used {
    if (photo->size <= 0) return nil;
    MGThere *best = nil;
    for (MGThere *t in _names[MGNameKey(MGSafeName(photo->name))]) {
        if (t->size != photo->size || [used containsObject:t->path]) continue;
        if (photo->date > 0 && IsSameTime(t->date.tv_sec, photo->date)) return t;
        if (!best && MGDateInName(photo->name)) best = t;
    }
    return best;
}

- (NSArray<MGThere *> *)filesOfSize:(int64_t)size { return _sizes[@(size)]; }

- (void)match:(MGAlbum *)album cancelled:(BOOL (^)(void))cancelled {
    uint8_t *marks = calloc(album.photos.count + 1, 1);
    NSMutableSet<NSString *> *used = [NSMutableSet set];
    NSMutableIndexSet *checked = [NSMutableIndexSet indexSet];
    NSUInteger i = 0;
    for (MGPhoto *p in album.photos) {
        @autoreleasepool {
            if (i % 256 == 0 && cancelled && cancelled()) break;
            NSString *path = nil;
            // With another date it may be another photo. Copying looks into it; until then it counts as not copied.
            MGCopy *known = [self knownCopyOf:p at:&path without:nil];
            if (known) { if (p->date > 0 && ![[MGThere at:path] hasDateOf:p]) path = nil; }
            else { MGThere *there = [self probableCopyOf:p used:used]; path = there ? there->path : nil; }
            if (path) { marks[i] = 1; [used addObject:path]; if (known && known->checkedOnce) [checked addIndex:i]; }
            else for (MGCopy *c in [_past copiesOf:p]) if (![[_past journalOf:c].volume isEqualToString:_volume]) marks[i] = 2;
            i++;
        }
    }
    free(_marks);
    _marks = marks;
    _checked = checked;
}
@end

@implementation MGWish
- (instancetype)init { if ((self = [super init])) { _from = LONG_MIN; _to = LONG_MAX; } return self; }
@end

@implementation MGPlan

static void Count(MGAmount *a, int64_t size) { a->files++; a->bytes += size; }

+ (instancetype)planFor:(MGWish *)wish album:(MGAlbum *)album target:(MGTarget *)target {
    MGPlan *me = [self new];
    NSMutableIndexSet *chosen = [NSMutableIndexSet indexSet], *tooLarge = [NSMutableIndexSet indexSet], *partChosen = nil;
    NSArray<MGPhoto *> *photos = album.photos;
    MGRoom room = target.room;
    int64_t block = MAX(1, room.block), largest = room.largestFile ?: INT64_MAX, needed = 0;
    const uint8_t *marks = target.marks;
    BOOL allDates = wish.from == LONG_MIN && wish.to == LONG_MAX, *folders = calloc(album.folders.count + 1, sizeof(BOOL));
    for (NSUInteger f = 0; f < album.folders.count; f++) folders[f] = !wish.folders || [wish.folders containsIndex:f];
    int64_t *sizes = calloc(album->unitCount + 1, sizeof *sizes);   // what has to be written for a unit
    uint32_t *fresh = malloc((album->unitCount + 1) * sizeof *fresh), count = 0;
    for (uint32_t n = 0; n < album->unitCount; n++) {
        MGUnit u = album->units[n];
        const uint32_t *members = album->members + u.first;
        if (!(wish.kinds == MGWantPhotos ? u.hasPhoto : wish.kinds == MGWantFilms ? u.hasFilm : u.hasPhoto || u.hasFilm)) continue;
        if (!allDates && (!u.date || u.date < wish.from || u.date >= wish.to)) continue;
        BOOL wanted = NO;
        for (uint32_t k = 0; k < u.count && !wanted; k++) wanted = wish.only ? [wish.only containsIndex:members[k]] : folders[album->folderOf[members[k]]];
        if (!wanted) continue;
        BOOL isNew = NO;
        for (uint32_t k = 0; k < u.count; k++) {
            uint32_t i = members[k];
            int64_t size = MAX(0, photos[i]->size);
            uint8_t mark = marks ? marks[i] : 0;
            if (mark == 1) Count(&me->there, size);
            else if (mark == 2 && !wish.alsoHere) { Count(&me->elsewhere, size); continue; }
            else if (size > largest) { [tooLarge addIndex:i]; continue; }
            else {
                isNew = YES;
                sizes[n] += (size + block - 1) / block * block;
                Count(&me->copied, size);
                Count(u.hasPhoto ? &me->photos : &me->films, size);
            }
            [chosen addIndex:i];
        }
        needed += sizes[n];
        if (isNew) fresh[count++] = n;
    }
    me->left = room.free - needed;
    int64_t usable = MAX(0, room.free - room.reserve);
    if (room.free && needed > usable) {
        me->missing = needed - usable;
        // One after another until the first that does not fit, so it is clear what is left.
        const MGUnit *units = album->units;
        qsort_b(fresh, count, sizeof *fresh, ^int(const void *a, const void *b) {
            uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
            return units[x].date != units[y].date ? (units[x].date < units[y].date ? -1 : 1) : x < y ? -1 : x > y;
        });
        uint32_t fit = 0;
        while (fit < count && sizes[fresh[fit]] <= usable) usable -= sizes[fresh[fit++]];
        if (fit) {
            partChosen = [chosen mutableCopy];
            for (uint32_t k = 0; k < count; k++) {
                MGUnit u = units[fresh[k]];
                for (uint32_t m = 0; m < u.count; m++) {
                    uint32_t i = album->members[u.first + m];
                    if (k >= fit) [partChosen removeIndex:i];
                    else if ([chosen containsIndex:i] && !(marks && marks[i] == 1)) Count(&me->part, MAX(0, photos[i]->size));
                }
            }
            me->partEnds = units[fresh[fit - 1]].date;
        }
    }
    free(folders);
    free(sizes);
    free(fresh);
    me->_chosen = chosen;
    me->_tooLarge = tooLarge;
    me->_partChosen = partChosen;
    return me;
}
@end
