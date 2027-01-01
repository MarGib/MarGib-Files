// Books: EPUB, MOBI and AZW3. The program for archives reads them, in a process of its own; what it sends is described in
// shared/archives/README.md, "Reading a book". Nothing here knows about windows.
#import <Foundation/Foundation.h>

/// Where something is in a book: a block, and a letter of its text. Stays the same with every size of letters. In a PDF file: a page,
/// and how far down.
typedef struct { uint32_t block, at; } MGBookPlace;
static inline BOOL MGBookPlaceBefore(MGBookPlace a, MGBookPlace b) { return a.block != b.block ? a.block < b.block : a.at < b.at; }
static inline BOOL MGBookPlaceSame(MGBookPlace a, MGBookPlace b) { return a.block == b.block && a.at == b.at; }

typedef NS_ENUM(uint8_t, MGBlockKind) {
    MGBlockParagraph, MGBlockHeading, MGBlockItem, MGBlockQuote, MGBlockCode, MGBlockCell, MGBlockCaption, MGBlockPicture, MGBlockRule,
};
typedef NS_ENUM(uint8_t, MGBlockAlign) { MGAlignOwn, MGAlignLeft, MGAlignMiddle, MGAlignRight };
typedef NS_OPTIONS(uint8_t, MGBlockAbout) {
    MGBlockNewPage = 1, MGBlockSpaceBefore = 2, MGBlockRowStart = 4, MGBlockHeadCell = 8, MGBlockTableStart = 16,
    MGBlockGoesOn = 128,     // a very long block is cut into pieces, and this one is not the first of them
};
typedef NS_OPTIONS(uint8_t, MGLetters) {
    MGLettersBold = 1, MGLettersItalic = 2, MGLettersUnderlined = 4, MGLettersStruck = 8, MGLettersRaised = 16, MGLettersLowered = 32, MGLettersTyped = 64,
    MGLettersPicture = 128,
};
/// Letters of one look. It ends where the next one starts. `number` is that of a link, from 1, or of a picture.
typedef struct { uint32_t start, number; uint8_t style; } MGRun;

enum { MGNoItemNumber = UINT32_MAX };

/// Public ivars on purpose: a dictionary has a hundred thousand of these.
@interface MGBookBlock : NSObject {
@public
    NSString *text;          // a picture is one sign, U+FFFC
    NSString *words;         // that stand for the picture of a block that is one
    MGRun *runs;
    uint32_t runCount;
    uint32_t value;          // of an item its number, 0 for a bullet, MGNoItemNumber when it only goes on; of a cell its columns and rows
    MGBlockKind kind;
    uint8_t level;
    MGBlockAlign align;
    MGBlockAbout about;
}
/// The run in which a letter is, or NULL.
- (const MGRun *)runAt:(uint32_t)letter;
@end

/// A line of the contents.
@interface MGChapter : NSObject { @public NSString *title; uint8_t level; MGBookPlace place; }
@end

/// Where a link leads: to a place, to an address, or nowhere.
@interface MGBookLink : NSObject { @public BOOL hasPlace, isNote; MGBookPlace place; NSString *address; }
@end

@interface MGBook : NSObject {
@public
    NSString *path, *title, *authors, *language, *publisher, *year;
    BOOL isLocked;           // sold in a way that only the program of the shop opens
    BOOL isFixed;            // every page was made for one look, which does not come out here
    NSData *cover;
    NSArray<MGBookBlock *> *blocks;
    NSArray<MGChapter *> *chapters;
    NSArray<MGBookLink *> *links;                       // by their numbers, from 1
    NSDictionary<NSNumber *, NSValue *> *pictures;      // sizes, as NSSize
}
/// The whole book but its pictures. Blocks; not for the main thread.
+ (instancetype)read:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// Only names and cover, in a few milliseconds also for a large book.
+ (instancetype)coverOf:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// What is in some of the pictures, by their numbers. Those that are damaged are missing.
- (NSDictionary<NSNumber *, NSData *> *)read:(NSIndexSet *)numbers cancelled:(BOOL (^)(void))cancelled;
/// By the ending of the name.
+ (BOOL)reads:(NSString *)name;
/// Knows the book again when its file has another name or folder, without telling what it is.
@property (readonly) NSString *key;
@end

/// Where the reader has stopped in each book and the bookmarks, for the last 500 books. Lies with the data of the program, not in the settings.
@interface MGBookPlaces : NSObject
/// Values of MGBookPlace. Without a place the book was never open, or is at its cover.
+ (void)of:(NSString *)key place:(MGBookPlace *)place known:(BOOL *)known marks:(NSArray<NSValue *> **)marks;
+ (void)keep:(NSString *)key place:(const MGBookPlace *)place marks:(NSArray<NSValue *> *)marks;
+ (void)forgetAll;
/// Whether places are kept ("bookPlaces" in the settings). Bookmarks always are: a person sets them.
@property (class, readonly) BOOL isOn;
/// Tests have their own.
@property (class, copy) NSString *file;
@end

static inline NSValue *MGBookPlaceValue(MGBookPlace p) { return [NSValue valueWithBytes:&p objCType:@encode(MGBookPlace)]; }
static inline MGBookPlace MGBookPlaceOf(NSValue *v) { MGBookPlace p = { 0, 0 }; [v getValue:&p size:sizeof p]; return p; }
