#import "MGProjects.h"

NSNotificationName const MGProjectsChanged = @"MGProjectsChanged";
static NSString *const Repository = @"git";

@implementation MGProject
/// nil for what is no repository, or damaged.
+ (instancetype)read:(NSDictionary *)entry {
    if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"kind"] isEqual:Repository]) return nil;
    NSString *path = entry[@"path"], *name = entry[@"name"];
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath) return nil;
    MGProject *p = [self new];
    p->_path = path;
    p->_name = [name isKindOfClass:NSString.class] && name.length ? name : path.lastPathComponent;
    return p;
}
@end

@implementation MGProjects { NSString *_key; }

- (instancetype)initWithKey:(NSString *)key { if ((self = [super init])) _key = key; return self; }
+ (MGProjects *)shared {
    static MGProjects *shared;
    if (!shared) shared = [[self alloc] initWithKey:@"projects"];
    return shared;
}

- (NSArray *)entries { return [NSUserDefaults.standardUserDefaults arrayForKey:_key] ?: @[]; }
- (void)setEntries:(NSArray *)entries {
    [NSUserDefaults.standardUserDefaults setObject:entries forKey:_key];
    [NSNotificationCenter.defaultCenter postNotificationName:MGProjectsChanged object:self];
}

- (NSArray<MGProject *> *)repositories {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *e in self.entries) { MGProject *p = [MGProject read:e]; if (p) [all addObject:p]; }
    return all;
}
- (BOOL)has:(NSString *)path { return [[self.repositories valueForKey:@"path"] containsObject:path]; }
- (void)add:(NSString *)path {
    if (path && ![self has:path]) self.entries = [self.entries arrayByAddingObject:@{ @"kind": Repository, @"path": path, @"name": path.lastPathComponent }];
}
- (void)remove:(NSString *)path {
    NSMutableArray *rest = [NSMutableArray array];
    for (NSDictionary *e in self.entries) if (![[MGProject read:e].path isEqualToString:path]) [rest addObject:e];
    self.entries = rest;
}

static BOOL IsLike(NSDictionary *e, NSDictionary *like) {
    if (![e isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *key in like) if (![e[key] isEqual:like[key]]) return NO;
    return YES;
}
- (NSArray<NSDictionary *> *)entriesOf:(NSString *)kind {
    return [self.entries filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id e, id b) { return IsLike(e, @{ @"kind": kind }); }]];
}
- (void)setEntry:(NSDictionary *)entry same:(NSArray<NSString *> *)keys {
    NSMutableArray *all = [self.entries mutableCopy];
    NSUInteger at = [all indexOfObjectPassingTest:^BOOL(id e, NSUInteger i, BOOL *stop) { return IsLike(e, [entry dictionaryWithValuesForKeys:keys]); }];
    if (at == NSNotFound) [all addObject:entry]; else all[at] = entry;
    self.entries = all;
}
- (void)removeEntry:(NSDictionary *)like {
    self.entries = [self.entries filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id e, id b) { return !IsLike(e, like); }]];
}
@end

@implementation MGProjectState
+ (instancetype)of:(NSString *)path program:(MGGitProgram *)program {
    MGProjectState *quiet = [self new];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) quiet->_kind = MGProjectGone;
    MGGitPlace *place = quiet->_kind ? nil : [MGGitPlace find:path];
    if (![place.root isEqualToString:path] || !program) return quiet;
    MGGitStatus *status = [[[MGGit alloc] initWithPlace:place program:program trust:MGGitTrust.shared] status:@"" error:nil];
    return [self of:status in:place] ?: quiet;
}
+ (instancetype)of:(MGGitStatus *)status in:(MGGitPlace *)place {
    if (!status || status.isPartial) return nil;
    MGProjectState *s = [self new];
    s->_kind = MGProjectKnown;
    s->_changes = status.changes.count;
    s->_ahead = MAX(status.ahead, 0);
    s->_behind = MAX(status.behind, 0);
    s->_hasServer = [place.config addressFor:status.branch].kind != MGGitServerNone;
    s->_asked = place.lastFetch;
    return s;
}
@end
