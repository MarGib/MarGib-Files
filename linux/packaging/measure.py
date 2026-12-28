#!/usr/bin/python3 -I
"""Compares two packages before a release: measure.py old.deb new.deb

Nothing is installed. Both programs run from a temporary folder, in turns, with settings and files of their own.
In a Wayland session they run on a screen in a window (Xwayland, a part of Ubuntu). Leave that window uncovered.
Times end when the picture is complete. Exits with 1 when the new package is clearly worse.
"""
import ctypes
import os
import select
import shutil
import signal
import statistics
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from pathlib import Path

ROUNDS = 7
QUIET = 0.25  # The picture is complete when nothing was drawn for this long
FILES = 10_000
PICTURES = 12

# What is measured, its unit, and how much worse is clearly worse: a share and at least so much
ROWS = {
    "package": ("KB", 1.05, 20),
    "program": ("KB", 1.05, 50),
    "start, first picture": ("ms", 1.15, 30),
    "start, complete": ("ms", 1.15, 40),
    f"folder with {FILES} files": ("ms", 1.15, 15),
    "menu": ("ms", 1.25, 12),
    "settings": ("ms", 1.20, 25),
    "memory when idle": ("MB", 1.10, 4),
    "memory after pictures": ("MB", 1.10, 10),
    "largest memory": ("MB", 1.10, 20),
    "processor when idle": ("%", 1.5, 0.5),
    "copying: usual time between pictures": ("ms", 1.25, 5),
    "copying: longest time between pictures": ("ms", 1.5, 40),
}


class Event(ctypes.Union):
    _fields_ = [("type", ctypes.c_int), ("room", ctypes.c_long * 24)]


class Screen:
    """Sends keys and clicks, and tells when something was drawn."""

    def __init__(self, name):
        self.x, self.test, self.damage = (ctypes.CDLL(f"lib{n}") for n in ("X11.so.6", "Xtst.so.6", "Xdamage.so.1"))
        self.x.XOpenDisplay.restype = ctypes.c_void_p
        self.x.XDefaultRootWindow.restype = ctypes.c_ulong
        self.x.XStringToKeysym.restype = ctypes.c_ulong
        self.damage.XDamageCreate.restype = ctypes.c_ulong
        self.handler = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)(lambda *_: 0)
        self.x.XSetErrorHandler(self.handler)
        opened = wait_for(lambda: self.x.XOpenDisplay(name.encode()), 10)
        if not opened:
            sys.exit(f"The screen {name} does not open.")
        self.display = ctypes.c_void_p(opened)
        self.root = ctypes.c_ulong(self.x.XDefaultRootWindow(self.display))
        first, errors = ctypes.c_int(), ctypes.c_int()
        self.damage.XDamageQueryExtension(self.display, ctypes.byref(first), ctypes.byref(errors))
        self.damage.XDamageCreate(self.display, self.root, 0)
        self.x.XFlush(self.display)

    def drawn(self, limit):
        """The times of all pictures until nothing is drawn for a while."""
        times, end = [], time.monotonic() + limit
        while (now := time.monotonic()) < end and (not times or now - times[-1] < QUIET):
            times += self.pictures(0.01)
        return times

    def pictures(self, seconds):
        """The times of the pictures drawn within a given time."""
        times, event, end = [], Event(), time.monotonic() + seconds
        while (left := end - time.monotonic()) > 0:
            if not self.x.XPending(self.display):
                select.select([self.x.XConnectionNumber(self.display)], [], [], left)
            if self.x.XPending(self.display):
                times.append(time.monotonic())
            while self.x.XPending(self.display):
                self.x.XNextEvent(self.display, ctypes.byref(event))
        return times

    def key(self, *names):
        codes = [self.x.XKeysymToKeycode(self.display, ctypes.c_ulong(self.x.XStringToKeysym(n.encode()))) for n in names]
        for code, down in [(c, 1) for c in codes] + [(c, 0) for c in reversed(codes)]:
            self.test.XTestFakeKeyEvent(self.display, code, down, ctypes.c_ulong(0))
        self.x.XFlush(self.display)

    def button(self, number):
        for down in (1, 0):
            self.test.XTestFakeButtonEvent(self.display, number, down, ctypes.c_ulong(0))
        self.x.XFlush(self.display)

    def move(self, x, y):
        self.test.XTestFakeMotionEvent(self.display, -1, x, y, ctypes.c_ulong(0))
        self.x.XFlush(self.display)

    def focus(self):
        """There is no window manager here, so the window under the pointer gets the keys."""
        root, child, n = ctypes.c_ulong(), ctypes.c_ulong(), (ctypes.c_int * 4)()
        mask = ctypes.c_uint()
        self.x.XQueryPointer(self.display, self.root, ctypes.byref(root), ctypes.byref(child), *(ctypes.byref(n, i * 4) for i in range(4)), ctypes.byref(mask))
        if child.value:
            self.x.XSetInputFocus(self.display, child, 1, ctypes.c_ulong(0))
            self.x.XFlush(self.display)

    def time(self, action, limit=20):
        """Milliseconds from an action to its first and to its complete picture."""
        self.drawn(QUIET * 2)
        start = time.monotonic()
        action()
        times = self.drawn(limit)
        if not times:
            sys.exit("Nothing was drawn. Is the window with the measurement covered, or is the screen locked?")
        return (times[0] - start) * 1000, (times[-1] - start) * 1000


