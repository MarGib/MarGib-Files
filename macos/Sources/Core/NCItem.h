// One row of a panel: a file, a folder, or the ".." entry.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, NCKind) {
    NCKindOther, NCKindParent, NCKindFolder, NCKindRemoteFolder, NCKindApp, NCKindImage, NCKindPDF,
    NCKindDocument, NCKindSheet, NCKindArchive, NCKindAudio, NCKindVideo, NCKindCode, NCKindText, NCKindLink,
    NCKindCount
};

typedef NS_ENUM(uint8_t, NCCompare) { NCCompareNone, NCCompareUnique, NCCompareNewer, NCCompareDifferent };

/// Finder label numbers, as stored in FinderInfo and used by NSURLLabelNumberKey.
typedef NS_ENUM(uint8_t, NCTag) { NCTagNone = 0, NCTagGreen = 2, NCTagPurple = 3, NCTagBlue = 4, NCTagRed = 6, NCTagOrange = 7 };

typedef NS_OPTIONS(uint8_t, NCAttributes) {
    NCAttrReadOnly = 1, NCAttrHidden = 2, NCAttrLink = 4, NCAttrExecutable = 8,
};

/// Public ivars on purpose: a folder can hold 100 000 of these, and sorting and drawing read them constantly.
@interface NCItem : NSObject {
@public
    NSString *name;
    NSString *directory;
    NSString *extension;     // upper case, empty for folders
    int64_t size;            // folders: 0 until sizeKnown
    time_t modified;
    double sizeRatio;        // 0...1 relative to the largest item in the panel
    NCKind kind;
    NCCompare compare;
    NCTag tag;
    NCAttributes attributes;
    BOOL isFolder, isParent, isRemote, isPackage, sizeKnown, marked;
    BOOL inCloud;            // a file whose content is not on this Mac
}
+ (instancetype)itemWithName:(NSString *)name directory:(NSString *)directory folder:(BOOL)isFolder;
/// Reads one file from disk; nil when it does not exist.
+ (instancetype)itemAtPath:(NSString *)path;
+ (instancetype)parentItemForDirectory:(NSString *)directory remote:(BOOL)remote;

@property (readonly) NSString *path;
@property (readonly) NSString *sizeText;
@property (readonly) NSString *modifiedText;
@property (readonly) NSString *attributesText;
/// Must be called on a freshly created item before sorting by name.
- (void)prepareSortKey;
- (NSComparisonResult)compareName:(NCItem *)other;
/// Whether the name contains a text from +searchKey:, whatever the case and the accents. Safe on many threads,
/// each with items of its own. The first call prepares the name, the next ones only compare bytes.
/// Takes plain bytes: threads that all retain one key object would mostly wait for each other.
- (BOOL)nameContains:(const void *)key length:(NSUInteger)length;
+ (NSData *)searchKey:(NSString *)text;
@end

NSString *NCFormatBytes(int64_t bytes);
/// Short, for disks: "908 GB", "1.6 GB", "3.6 TB". With `whole`, in the unit of that size and without its name.
NSString *NCFormatSpace(int64_t bytes, int64_t whole);
/// 12 345
NSString *NCFormatCount(NSUInteger count);
NSString *NCFormatDate(time_t t);
