"""A minimal FTP server for the tests: one user, passive mode, files kept in memory. Prints its port.

Some folders behave like servers that are not so kind: in /slow files arrive slowly, in /broken the connection ends in the middle
of a large file, in /full there is no room for one, /fixed renames nothing, /plain does not know how to set rights, /careful does not rename to a name that is taken,
/strange does not give a new file another name, and /strict takes no hidden files, and /breaks ends the first
connections for a file after 6 MB; /rough does so, too, and cannot go on in the middle. The file "count" tells how many bytes went over. "SITE LINK target name" makes a link, "SITE HIDE" one that
the server shows as a folder.

MG_CLOCK=18000 lets the server have a clock that is five hours ahead, tell of dates with MLSD and, unless MG_CLOCK ends with "!", set them
with MFMT. MG_CLOCK=old18000 is a server with that clock and real dates that knows neither, nor tells of hidden files. MG_SMALL=1 lets a file
that grew larger than 100000 bytes in /lossy lose its end without a word.

With a file that holds a certificate and its key as the argument, the server also speaks TLS (FTPS)."""
import calendar, os, posixpath, socketserver, socket, ssl, sys, time

CLOCK = os.environ.get("MG_CLOCK", "")
AHEAD = int(CLOCK.strip("old!") or 0)
TIMES = {}

TLS = None
if len(sys.argv) > 1:
    TLS = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    TLS.load_cert_chain(sys.argv[1])

FILES = {}
FOLDERS = {"/", "/slow", "/broken", "/full", "/fixed", "/plain", "/careful", "/strange", "/strict", "/breaks", "/rough"} | ({"/lossy"} if os.environ.get("MG_CLOCK") else set())
KIND = set(FOLDERS)   # not listed
MODES = {}
LINKS = {}   # path: (target, shown as a link)


def real(path):
    """Where a path leads, through links."""
    place = "/"
    for part in path.strip("/").split("/"):
        place = posixpath.join(place, part)
        if place in LINKS:
            place = LINKS[place][0]
    return place


def itself(path):
    """The same, but the last one is taken as it is."""
    return posixpath.join(real(posixpath.dirname(path)), posixpath.basename(path)) if path != "/" else path

BREAKS = {}   # path: how many connections were ended
BYTES = [0]
LOGINS = [0]   # a file named "logins" tells how many there were


