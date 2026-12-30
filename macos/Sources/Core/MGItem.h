// One row of a panel: a file, a folder, or the ".." entry.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGKind) {
    MGKindOther, MGKindParent, MGKindFolder, MGKindRemoteFolder, MGKindApp, MGKindImage, MGKindPDF,
    MGKindDocument, MGKindSheet, MGKindArchive, MGKindAudio, MGKindVideo, MGKindCode, MGKindText, MGKindLink,
    MGKindCount
};

typedef NS_ENUM(uint8_t, MGCompare) { MGCompareNone, MGCompareUnique, MGCompareNewer, MGCompareDifferent };

/// Finder label numbers, as stored in FinderInfo and used by NSURLLabelNumberKey.
typedef NS_ENUM(uint8_t, MGTag) { MGTagNone = 0, MGTagGreen = 2, MGTagPurple = 3, MGTagBlue = 4, MGTagRed = 6, MGTagOrange = 7 };

typedef NS_OPTIONS(uint8_t, MGAttributes) {
    MGAttrReadOnly = 1, MGAttrHidden = 2, MGAttrLink = 4, MGAttrExecutable = 8,
};

/// Public ivars on purpose: a folder can hold 100 000 of these, and sorting and drawing read them constantly.
@interface MGItem : NSObject {
@public
    NSString *name;
    NSString *directory;
    NSString *extension;     // upper case, empty for folders
    int64_t size;            // folders: 0 until sizeKnown
    time_t modified;
    double sizeRatio;        // 0...1 relative to the largest item in the panel
    MGKind kind;
    MGCompare compare;
    MGTag tag;
    MGAttributes attributes;
    BOOL isFolder, isParent, isRemote, isPackage, sizeKnown, marked;
    BOOL inCloud;            // a file whose content is not on this Mac
    BOOL ignored;            // by Git
    BOOL skipped;            // never sent to the website that it lies in
    uint8_t web;             // '^' to be sent, 'v' newer there, '!' to be decided
    uint8_t sign;            // MGSign, what Git says about it
    BOOL broken;             // a link that leads nowhere
    int mode;                // the rights of a file on a server, -1 when it does not tell
    BOOL copied;             // a file of a phone that has a copy on a disk
    id handle;               // what the space of this file knows it by, until the next list
    NSString *leads;         // the path, when it is not the folder with the name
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
- (NSComparisonResult)compareName:(MGItem *)other;
/// Whether the name contains a text from +searchKey:, whatever the case and the accents. Safe on many threads,
/// each with items of its own. The first call prepares the name, the next ones only compare bytes.
/// Takes plain bytes: threads that all retain one key object would mostly wait for each other.
- (BOOL)nameContains:(const void *)key length:(NSUInteger)length;
+ (NSData *)searchKey:(NSString *)text;
@end

NSString *MGFormatBytes(int64_t bytes);
/// Short, for disks: "908 GB", "1.6 GB", "3.6 TB". With `whole`, in the unit of that size and without its name.
NSString *MGFormatSpace(int64_t bytes, int64_t whole);
/// 12 345
NSString *MGFormatCount(NSUInteger count);
NSString *MGFormatDate(time_t t);
