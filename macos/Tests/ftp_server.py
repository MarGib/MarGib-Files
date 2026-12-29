"""A minimal FTP server for the tests: one user, passive mode, files kept in memory. Prints its port.

Some folders behave like servers that are not so kind: in /slow files arrive slowly, in /broken the connection ends in the middle
of a large file, in /full there is no room for one, /fixed renames nothing, /careful does not rename to a name that is taken,
/strange does not give a new file another name, and /strict takes no hidden files.

With a file that holds a certificate and its key as the argument, the server also speaks TLS (FTPS)."""
import posixpath, socketserver, socket, ssl, sys

TLS = None
if len(sys.argv) > 1:
    TLS = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    TLS.load_cert_chain(sys.argv[1])

FILES = {}
FOLDERS = {"/", "/slow", "/broken", "/full", "/fixed", "/careful", "/strange", "/strict"}
KIND = set(FOLDERS)   # not listed
MODES = {}
LOGINS = [0]   # a file named "logins" tells how many there were


class Handler(socketserver.StreamRequestHandler):
    def say(self, text):
        self.wfile.write((text + "\r\n").encode())

    def listing(self, folder):
        for path in sorted(FOLDERS - KIND):
            if posixpath.dirname(path) == folder:
                yield f"drwxr-xr-x 2 u g 0 Jan 1 2024 {posixpath.basename(path)}"
        for path, content in FILES.items():
            if posixpath.dirname(path) == folder:
                yield f"-{MODES.get(path, 'rw-r--r--')} 1 u g {len(content)} Jan 1 2024 {posixpath.basename(path)}"

    def handle(self):
        self.say("220 ready")
        user = listener = source = None
        here = "/"
        private = False
        while raw := self.rfile.readline():
            command, _, arg = raw.decode().rstrip("\r\n").partition(" ")
            command, path = command.upper(), posixpath.normpath(posixpath.join(here, arg))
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
            elif command == "DELE":
                self.say("250 ok" if FILES.pop(path, None) is not None else "550 missing")
            elif command == "RMD":
                empty = path in FOLDERS and not any(posixpath.dirname(p) == path for p in [*FOLDERS, *FILES])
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
                MODES[path] = MODES.pop(source, "rw-r--r--")
                self.say("250 ok")
            elif command == "SITE":
                mode, _, name = arg.removeprefix("CHMOD ").partition(" ")
                bits = int(mode, 8)
                MODES[posixpath.normpath(posixpath.join(here, name))] = "".join(c if bits >> 8 - i & 1 else "-" for i, c in enumerate("rwxrwxrwx"))
                self.say("200 ok")
            elif command == "EPSV":
                listener = socket.create_server(("127.0.0.1", 0))
                self.say(f"229 ok (|||{listener.getsockname()[1]}|)")
            elif command in ("LIST", "RETR", "STOR"):
                if arg == "logins":
                    FILES[path] = str(LOGINS[0]).encode()
                if command == "RETR" and path not in FILES or arg.startswith("refused") or command == "STOR" and path.startswith("/strict/."):
                    self.say("550 missing")
                    continue
                self.say("150 go")
                data = listener.accept()[0]
                if private:
                    data = TLS.wrap_socket(data, server_side=True)
                if command == "STOR":
                    FILES[path] = b""
                    folder = posixpath.dirname(path)
                    with data.makefile("rb") as incoming:
                        while part := incoming.read1(65536):
                            if path not in FILES:   # deleted meanwhile
                                break
                            FILES[path] += part
                            if path.startswith("/slow/"):
                                __import__("time").sleep(0.05)
                            if folder in ("/broken", "/full") and len(FILES[path]) > 100000:
                                break
                    if folder == "/broken" and len(FILES[path]) > 100000:
                        self.connection.shutdown(socket.SHUT_RDWR)
                        return data.close()
                    if folder == "/full" and len(FILES[path]) > 100000:
                        data.close()
                        self.say("552 no room")
                        continue
                elif command == "RETR":
                    data.sendall(FILES[path])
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
