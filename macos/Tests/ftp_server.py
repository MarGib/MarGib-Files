"""A minimal FTP server for the tests: one user, passive mode, files kept in memory. Prints its port."""
import socketserver, socket

FILES = {}


class Handler(socketserver.StreamRequestHandler):
    def say(self, text):
        self.wfile.write((text + "\r\n").encode())

    def handle(self):
        self.say("220 ready")
        user = listener = None
        for raw in self.rfile:
            command, _, arg = raw.decode().strip().partition(" ")
            command, name = command.upper(), arg.lstrip("/")
            if command == "USER":
                user = arg
                self.say("331 password")
            elif command == "PASS":
                if (user, arg) != ("user", 'p"a\\ss'):
                    return self.say("530 no")
                self.say("230 ok")
            elif command == "PWD":
                self.say('257 "/"')
            elif command in ("CWD", "TYPE"):
                self.say("200 ok")
            elif command == "EPSV":
                listener = socket.create_server(("127.0.0.1", 0))
                self.say(f"229 ok (|||{listener.getsockname()[1]}|)")
            elif command in ("LIST", "RETR", "STOR"):
                if command == "RETR" and name not in FILES:
                    self.say("550 missing")
                    continue
                self.say("150 go")
                data = listener.accept()[0]
                if command == "STOR":
                    FILES[name] = data.makefile("rb").read()
                elif command == "RETR":
                    data.sendall(FILES[name])
                else:
                    for n, b in FILES.items():
                        data.sendall(f"-rw-r--r-- 1 u g {len(b)} Jan 1 2024 {n}\r\n".encode())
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
