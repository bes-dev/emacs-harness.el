"""Run native menus in a separate Emacs with a temporary home."""
# SPDX-License-Identifier: MIT
import os
from pathlib import Path
import subprocess
import sys
import tempfile

script = Path(__file__).resolve()
with tempfile.TemporaryDirectory() as home:
    report = Path(home) / "tour.log"
    env = dict(PATH=os.environ["PATH"], HOME=home, HARNESS_TOUR=str(report),
               LANG="en_US.UTF-8", TERM=os.environ.get("TERM", "xterm-256color"))
    for name in ("DISPLAY", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR", "XAUTHORITY"):
        if name in os.environ:
            env[name] = os.environ[name]
    display = ["-geometry", "168x38"] if "--gui" in sys.argv else ["-nw"]
    run = subprocess.run(["emacs", "-Q", *display, "-L", str(script.parents[1] / "lisp"),
                          "-l", str(script.with_suffix(".el"))],
                         cwd=home, env=env, timeout=20)
    text = report.read_text() if report.exists() else ""
    print(text)
    run.check_returncode()
    if not text.endswith("PASS\n"):
        raise SystemExit("Keyboard tour failed")
