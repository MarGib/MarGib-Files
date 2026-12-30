// Files on old servers that offer only SCP. It has no lists and cannot go on after a break, so nothing of it is used: one shell on the
// server stays open and gets plain commands such as ls, dd and mv. For everybody else it is a connection like every other one.
#import "MGSftp.h"

@interface MGScp : MGSftp
/// Talks to the shell that runs behind `ssh`. nil when there is none that understands.
+ (instancetype)over:(MGSsh *)ssh cancelled:(BOOL (^)(void))cancelled;
/// One line of ls -lan, in any of the forms that servers write. `name` gets the bytes behind the date. `seconds`: the date was exact.
+ (BOOL)read:(NSData *)line facts:(MGSftpFacts *)facts name:(NSData **)name now:(time_t)now seconds:(BOOL *)seconds;
@end
