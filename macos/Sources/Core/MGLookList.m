#import "MGLookList.h"

@interface MGLookFile ()
@property (readwrite) MGItem *item;
@property (readwrite) BOOL gone;
@end
@implementation MGLookFile
- (NSString *)path { return self.item.path; }
@end

@implementation MGLookList {
    NSMutableArray<MGLookFile *> *_files;
    NSMutableDictionary<NSString *, MGLookFile *> *_byPath;
}

/// "ó" can be one sign or two, and the disk may give back the other one than was asked for. It is the same file.
static NSString *Written(NSString *path) { return path.precomposedStringWithCanonicalMapping; }
static BOOL IsPlain(NSString *path) { return [path canBeConvertedToEncoding:NSASCIIStringEncoding]; }

static BOOL Belongs(MGItem *it, MGKind kind) { return it->kind == kind && !it->isFolder && !it->isParent; }

+ (instancetype)items:(NSArray<MGItem *> *)items at:(NSString *)path {
    MGItem *first = nil;
    for (MGItem *it in items) if ([it.path isEqualToString:path]) { first = it; break; }
    if (!first) return nil;
    MGLookList *list = [self new];
    list->_kind = first->kind;
    list->_files = [NSMutableArray array];
    list->_byPath = [NSMutableDictionary dictionary];
    for (MGItem *it in items) {
        if (it == first) list->_index = list->_files.count;
        if (it == first || Belongs(it, first->kind)) [list add:it];
    }
    return list;
}

- (void)add:(MGItem *)item {
    MGLookFile *f = [MGLookFile new];
    f.item = item;
    [_files addObject:f];
    _byPath[item.path] = f;
}

- (NSArray<MGLookFile *> *)files { return _files; }
- (MGLookFile *)current { return _index < _files.count ? _files[_index] : nil; }
- (void)setIndex:(NSUInteger)index {
    if (index >= _files.count) return;
    MGLookFile *old = self.current;
    _index = index;
    if (!old.gone || old == self.current) return;
    // It was only kept so that the way on starts there.
    NSUInteger at = [_files indexOfObjectIdenticalTo:old];
    [_files removeObjectAtIndex:at];
    [_byPath removeObjectForKey:old.path];
    if (at < _index) _index--;
}

- (MGLookFile *)at:(NSString *)path {
    MGLookFile *f = path ? _byPath[path] : nil;
    if (f || !path || IsPlain(path)) return f;
    NSString *written = Written(path);
    for (f in _files) if (!f.item->isRemote && !IsPlain(f.path) && [Written(f.path) isEqualToString:written]) return f;
    return nil;
}
- (void)give:(MGItem *)item to:(MGLookFile *)f {
    [_byPath removeObjectForKey:f.path];
    f.item = item;
    f.gone = NO;
    _byPath[item.path] = f;
}

- (NSUInteger)indexOf:(NSString *)path {
    MGLookFile *f = [self at:path];
    return f ? [_files indexOfObjectIdenticalTo:f] : NSNotFound;
}

- (void)moved:(NSString *)from to:(NSString *)to {
    MGLookFile *f = [self at:from];
    if (!f) return;
    MGItem *old = f.item, *item = old->isRemote ? nil : [MGItem itemAtPath:to];
    if (!item) {
        item = [MGItem itemWithName:to.lastPathComponent directory:to.stringByDeletingLastPathComponent folder:NO];
        item->size = old->size;
        item->modified = old->modified;
        item->isRemote = old->isRemote;
        item->inCloud = old->inCloud;
        item->handle = old->handle;
    }
    [self give:item to:f];
}

- (BOOL)take:(NSArray<MGItem *> *)shown all:(NSArray<MGItem *> *)all {
    BOOL changed = NO;
    NSMutableDictionary<NSString *, MGItem *> *there = [NSMutableDictionary dictionaryWithCapacity:all.count];
    for (MGItem *it in all) if (!it->isFolder && !it->isParent) there[it.path] = it;
    NSMutableDictionary<NSString *, MGItem *> *written;
    MGLookFile *current = self.current;
    NSMutableIndexSet *lost = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _files.count; i++) {
        MGLookFile *f = _files[i];
        MGItem *now = there[f.path];
        if (!now && !f.item->isRemote && !IsPlain(f.path)) {
            if (!written) {
                written = [NSMutableDictionary dictionary];
                for (NSString *path in there) if (!IsPlain(path) && !_byPath[path]) written[Written(path)] = there[path];
            }
            now = written[Written(f.path)];
        }
        if (now) {
            if (f.gone || ![now.path isEqualToString:f.path] || now->size != f.item->size || now->modified != f.item->modified || now->inCloud != f.item->inCloud) changed = YES;
            [self give:now to:f];
        } else if (f == current) {
            changed |= !f.gone;
            f.gone = YES;
        } else {
            [lost addIndex:i];
            [_byPath removeObjectForKey:f.path];
        }
    }
    if (lost.count) {
        [_files removeObjectsAtIndexes:lost];
        _index = [_files indexOfObjectIdenticalTo:current];
        changed = YES;
    }
    if (!_chosen) for (MGItem *it in shown) if (Belongs(it, _kind) && !_byPath[it.path]) { [self add:it]; changed = YES; }
    return changed;
}

- (BOOL)remove:(NSString *)path {
    NSUInteger at = [self indexOf:path];
    if (at == NSNotFound) return _files.count > 0;
    [_byPath removeObjectForKey:_files[at].path];
    [_files removeObjectAtIndex:at];
    if (_index > at || (_index == at && at == _files.count && at)) _index--;
    return _files.count > 0;
}

- (void)insert:(MGItem *)item at:(NSUInteger)index {
    NSUInteger here = [self indexOf:item.path];
    if (here != NSNotFound) { [self give:item to:_files[here]]; return; }
    [self add:item];
    MGLookFile *f = _files.lastObject;
    [_files removeLastObject];
    index = MIN(index, _files.count);
    [_files insertObject:f atIndex:index];
    if (index <= _index && _files.count > 1) _index++;
}
@end
