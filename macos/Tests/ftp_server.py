"""A minimal FTP server for the tests: one user, passive mode, files kept in memory. Prints its port."""
import posixpath, socketserver, socket

FILES = {}
FOLDERS = {"/"}
LOGINS = [0]   # a file named "logins" tells how many there were


class Handler(socketserver.StreamRequestHandler):
    def say(self, text):
        self.wfile.write((text + "\r\n").encode())

    def listing(self, folder):
        for path in sorted(FOLDERS - {"/"}):
            if posixpath.dirname(path) == folder:
                yield f"drwxr-xr-x 2 u g 0 Jan 1 2024 {posixpath.basename(path)}"
        for path, content in FILES.items():
            if posixpath.dirname(path) == folder:
                yield f"-rw-r--r-- 1 u g {len(content)} Jan 1 2024 {posixpath.basename(path)}"

    def handle(self):
        self.say("220 ready")
        user = listener = None
        here = "/"
        for raw in self.rfile:
            command, _, arg = raw.decode().rstrip("\r\n").partition(" ")
            command, path = command.upper(), posixpath.normpath(posixpath.join(here, arg))
            if command == "USER":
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
            elif command == "EPSV":
                listener = socket.create_server(("127.0.0.1", 0))
                self.say(f"229 ok (|||{listener.getsockname()[1]}|)")
            elif command in ("LIST", "RETR", "STOR"):
                if arg == "logins":
                    FILES[path] = str(LOGINS[0]).encode()
                if command == "RETR" and path not in FILES or arg.startswith("refused"):
                    self.say("550 missing")
                    continue
                self.say("150 go")
                data = listener.accept()[0]
                if command == "STOR":
                    FILES[path] = b""
                    with data.makefile("rb") as source:
                        while part := source.read1(65536):
                            if path not in FILES:   # deleted meanwhile
                                break
                            FILES[path] += part
                            if arg.startswith("slow"):
                                __import__("time").sleep(0.05)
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


with Server(("127.0.0.1", 0), Handler) as server:
    print(server.server_address[1], flush=True)
    server.serve_forever()
