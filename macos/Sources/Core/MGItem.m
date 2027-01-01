#import "MGItem.h"
#import "MGLocalization.h"
#import <CoreServices/CoreServices.h>
#import <sys/stat.h>

NSString *MGFormatBytes(int64_t b) {
    if (b >= 1LL << 30) return MGDecimal([NSString stringWithFormat:@"%.2f GB", b / 1073741824.0]);
    if (b >= 1LL << 20) return MGDecimal([NSString stringWithFormat:@"%.1f MB", b / 1048576.0]);
    if (b >= 1LL << 10) return MGDecimal([NSString stringWithFormat:@"%.1f KB", b / 1024.0]);
    return [NSString stringWithFormat:@"%lld B", b];
}

NSString *MGFormatSpace(int64_t bytes, int64_t whole) {
    static NSString *units[] = { @"KB", @"MB", @"GB", @"TB", @"PB" };
    int unit = 0;
    double size = (whole ?: bytes) / 1024.0, n = bytes / 1024.0;
    while (size >= 1000 && unit < 4) { size /= 1024; n /= 1024; unit++; }   // never four digits
    NSString *text = MGDecimal([NSString stringWithFormat:size < 99.5 ? @"%.1f" : @"%.0f", n]);
    return whole ? text : [NSString stringWithFormat:@"%@ %@", text, units[unit]];
}

NSString *MGFormatCount(NSUInteger n) {
    return n < 1000 ? [NSString stringWithFormat:@"%lu", n] : [NSString stringWithFormat:@"%@\u202f%03lu", MGFormatCount(n / 1000), n % 1000];   // a narrow space that does not break
}

NSString *MGFormatDate(time_t t) {
    if (!t) return @"—";
    struct tm tm;
    char buf[32];
    localtime_r(&t, &tm);
    strftime(buf, sizeof buf, "%Y-%m-%d %H:%M", &tm);
    return @(buf);
}

static MGKind KindForExtension(NSString *ext) {
    static NSDictionary<NSString *, NSNumber *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const struct { MGKind kind; const char *list; } groups[] = {
            { MGKindApp, "APP PKG MPKG COMMAND SH ZSH BASH TOOL WORKFLOW SCPT EXE MSI BAT CMD PS1 JAR" },
            { MGKindImage, "JPG JPEG PNG BMP GIF WEBP ICO ICNS SVG TIF TIFF HEIC HEIF AVIF JFIF RAW DNG CR2 CR3 NEF ARW ORF RW2 RAF PSD" },
            { MGKindPDF, "PDF" },
            { MGKindDocument, "DOC DOCX ODT RTF RTFD EPUB MOBI PRC AZW AZW3 KFX PAGES" },
            { MGKindSheet, "XLS XLSX CSV ODS PPT PPTX NUMBERS KEY" },
            { MGKindArchive, "ZIP RAR 7Z TAR GZ TGZ TAZ BZ2 TBZ TBZ2 XZ TXZ ZST TZST LZ TLZ LZMA Z CAB LHA LZH CPIO DEB ISO DMG" },
            { MGKindAudio, "MP3 FLAC WAV OGG OGA M4A AAC WMA AIFF AIF OPUS CAF" },
            { MGKindVideo, "MP4 MKV AVI MOV WEBM WMV M4V 3GP MTS M2TS MPG MPEG OGV" },
            { MGKindCode, "CS PY JS TS JSX TSX JSON XML HTML CSS SQL YML YAML CPP C H M MM SWIFT JAVA GO RS PHP RB PLIST" },
            { MGKindText, "TXT MD INI LOG CFG CONF ENV SRT VTT" },
            { MGKindLink, "LNK URL WEBLOC INETLOC" },
        };
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (size_t i = 0; i < sizeof groups / sizeof *groups; i++)
            for (NSString *e in [@(groups[i].list) componentsSeparatedByString:@" "]) m[e] = @(groups[i].kind);
        map = m;
    });
    return map[ext].unsignedCharValue;
}

/// Folders that Finder presents as a single file.
static BOOL IsPackageExtension(NSString *lower) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:[@"app bundle framework plugin kext prefpane qlgenerator pkg mpkg rtfd pages numbers key "
            "xcodeproj xcworkspace playground workflow photoslibrary musiclibrary tvlibrary fcpbundle imovielibrary band logicx "
            "sparsebundle scptd saver" componentsSeparatedByString:@" "]];
    });
    return [set containsObject:lower];
}

@implementation MGItem { NSData *_sortKey, *_searchKey; }

