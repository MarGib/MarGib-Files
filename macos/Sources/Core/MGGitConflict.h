// Files that both sides have changed at the same place, and what becomes of them.
#import "MGGitParts.h"

typedef NS_ENUM(NSInteger, MGGitWhose) { MGGitMine, MGGitOther };

/// The sides are meant as the user sees them; Git calls "ours" what it stands on, which can be the other one.
@interface MGGitClash : NSObject
@property (readonly) NSString *path;
/// The same as long as none of its versions is another one.
@property (readonly) NSString *key;
/// Whether a side still has the file.
- (BOOL)has:(MGGitWhose)side;
/// A repository inside of this one. Which version of it is right can only be told in a terminal.
@property (readonly) BOOL isRepository;
@end

/// A part of the text. Where both sides agree, `same` has it and the others are nil.
@interface MGGitPiece : NSObject
@property (readonly) NSString *same, *mine, *base, *other;
/// Mine, and then the other one.
@property (readonly) NSString *both;
@end

/// Both versions of a text, brought together as far as that is possible.
@interface MGGitMerged : NSObject
@property (readonly) NSArray<MGGitPiece *> *pieces;
/// The same as long as nobody has written the file.
@property (readonly) NSString *key;
@end

@interface MGGit (Conflict)
/// All files with a conflict; nil for an error.
- (NSArray<MGGitClash *> *)clashes:(NSError **)error;
/// The contents of one side, for a look at it.
- (NSData *)contentsOf:(MGGitClash *)file side:(MGGitWhose)side error:(NSError **)error;
/// nil without an error for files that can only be taken whole.
- (MGGitMerged *)merged:(MGGitClash *)file error:(NSError **)error;
/// Writes the text that the user has decided on. Fails with `MGGitMeanwhile` when the file is not any more what was shown.
- (BOOL)solve:(MGGitClash *)file merged:(MGGitMerged *)merged text:(NSString *)text error:(NSError **)error;
/// Takes the file as one side has it. Where that side has deleted it, it goes to the Trash.
- (BOOL)take:(MGGitWhose)side of:(MGGitClash *)file error:(NSError **)error;
@end
