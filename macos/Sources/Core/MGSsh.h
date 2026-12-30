// The ssh that ships with macOS, without a terminal. What it asks comes to this program, as a question that can be answered later.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, MGAsks) { MGAsksOther, MGAsksHostKey, MGAsksPassphrase, MGAsksPassword, MGAsksCertificate };
/// Why a connection ended.
typedef NS_ENUM(NSInteger, MGSshEnd) { MGSshNoAnswer, MGSshChangedKey, MGSshRefusedByUser, MGSshWrongLogin, MGSshNoSftp };

@interface MGQuestion : NSObject
@property (readonly) MGAsks kind;
@property (readonly) NSString *text;
/// Of an unknown server: "SHA256:…" and "ED25519". The key file, whose name ssh may have cut.
@property (readonly) NSString *fingerprint, *keyType, *key;
/// The server that asks, when the question names it.
@property (readonly) NSString *host;
- (instancetype)initWithText:(NSString *)text;
/// About a server for FTPS that shows a certificate which macOS cannot check. `text` says who it is for and how long it is valid.
- (instancetype)initWithCertificate:(NSString *)fingerprint of:(NSString *)host text:(NSString *)text changed:(BOOL)changed;
/// The user has accepted another certificate of this server before.
@property (readonly) BOOL changed;
/// nil refuses. Only the first answer counts.
- (void)answer:(NSString *)answer;
/// Hears the answer, in place of ssh.
- (void)onAnswer:(void (^)(NSString *answer))answered;
/// Runs once, on any thread, when nobody waits for the answer any more.
@property (copy) void (^over)(void);
@end

MGSshEnd MGSshEndOf(NSString *errors);

/// One running ssh. `ask` is called in the background for every question.
@interface MGSsh : NSObject
/// Starts "ssh … sftp", or a shell on the server; the protocol then runs over `file`. An empty user is left to the settings of ssh.
+ (instancetype)connect:(NSString *)host user:(NSString *)user port:(NSInteger)port shell:(BOOL)shell ask:(void (^)(MGQuestion *question))ask error:(NSError **)error;
@property (readonly) int file;
/// What ssh has said until now. Waits for its end first when `file` has ended.
@property (readonly) NSString *errors;
/// Ends ssh and everything that it started. From any thread.
- (void)close;
/// The question helper is needed only until the connection stands.
- (void)connected;
/// The command for Terminal that signs in and stays in `folder`.
+ (NSString *)terminalFor:(NSString *)host user:(NSString *)user port:(NSInteger)port folder:(NSString *)folder;
/// The name behind a short name in ~/.ssh/config.
+ (NSString *)realNameOf:(NSString *)host;

/// For tests: another program, and further arguments.
@property (class, copy) NSString *tool;
@property (class, copy) NSArray<NSString *> *extra;
@end

/// The first thing in `main`: ssh starts this program to ask something. YES when it was that, and `status` is how to end.
BOOL MGSshHelper(int count, const char **arguments, int *status);
