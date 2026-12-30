// What a person types to choose files: "*.jpg; *.png; !copy*; >10MB; <7d". The same rules for selecting, for the filter of a panel
// and for copying only some files. The cases that all three systems share are in shared/comfort-cases.json.
#import "MGItem.h"

@interface MGPattern : NSObject
/// For the filter a word without a star is a part of a name, and a piece that is not finished yet is passed over.
/// For the others it is the whole name, and a mistake is a mistake.
+ (instancetype)of:(NSString *)text part:(BOOL)part;
/// The piece that cannot be understood; nil when everything can.
@property (readonly) NSString *mistake;
/// Nothing was typed.
@property (readonly) BOOL isEmpty;
/// Safe on many threads.
- (BOOL)fits:(NSString *)name size:(int64_t)size known:(BOOL)known modified:(time_t)modified;
- (BOOL)fits:(MGItem *)item;
@end

/// New names for several files at once: "Summer [C]". [C] counts from 1, [N] is the old name without its ending. The endings stay.
@interface MGNewNames : NSObject
/// nil when the names would be the same, because neither [C] nor [N] is there. For one file the text is the whole name.
/// `folders` has the places of the folders, which have no ending.
+ (NSArray<NSString *> *)from:(NSString *)text names:(NSArray<NSString *> *)names folders:(NSIndexSet *)folders;
@end