+ (instancetype)itemWithName:(NSString *)name directory:(NSString *)directory folder:(BOOL)isFolder {
    MGItem *it = [self new];
    it->name = name;
    it->directory = directory;
    it->isFolder = isFolder;
    NSString *ext = name.pathExtension;
    if (isFolder) {
        it->extension = @"";
        it->isPackage = ext.length && IsPackageExtension(ext.lowercaseString);
        it->kind = it->isPackage ? (KindForExtension(ext.uppercaseString) ?: MGKindFolder) : MGKindFolder;
        if (it->isPackage) it->extension = ext.uppercaseString;
    } else {
        it->extension = ext.uppercaseString;
        it->kind = ext.length ? KindForExtension(it->extension) : MGKindOther;
    }
    return it;
}

+ (instancetype)itemAtPath:(NSString *)path {
    struct stat st, target;
    if (lstat(path.fileSystemRepresentation, &st)) return nil;
    BOOL link = S_ISLNK(st.st_mode);
    BOOL folder = S_ISDIR(st.st_mode) || (link && !stat(path.fileSystemRepresentation, &target) && S_ISDIR(target.st_mode));
    MGItem *it = [self itemWithName:path.lastPathComponent directory:path.stringByDeletingLastPathComponent folder:folder];
    it->size = folder ? 0 : st.st_size;
    it->sizeKnown = !folder;
    it->modified = st.st_mtime;
    if (link) it->attributes |= MGAttrLink;
    return it;
}

+ (instancetype)parentItemForDirectory:(NSString *)directory remote:(BOOL)remote {
    MGItem *it = [self new];
    it->name = @"..";
    it->extension = @"";
    it->directory = directory;
    it->isFolder = it->isParent = YES;
    it->isRemote = remote;
    it->kind = MGKindParent;
    return it;
}

- (NSString *)path {
    return leads ?: isParent ? directory.stringByDeletingLastPathComponent : [directory stringByAppendingPathComponent:name];
}

- (NSString *)sizeText {
    if (isParent) return @"";
    if (sizeKnown || !isRemote || isFolder) return isFolder && !sizeKnown ? @"" : MGFormatBytes(size);   // an empty folder has 0 B, one that was not counted yet has nothing
    return [@"> " stringByAppendingString:MGFormatBytes(size)];   // some phones cannot tell it
}

- (NSString *)modifiedText { return isParent ? @"" : MGFormatDate(modified); }

- (NSString *)attributesText {
    static NSString *table[16];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (int i = 0; i < 16; i++) {
            NSMutableString *s = [NSMutableString string];
            if (i & MGAttrReadOnly) [s appendString:@"R"];
            if (i & MGAttrHidden) [s appendString:@"H"];
            if (i & MGAttrLink) [s appendString:@"L"];
            if (i & MGAttrExecutable) [s appendString:@"X"];
            table[i] = s.length ? s : @"—";
        }
    });
    return isParent ? @"" : table[attributes & 15];
}

// The collator is what gives Finder its order: natural numbers (2 before 10), case-insensitive, locale-aware.
// Comparing prepared keys is several times faster than comparing strings, which shows in large folders.
- (void)prepareSortKey {
    static CollatorRef collator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UCCreateCollator(NULL, 0, kUCCollateComposeInsensitiveMask | kUCCollateWidthInsensitiveMask | kUCCollateCaseInsensitiveMask
                         | kUCCollateDigitsOverrideMask | kUCCollateDigitsAsNumberMask, &collator);
    });
    NSUInteger n = MIN(name.length, 255u);
    UniChar chars[256];
    [name getCharacters:chars range:NSMakeRange(0, n)];
    UCCollationValue key[2048];
    ItemCount used = 0;
    if (collator && UCGetCollationKey(collator, chars, n, 2048, &used, key) == noErr)
        _sortKey = [NSData dataWithBytes:key length:used * sizeof *key];
}

+ (NSData *)searchKey:(NSString *)text {
    char bytes[1024];
    NSUInteger n = 0;
    if ([text getBytes:bytes maxLength:sizeof bytes usedLength:&n encoding:NSASCIIStringEncoding options:0
                 range:NSMakeRange(0, text.length) remainingRange:NULL] && n == text.length) {   // most names
        for (NSUInteger i = 0; i < n; i++) if (bytes[i] >= 'A' && bytes[i] <= 'Z') bytes[i] += 32;
        return [NSData dataWithBytes:bytes length:n];
    }
    NSString *folded = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch locale:nil];
    return [folded.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
}

- (BOOL)nameContains:(const void *)key length:(NSUInteger)length {
    if (!_searchKey) _searchKey = [MGItem searchKey:name];
    return !length || memmem(_searchKey.bytes, _searchKey.length, key, length);
}

- (NSComparisonResult)compareName:(MGItem *)other {
    NSData *a = _sortKey, *b = other->_sortKey;
    if (!a || !b) return [name localizedStandardCompare:other->name];
    SInt32 order = 0;
    UCCompareCollationKeys(a.bytes, a.length / sizeof(UCCollationValue), b.bytes, b.length / sizeof(UCCollationValue), NULL, &order);
    if (!order) return [name compare:other->name];
    return order < 0 ? NSOrderedAscending : NSOrderedDescending;
}
@end
