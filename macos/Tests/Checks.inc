// What all tests need: counting, and a temporary folder of their own.
#import <Foundation/Foundation.h>
#import <sys/time.h>

static int failures, checks;
static NSString *root;

#define CHECK(condition, ...) do { checks++; if (!(condition)) { failures++; \
    fprintf(stderr, "FAIL %s:%d  %s  %s\n", __func__, __LINE__, #condition, [NSString stringWithFormat:@"" __VA_ARGS__].UTF8String); } } while (0)
#define EQUAL(a, b) do { id _a = (a), _b = (b); CHECK([_a isEqual:_b], @"got %@, expected %@", _a, _b); } while (0)

static NSString *P(NSString *relative) { return [root stringByAppendingPathComponent:relative]; }
__attribute__((unused)) static void Write(NSString *relative, NSString *text) {
    [NSFileManager.defaultManager createDirectoryAtPath:P(relative).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:P(relative) atomically:NO encoding:NSUTF8StringEncoding error:nil];
}
__attribute__((unused)) static NSString *Read(NSString *relative) { return [NSString stringWithContentsOfFile:P(relative) encoding:NSUTF8StringEncoding error:nil]; }
__attribute__((unused)) static void MakeFolder(NSString *relative) { [NSFileManager.defaultManager createDirectoryAtPath:P(relative) withIntermediateDirectories:YES attributes:nil error:nil]; }
__attribute__((unused)) static void SetDate(NSString *relative, time_t t) {
    struct timeval times[2] = { { t, 0 }, { t, 0 } };
    utimes(P(relative).fileSystemRepresentation, times);
}
