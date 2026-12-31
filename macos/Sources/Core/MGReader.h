// The other side of the program that reads and makes archives. It is a process of its own, because damaged and harmful archives are
// common: it can be ended at any time, and it has no way to write a file. Its protocol is in shared/archives/README.md.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGReading) {
    MGReadingWell, MGReadingNoArchive, MGReadingDamaged, MGReadingNeedsPassword, MGReadingWrongPassword, MGReadingUnsupported,
    MGReadingDisk, MGReadingMemory, MGReadingTooMany,
    // Not from the program itself.
    MGReadingCancelled = 100, MGReadingNoProgram,
};

/// Everything blocks, so never on the main thread, and each one belongs to one thread.
@interface MGReader : NSObject {
@public
    const uint8_t *body;     // of the last frame, until the next one
    NSUInteger length;
    MGReading code;          // of the last 'Z' or 'X'
}
/// Where the program is. Tests have their own.
@property (class, copy) NSString *program;
/// `command` is "list", "read" or "test". `numbers` are the entries to read; nil means all.
+ (instancetype)start:(NSString *)command parts:(NSArray<NSString *> *)parts password:(NSString *)password numbers:(NSIndexSet *)numbers
            cancelled:(BOOL (^)(void))cancelled;
/// Its error output only says something, and the archive goes to `file`.
+ (instancetype)packTo:(int)file cancelled:(BOOL (^)(void))cancelled;
/// The kind of the next frame. An end that nobody announced is an 'X' as well.
- (char)next;
/// NO when the program does not listen any more, or the work was cancelled.
- (BOOL)send:(char)kind bytes:(const void *)bytes length:(NSUInteger)size;
/// For packing: no more comes. nil when all went well.
- (NSError *)finish;
/// Stops the program and waits until it is gone, so that nothing more comes into the file.
- (void)end;
/// Of `code`, in the words of the user; nil when all is well.
@property (readonly) NSError *error;
@end

static inline uint32_t MGShort(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static inline uint64_t MGLong(const uint8_t *p) { return MGShort(p) | (uint64_t)MGShort(p + 4) << 32; }
static inline void MGPutShort(uint8_t *p, uint32_t v) { for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> 8 * i); }
static inline void MGPutLong(uint8_t *p, uint64_t v) { MGPutShort(p, (uint32_t)v); MGPutShort(p + 4, (uint32_t)(v >> 32)); }
