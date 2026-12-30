"""A server of new versions for the tests. Serves the folder in the first argument and prints its port. The first part of a path says what goes wrong:
/silent never answers, /drip sends a byte now and then, /page answers everything with a page of the hosting, /away leads to another place in the local network, /out to one outside,
/half ends in the middle of the image, /endless sends a list without end."""
import http.server, os, sys, time


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        kind, name = self.path.split("/")[1], self.path.rsplit("/", 1)[-1]
        with open(os.path.join(self.directory, "asked"), "a") as f:
            f.write(f"{self.path}|{self.headers.get('User-Agent')}|{self.headers.get('Cookie')}\n")
        if kind == "silent":
            time.sleep(60)
        elif kind in ("drip", "endless"):
            self.send_response(200); self.end_headers()
            try:
                for _ in range(600):
                    self.wfile.write(b"[" if kind == "drip" else b" " * (1 << 20)); self.wfile.flush()
                    time.sleep(0.5 if kind == "drip" else 0)
            except OSError:
                pass
        elif kind == "page":
            body = b"<!doctype html><title>Checking your browser</title>"
            self.send_response(200); self.send_header("Content-Length", str(len(body))); self.send_header("Set-Cookie", "seen=1"); self.end_headers(); self.wfile.write(body)
        elif kind == "away":
            self.send_response(302); self.send_header("Location", "/good" + self.path[5:]); self.end_headers()
        elif kind == "out":
            self.send_response(302); self.send_header("Location", "http://example.com/releases.json"); self.end_headers()
        elif kind == "half" and name.endswith(".dmg"):
            self.send_response(200); self.send_header("Content-Length", "100000"); self.end_headers(); self.wfile.write(b"x" * 5000)
        else:
            super().do_GET()


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), lambda *a: Handler(*a, directory=sys.argv[1]))
print(server.server_port, flush=True)
server.serve_forever()