class Handler(socketserver.StreamRequestHandler):
    def say(self, text):
        self.wfile.write((text + "\r\n").encode())

    def listing(self, folder):
        for path in sorted(FOLDERS - KIND):
            if posixpath.dirname(path) == folder:
                yield f"drwxr-xr-x 2 u g 0 Jan 1 2024 {posixpath.basename(path)}"
        for path, (target, shown) in LINKS.items():
            if posixpath.dirname(path) == folder:
                yield f"{'l' if shown else 'd'}rwxr-xr-x 1 u g 9 Jan 1 2024 {posixpath.basename(path)}" + (f" -> {target}" if shown else "")
        for path, content in list(FILES.items()):
            if posixpath.dirname(path) == folder and CLOCK:
                if CLOCK.startswith("old") and posixpath.basename(path).startswith("."):
                    continue
                when = TIMES.get(path, 0)
                shown = time.strftime("%b %d %H:%M" if when > time.time() - 180 * 86400 else "%b %d  %Y", time.localtime(when))
                yield f"-{MODES.get(path, 'rw-r--r--')} 1 u g {len(content)} {shown} {posixpath.basename(path)}"
            elif posixpath.dirname(path) == folder:
                yield f"-{MODES.get(path, 'rw-r--r--')} 1 u g {len(content)} Jan 1 2024 {posixpath.basename(path)}"

    def facts(self, folder):
        for path in sorted(FOLDERS - KIND):
            if posixpath.dirname(path) == folder:
                yield f"type=dir;modify=20260101000000;UNIX.mode=0755; {posixpath.basename(path)}"
        for path, content in list(FILES.items()):
            if posixpath.dirname(path) == folder:
                mode = sum((c != "-") << 8 - i for i, c in enumerate(MODES.get(path, "rw-r--r--")))
                stamp = time.strftime("%Y%m%d%H%M%S", time.gmtime(TIMES.get(path, 0)))
                yield f"type=file;size={len(content)};modify={stamp};UNIX.mode={mode:04o}; {posixpath.basename(path)}"

    def handle(self):
        self.say("220 ready")
        user = listener = source = None
        start = 0
        here = "/"
        private = False
        while raw := self.rfile.readline():
            command, _, arg = raw.decode().rstrip("\r\n").partition(" ")
            command, path = command.upper(), itself(posixpath.normpath(posixpath.join(here, arg)))
            if command == "AUTH" and TLS:
                self.say("234 go")
                self.connection = TLS.wrap_socket(self.connection, server_side=True)
                self.rfile, self.wfile = self.connection.makefile("rb"), self.connection.makefile("wb", 0)
            elif command == "PBSZ":
                self.say("200 ok")
            elif command == "PROT":
                private = arg == "P"
                self.say("200 ok")
            elif command == "USER":
                user = arg
                self.say("331 password")
            elif command == "PASS":
                if (user, arg) != ("user", 'p"a\\ss'):
                    return self.say("530 no")
                LOGINS[0] += 1
                self.say("230 ok")
            elif command == "PWD":
                self.say(f'257 "{here}"')
            elif command == "TYPE":
                self.say("200 ok")
            elif command == "CWD":
                path = real(path)
                if path not in FOLDERS:
                    self.say("550 no such folder")
                    continue
                here = path
                self.say("250 ok")
            elif command == "MKD":
                if path in FOLDERS or posixpath.dirname(path) not in FOLDERS:
                    self.say("550 no")
                    continue
                FOLDERS.add(path)
                self.say("257 made")
            elif command == "DELE" and path in LINKS:
                del LINKS[path]
                self.say("250 ok")
            elif command == "DELE":
                self.say("250 ok" if FILES.pop(path, None) is not None else "550 missing")
            elif command == "RMD":
                empty = path in FOLDERS and not any(posixpath.dirname(p) == path for p in [*FOLDERS, *FILES, *LINKS])
                self.say("250 ok" if empty else "550 no")
                if empty:
                    FOLDERS.remove(path)
            elif command == "RNFR":
                source = path
                self.say("350 to?" if path in FILES | dict.fromkeys(FOLDERS - KIND) and posixpath.dirname(path) != "/fixed" else "550 no")
            elif command == "RNTO":
                folder = posixpath.dirname(path)
                if source in FOLDERS:   # with everything inside
                    for p in [p for p in FOLDERS if (p + "/").startswith(source + "/")]:
                        FOLDERS.remove(p)
                        FOLDERS.add(path + p[len(source):])
                    for p in [p for p in FILES if p.startswith(source + "/")]:
                        FILES[path + p[len(source):]] = FILES.pop(p)
                    self.say("250 ok")
                    continue
                if source not in FILES or arg.startswith("refused") or folder == "/careful" and path in FILES or folder == "/strange" and source.endswith(".part"):
                    self.say("550 no")
                    continue
                FILES[path] = FILES.pop(source)
                TIMES[path] = TIMES.pop(source, 0)
                MODES[path] = MODES.pop(source, "rw-r--r--")
                self.say("250 ok")
            elif command == "SITE" and arg[:5] in ("LINK ", "HIDE "):
                _, target, name = arg.split(" ")
                LINKS[name] = (target, arg.startswith("LINK"))
                self.say("200 ok")
            elif command == "SITE" and here.startswith("/plain") or command == "SITE" and " /plain" in arg:
                self.say("500 unknown command")
            elif command == "SITE":
                mode, _, name = arg.removeprefix("CHMOD ").partition(" ")
                bits = int(mode, 8)
                MODES[posixpath.normpath(posixpath.join(here, name))] = "".join(c if bits >> 8 - i & 1 else "-" for i, c in enumerate("rwxrwxrwx"))
                self.say("200 ok")
            elif command == "MFMT" and CLOCK and CLOCK[:3] != "old" and CLOCK[-1:] != "!":
                stamp, _, name = arg.partition(" ")
                path = posixpath.normpath(posixpath.join(here, name))
                if path in FILES:
                    TIMES[path] = calendar.timegm(time.strptime(stamp, "%Y%m%d%H%M%S"))
                self.say(f"213 Modify={stamp}; {name}" if path in FILES else "550 missing")
            elif command == "MLSD" and CLOCK and CLOCK[:3] != "old":
                self.say("150 go")
                data = listener.accept()[0]
                for line in ["type=cdir;modify=20260101000000; ."] + list(self.facts(here)):
                    data.sendall((line + "\r\n").encode())
                data.close()
                self.say("226 done")
            elif command == "SIZE":
                self.say(f"213 {len(FILES[path])}" if path in FILES and arg not in ("logins", "count") else "550 missing" if arg not in ("logins", "count") else "502 no")
            elif command == "REST" and not here.startswith("/rough"):
                start = int(arg)
                self.say("350 go on")
            elif command == "EPSV":
                listener = socket.create_server(("127.0.0.1", 0))
                self.say(f"229 ok (|||{listener.getsockname()[1]}|)")
            elif command in ("LIST", "RETR", "STOR", "APPE"):
                fragile = posixpath.dirname(path) in ("/breaks", "/rough") and BREAKS.get(posixpath.dirname(path) + ("R" if command == "RETR" else "S"), 0) < 2
                if arg == "count":
                    FILES[path] = str(BYTES[0]).encode()
                    BYTES[0] = 0
                if arg == "logins":
                    FILES[path] = str(LOGINS[0]).encode()
                if command == "RETR" and path not in FILES or arg.startswith("refused") or command == "STOR" and path.startswith("/strict/."):
                    self.say("550 missing")
                    continue
                self.say("150 go")
                data = listener.accept()[0]
                if private:
                    data = TLS.wrap_socket(data, server_side=True)
                if command in ("STOR", "APPE"):
                    if command == "STOR":
                        FILES[path] = b""
                    first = len(FILES.setdefault(path, b""))
                    folder = posixpath.dirname(path)
                    with data.makefile("rb") as incoming:
                        while part := incoming.read1(65536):
                            if path not in FILES:   # deleted meanwhile
                                break
                            FILES[path] += part
                            BYTES[0] += len(part)
                            if fragile and len(FILES[path]) - first > 6000000:
                                BREAKS[folder + "S"] = BREAKS.get(folder + "S", 0) + 1
                                self.connection.shutdown(socket.SHUT_RDWR)
                                return data.close()
                            if path.startswith("/slow/"):
                                time.sleep(0.05)
                            if folder in ("/broken", "/full") and len(FILES[path]) > 100000:
                                break
                    TIMES[path] = int(time.time()) + AHEAD
                    if folder == "/lossy" and len(FILES.get(path, b"")) > 100000:
                        FILES[path] = FILES[path][:100000]
                    if folder == "/broken" and len(FILES[path]) > 100000:
                        self.connection.shutdown(socket.SHUT_RDWR)
                        return data.close()
                    if folder == "/full" and len(FILES[path]) > 100000:
                        data.close()
                        self.say("552 no room")
                        continue
                elif command == "RETR":
                    rest, start = FILES[path][start:], 0
                    if fragile and len(rest) > 6000000:
                        folder = posixpath.dirname(path)
                        BREAKS[folder + "R"] = BREAKS.get(folder + "R", 0) + 1
                        BYTES[0] += 6000000
                        data.sendall(rest[:6000000])
                        self.connection.shutdown(socket.SHUT_RDWR)
                        return data.close()
                    BYTES[0] += len(rest)
                    data.sendall(rest)
                else:
                    for line in self.listing(here):
                        data.sendall((line + "\r\n").encode())
                data.close()
                self.say("226 done")
            elif command == "QUIT":
                return self.say("221 bye")
            else:
                self.say("502 no")


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def handle_error(self, request, address):
        pass   # a cancelled transfer ends like that


with Server(("127.0.0.1", 0), Handler) as server:
    print(server.server_address[1], flush=True)
    server.serve_forever()