def wait_for(what, limit):
    end = time.monotonic() + limit
    while not (found := what()) and time.monotonic() < end:
        time.sleep(0.05)
    return found


def processor(pid):
    parts = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return (int(parts[11]) + int(parts[12])) / os.sysconf("SC_CLK_TCK")


def memory(pid):
    return next(int(line.split()[1]) for line in Path(f"/proc/{pid}/smaps_rollup").read_text().splitlines() if line.startswith("Pss:")) / 1024


def picture(width, height, shade):
    """A PNG file as large as a photo."""
    def part(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
    row = b"\0" + bytes((shade + x // 40) % 256 for x in range(width * 3))
    head = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + part(b"IHDR", head) + part(b"IDAT", zlib.compress(row * height, 1)) + part(b"IEND", b"")


def samples(folder):
    # The newest folder is shown first, and the list of many files has to be that one
    pictures = folder / "left" / "pictures"
    pictures.mkdir(parents=True)
    for number in range(PICTURES):
        (pictures / f"{number}.png").write_bytes(picture(4000, 3000, number * 20))
    os.utime(pictures, (1e9, 1e9))
    many = folder / "left" / "many"
    many.mkdir()
    for number in range(FILES):
        (many / f"photo {number:05}.{('jpg', 'txt', 'rs', 'mp4')[number % 4]}").write_bytes(b"x" * (number % 700))
    (folder / "right").mkdir()
    with open(folder / "left" / "large.bin", "wb") as file:
        for _ in range(1024):
            file.write(os.urandom(1 << 20))


def one_round(screen, program, folder, environment, look):
    result = {}
    config = folder / "config" / "margib-files"
    shutil.rmtree(folder / "config", ignore_errors=True)
    config.mkdir(parents=True)
    (config / "settings.ini").write_text(f"lang=en\nleftTabs={folder}/left\nrightTabs={folder}/right\ncheckUpdates=0\npreview=0\nmaximized=0\nsidebar=1\n")
    started = []
    first, complete = screen.time(lambda: started.append(subprocess.Popen([program], env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)))
    app = started[0]
    try:
        result["start, first picture"], result["start, complete"] = first, complete
        screen.move(500, 400)
        screen.focus()
        time.sleep(1)
        result["menu"] = screen.time(lambda: (screen.move(52, 14), screen.button(1)))[1]
        screen.key("Escape")
        screen.move(500, 400)
        screen.focus()
        result["settings"] = screen.time(lambda: screen.key("Control_L", "comma"))[1]
        screen.focus()
        screen.key("Escape")
        screen.drawn(1)
        screen.focus()
        screen.key("Home")
        screen.key("Down")
        result[f"folder with {FILES} files"] = screen.time(lambda: screen.key("Return"))[1]
        screen.drawn(2)
        time.sleep(1)
        before = processor(app.pid)
        time.sleep(4)
        result["processor when idle"] = (processor(app.pid) - before) / 4 * 100
        result["memory when idle"] = memory(app.pid)
        copying(screen, folder, result)
        if look:
            looking(screen, app, result)
        if app.poll() is not None:
            sys.exit("The program ended during the measurement.")
    finally:
        app.terminate()
        app.wait()
    return result


def copying(screen, folder, result):
    """Scrolls the long list while a large file is being copied."""
    target = folder / "right" / "large.bin"
    target.unlink(missing_ok=True)
    screen.key("BackSpace")
    screen.drawn(1)
    screen.key("End")
    screen.key("F5")
    screen.drawn(1)
    screen.focus()
    screen.key("Return")
    # On a slow disk only the unfinished file is there at first
    unfinished = target.with_name(target.name + ".mgpart")
    if not wait_for(lambda: unfinished.exists() or target.exists(), 5):
        sys.exit("Copying did not start.")
    screen.focus()
    screen.key("Home")
    screen.key("Down")
    screen.key("Return")
    pictures, end = [], time.monotonic() + 4
    while time.monotonic() < end:
        screen.button(5)
        pictures += screen.pictures(0.016)
    gaps = [(b - a) * 1000 for a, b in zip(pictures, pictures[1:]) if b - a > 0.002]
    result["copying: usual time between pictures"] = statistics.median(gaps)
    result["copying: longest time between pictures"] = max(gaps)


def looking(screen, app, result):
    """Goes through pictures in the preview, then in the large window."""
    time.sleep(1)
    screen.focus()
    for name in ("BackSpace", "Home", "Down", "Down", "Return"):
        screen.key(name)
        screen.drawn(1)
    screen.key("Control_L", "q")
    for _ in range(3):
        screen.key("Home")
        for _ in range(PICTURES):
            screen.key("Down")
            screen.pictures(0.3)
    for _ in range(8):
        screen.key("F3")
        screen.pictures(0.6)
        screen.focus()
        screen.key("Escape")
        screen.drawn(0.5)
        screen.focus()
    time.sleep(3)
    result["memory after pictures"] = memory(app.pid)
    status = Path(f"/proc/{app.pid}/status").read_text()
    result["largest memory"] = int(status.split("VmHWM:")[1].split()[0]) / 1024


def environment_for(folder, stack):
    """A screen, a session and folders of their own, so that nothing of the user is read or changed."""
    runtime = folder / "run"
    runtime.mkdir(mode=0o700)
    environment = {**os.environ, "HOME": str(folder), "XDG_CONFIG_HOME": str(folder / "config"), "XDG_DATA_HOME": str(folder / "data"), "XDG_CACHE_HOME": str(folder / "cache")}
    if os.environ.get("WAYLAND_DISPLAY"):
        read, write = os.pipe()
        stack.append(subprocess.Popen(["Xwayland", "-geometry", "1280x700", "-noreset", "-displayfd", str(write)], pass_fds=[write], stderr=subprocess.DEVNULL))
        os.close(write)
        number = os.read(read, 16).decode().strip()
        if not number:
            sys.exit("Xwayland does not start.")
        environment["DISPLAY"] = f":{number}"
    environment.pop("WAYLAND_DISPLAY", None)
    environment["XDG_RUNTIME_DIR"] = str(runtime)
    bus = f"unix:path={runtime}/bus"
    stack.append(subprocess.Popen(["dbus-daemon", "--session", "--nofork", f"--address={bus}"], env=environment, stderr=subprocess.DEVNULL))
    wait_for((runtime / "bus").exists, 5)
    return {**environment, "DBUS_SESSION_BUS_ADDRESS": bus, "GDK_BACKEND": "x11", "GTK_A11Y": "none"}


def main(packages):
    if len(packages) != 2:
        sys.exit(__doc__)
    folder, started = Path(tempfile.mkdtemp(prefix="margib-measure-", dir="/var/tmp")), []
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    try:
        samples(folder)
        environment = environment_for(folder, started)
        screen = Screen(environment["DISPLAY"])
        programs, results = [], [{name: [] for name in ROWS} for _ in packages]
        for number, package in enumerate(packages):
            subprocess.run(["dpkg-deb", "-x", package, folder / str(number)], check=True)
            programs.append(folder / str(number) / "usr/bin/margib-files")
            results[number]["package"].append(os.path.getsize(package) / 1024)
            results[number]["program"].append(programs[number].stat().st_size / 1024)
        for turn in range(ROUNDS + 1):
            print(f"\rRound {turn} of {ROUNDS}", end="", file=sys.stderr, flush=True)
            for number, program in enumerate(programs):
                # The first round only fills the caches
                for name, value in one_round(screen, program, folder, environment, turn > ROUNDS - 2).items():
                    if turn:
                        results[number][name].append(value)
        print(file=sys.stderr)
        sys.exit(report(packages, results))
    finally:
        for process in reversed(started):
            process.terminate()
            process.wait()
        subprocess.run(["fusermount3", "-uqz", folder / "run/gvfs"], stderr=subprocess.DEVNULL, check=False)
        shutil.rmtree(folder, ignore_errors=True)


def report(packages, results):
    old, new = (subprocess.run(["dpkg-deb", "-f", p, "Version"], capture_output=True, text=True, check=True).stdout.strip() for p in packages)
    print(f"| | {old} | {new} | |\n|---|---:|---:|---|")
    worse = 0
    for name, (unit, share, least) in ROWS.items():
        before, after = (statistics.median(r[name]) for r in results)
        bad = after > before * share and after - before > least
        worse += bad
        print(f"| {name} | {before:.{int(unit != 'KB' and unit != 'ms')}f} {unit} | {after:.{int(unit != 'KB' and unit != 'ms')}f} {unit} | {'WORSE' if bad else 'ok'} |")
    return min(worse, 1)


if __name__ == "__main__":
    main(sys.argv[1:])
