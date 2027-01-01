#!/usr/bin/python3 -I
"""Checks how the pages of a book turn: check-pages.py program book.epub (a long one)

Every single press of an arrow has to turn a leaf that is seen moving, and a held arrow has to go on until it is let go.
Runs like measure.py, on an empty screen without a window manager.
"""
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True
here = importlib.util.spec_from_file_location("measure", Path(__file__).with_name("measure.py"))
measure = importlib.util.module_from_spec(here)
here.loader.exec_module(measure)

MOVING = 0.2  # A leaf moves for about 0.6 s or until the next key, a jump is over at once


def main(program, book):
    faults = 0
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        (folder / "config/margib-files").mkdir(parents=True)
        (folder / "books").mkdir()
        shutil.copy(book, folder / "books")
        (folder / "config/margib-files/settings.ini").write_text(f"lang=en\nleftTabs={folder / 'books'}\nrightTabs={folder}\ncheckUpdates=0\nmaximized=0\nbookView=1\n")
        environment = {"PATH": "/usr/bin:/bin", "DISPLAY": os.environ["DISPLAY"], "HOME": str(folder), "LANG": "C.UTF-8", "XDG_RUNTIME_DIR": str(folder), "XDG_CONFIG_HOME": str(folder / "config")}
        screen = measure.Screen(environment["DISPLAY"])
        app = subprocess.Popen([program], env=environment, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            screen.drawn(5)
            time.sleep(1)
            screen.move(500, 400)
            for keys in (["Home"], ["Down"], ["space"]):
                screen.focus()
                screen.key(*keys)
                screen.drawn(3)
            time.sleep(1)
            screen.focus()

            def press(name, pause):
                nonlocal faults
                start = time.monotonic()
                screen.key(name)
                times = screen.pictures(pause)
                moved = times[-1] - start if times else 0
                faults += moved < MOVING
                print(f"{name:5} then {pause:.1f} s: {len(times):3} pictures in {moved:.2f} s", "" if moved >= MOVING else " JUMPED")

            # The cover and the first leaf also prepare the drawing
            for _ in range(2):
                screen.key("Right")
                screen.pictures(2)
            for pause in (0.3, 0.9, 1.3, 2.0):
                for name in ["Right"] * 4 + ["Left"] * 3:
                    press(name, pause)
            code = screen.x.XKeysymToKeycode(screen.display, measure.ctypes.c_ulong(screen.x.XStringToKeysym(b"Right")))
            start = time.monotonic()
            screen.test.XTestFakeKeyEvent(screen.display, code, 1, measure.ctypes.c_ulong(0))
            screen.x.XFlush(screen.display)
            times = screen.pictures(3)
            screen.test.XTestFakeKeyEvent(screen.display, code, 0, measure.ctypes.c_ulong(0))
            screen.x.XFlush(screen.display)
            after = [t for t in times if t - start > 1.5]
            faults += len(after) < 10
            print(f"held for 3 s: {len(times)} pictures, {len(after)} of them in the second half")
            screen.pictures(1)
            press("Right", 1.0)
        finally:
            app.terminate()
            app.wait()
    print("The pages turn as they should." if not faults else f"{faults} faults")
    return 1 if faults else 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(*sys.argv[1:]))
