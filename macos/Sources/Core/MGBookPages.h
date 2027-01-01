// Puts a book on pages, and draws them in any size. A page always has the same size, so the numbers of pages do not depend on the window;
// only another size or kind of letters makes them anew. Core Text breaks the lines. That is nearly all of the work and every block is on
// its own, so several threads share it.
#import "MGBook.h"
#import <CoreGraphics/CoreGraphics.h>

enum { MGPageWide = 520, MGPageHigh = 780 };

typedef NS_ENUM(uint8_t, MGFace) { MGFaceSerif, MGFaceHumanist, MGFaceSans, MGFaceCount };

/// What the reader has chosen about letters.
typedef struct { double size; MGFace face; BOOL isEven; } MGBookLook;
static inline BOOL MGBookLookSame(MGBookLook a, MGBookLook b) { return a.size == b.size && a.face == b.face && a.isEven == b.isEven; }

/// Colours of a page, as 0xRRGGBB. `dim` is for numbers of pages and words below pictures.
/// `bar` is around the pages and `field` where something is typed; the white page has none and takes the light theme. `name` is the one in the settings.
typedef struct { __unsafe_unretained NSString *name; uint32_t back, text, dim, link, bar, field; BOOL isDark, hasGrain; } MGPaper;
enum { MGPaperWhite, MGPaperGrain, MGPaperSepia, MGPaperGreen, MGPaperEvening, MGPaperNight, MGPaperCount };
extern const MGPaper MGPapers[MGPaperCount];

/// The text of a page with the place of each letter: for marking and copying, for what is found, and for links.
@interface MGPageText : NSObject {
@public
    NSString *text;
    CGRect *rects;           // one for each letter, from the top left corner of the page. Those without a width belong to the one before.
    NSMutableArray<NSValue *> *linkRects;   // as NSRect
    NSMutableArray<MGBookLink *> *links;
}
/// From which letter on a place in the book begins.
- (void)starts:(MGBookPlace)place at:(NSUInteger)letter;
/// The letter nearest to a point; the second half of a letter counts for the next one.
- (NSUInteger)nearest:(CGPoint)point;
- (BOOL)has:(CGPoint)point;
/// The link at a point, and its words.
- (MGBookLink *)linkAt:(CGPoint)point words:(NSString **)words;
- (NSRange)wordAt:(NSUInteger)letter;
/// NSNotFound when the place is not on this page.
- (NSUInteger)letterOf:(MGBookPlace)place;
- (BOOL)place:(MGBookPlace *)place of:(NSUInteger)letter;
/// Rectangles of letters beside each other, one for each line.
- (NSArray<NSValue *> *)bands:(NSRange)letters;
/// Everywhere the words are, as from MGPlain.
- (NSArray<NSValue *> *)find:(NSData *)words;
@end

/// Small letters without signs above and below, one for one, so that "zolw" finds "żółw".
NSData *MGPlain(NSString *text);
/// Ranges of `words` in `text`, both from MGPlain.
NSArray<NSValue *> *MGPlainFind(NSData *text, NSData *words);

/// Pictures of the book that are ready. Only those of the last pages are kept.
@interface MGBookShelf : NSObject
- (CGImageRef)picture:(uint32_t)number;
- (BOOL)knows:(uint32_t)number;
/// `largest` is how many points of the screen it can take.
- (void)add:(NSData *)content number:(uint32_t)number largest:(CGSize)largest;
/// Lets go of the oldest ones.
- (void)trim:(NSUInteger)most;
- (void)clear;
@end
/// Read no larger than it is needed; the caller owns it.
CGImageRef MGBookPicture(NSData *content, CGSize largest) CF_RETURNS_RETAINED;

@interface MGBookPages : NSObject
/// nil when `stopped` says so. The cover is page 0. `blocks` can be a part of the book; then the numbers of its pages are not right.
+ (instancetype)of:(MGBook *)book look:(MGBookLook)look blocks:(NSRange)blocks stopped:(BOOL (^)(void))stopped;
/// The blocks around a place, which can be laid out at once: from the page break before it, as the pages look the same then.
/// Length 0 when this would be most of the book.
+ (NSRange)around:(MGBookPlace)place of:(MGBook *)book;
@property (readonly) MGBook *book;
@property (readonly) MGBookLook look;
@property (readonly) NSRange blocks;
@property (readonly) BOOL isPart;
@property (readonly) NSUInteger count;
- (MGBookPlace)placeOf:(NSUInteger)page;
/// The numbers of the pictures on a page.
- (NSIndexSet *)picturesOn:(NSUInteger)page;
/// Draws a page `width` points wide into `to`, whose origin is at the bottom as usual. `title` stands above the text.
- (void)draw:(NSUInteger)page to:(CGContextRef)to width:(size_t)width paper:(MGPaper)paper shelf:(MGBookShelf *)shelf title:(NSString *)title;
- (MGPageText *)textOf:(NSUInteger)page;
/// What stands above the text: the book on the left pages, its chapter on the right ones, nothing above a chapter that begins.
- (NSString *)titleOf:(NSUInteger)page;
@end

/// As many points high as a page of this width. Drawing and showing use the same.
static inline size_t MGPageHeight(CGSize page, size_t width) { return (size_t)MAX(1, llround(page.height * (double)width / page.width)); }
/// The first page: the cover, or the title and the authors when the book has none.
void MGDrawCover(MGBook *book, CGContextRef to, size_t width, MGPaper paper);
/// For a page of so many points; points as blue, green, red. The caller owns it.
CGContextRef MGPageContext(size_t width, size_t height) CF_RETURNS_RETAINED;
