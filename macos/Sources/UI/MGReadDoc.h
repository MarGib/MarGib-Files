// A book or a PDF file that is open, as pages: how many, how large, what they look like in any size, their text and the contents.
// Everything is read and drawn on a thread of its own, and the answers come back on the main one.
#import "MGBookPages.h"
#import "MGUI.h"

/// What the pages depend on. `turned` counts quarters to the right, for PDF.
typedef struct { MGBookLook look; MGPaper paper; int turned; } MGDress;

/// The pages: how large they are at 100%, where in the text they begin, and the contents.
@interface MGReadPlan : NSObject {
@public
    CGSize *sizes;
    MGBookPlace *places;
    NSUInteger count;
    NSArray<MGChapter *> *chapters;
    BOOL isPart;      // the other pages are still to come
}
- (NSUInteger)pageOf:(MGBookPlace)place;
/// The line of the contents in which a page is, or NSNotFound.
- (NSUInteger)chapterOf:(NSUInteger)page;
@end

/// Something that was asked for and can be left.
@interface MGReadAsk : NSObject { @public volatile BOOL dropped; }
@end

@interface MGHit : NSObject { @public NSString *before, *words, *after; MGBookPlace place; }   // in PDF a page, and a letter of it
@end

@interface MGReadDoc : NSObject
/// A `problem` without text means: another program should try it.
/// Of a long book only the pages that are seen first may be ready; `dress:then:` gives all of them.
+ (void)open:(NSString *)path dress:(MGDress)dress asBook:(BOOL)asBook then:(void (^)(MGReadDoc *doc, NSString *problem))then;
@property (readonly) NSString *path, *title, *authors, *key;
@property (readonly) BOOL isBook, isFixed, isLocked;
/// A PDF file that waits for its password. Until then there are no pages and no plan.
@property (readonly) BOOL needsPassword;
- (void)unlock:(NSString *)password then:(void (^)(BOOL fits))then;
@property (readonly) MGReadPlan *plan;
/// `then` comes only for the last of several changes.
- (void)dress:(MGDress)dress then:(MGBlock)then;
/// A page `width` points of the screen wide, with `words` marked. `make` turns the points into what is wanted, still on the other thread.
- (MGReadAsk *)sheet:(NSUInteger)page width:(size_t)width words:(NSData *)words make:(id (^)(CGContextRef points))make then:(void (^)(id made))then;
- (MGReadAsk *)text:(NSUInteger)page then:(void (^)(MGPageText *text))then;
/// The text at a place, for a note that is shown without going there.
- (void)note:(MGBookPlace)place then:(void (^)(NSString *text))then;
/// `found` comes again and again with more, and with `over` at the end.
- (MGReadAsk *)find:(NSData *)words found:(void (^)(NSArray<MGHit *> *hits, BOOL over))found;
- (void)close;
@end

/// The cover of a book, or one made of its title. NULL when it cannot be read. Blocks; not for the main thread.
CGImageRef MGCoverPicture(NSString *path, size_t width) CF_RETURNS_RETAINED;

/// How many points high a page is when it is `width` points wide.
static inline size_t MGSheetHigh(CGSize page, size_t width) { return MIN((size_t)16000, MGPageHeight(page, width)); }
