"""Measure PTY write to post-self-insert while independent ACP peers stream."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shutil
import signal
import struct
import sys
import tempfile
import termios
import time

SCRIPT = Path(__file__).resolve()


def peer():
    """Deterministic local JSON-RPC server. Never calls a real model."""
    for line in sys.stdin:
        req = json.loads(line)
        method = req["method"]
        result = {}
        if method == "initialize":
            result = {"protocolVersion": 1, "agentCapabilities": {}}
        elif method == "session/new":
            result = {"sessionId": "lab"}
        elif method == "session/prompt":
            count = int(os.environ["LAB_COUNT"])
            while not Path("start").exists():
                time.sleep(.005)
            for i in range(count):
                text = f"item-{i:05d} **done**\n" if i % 12 == 0 else "word "
                event = dict(sessionUpdate="agent_message_chunk",
                             content=dict(type="text", text=text))
                print(json.dumps(dict(jsonrpc="2.0", method="session/update",
                                      params=dict(sessionId="lab", update=event))))
                if i % 48 == 0:
                    sys.stdout.flush()
                    time.sleep(float(os.environ["LAB_PAUSE"]))
            result = {"stopReason": "end_turn"}
        if "id" in req:
            print(json.dumps(dict(jsonrpc="2.0", id=req["id"], result=result)), flush=True)


def run(args, folder):
    env = dict(PATH=os.environ["PATH"], HOME=str(folder), TERM="xterm-256color",
               LANG="en_US.UTF-8", LAB_COUNT=str(args.count), LAB_PAUSE=str(args.pause),
               LAB_RUN=str(folder), LAB_PYTHON=sys.executable, LAB_SCRIPT=str(SCRIPT),
               LAB_PEERS=str(args.peers), LAB_KEYS="120")
    if args.ade:
        env["ADE_DIR"] = str(args.ade.resolve())
    if args.dock:
        env["LAB_DOCK"] = "1"
    if args.worker:
        env["LAB_WORKER"] = "1"
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(folder)
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 36, args.width, 0, 0))
        emacs = shutil.which("emacs")
        os.execve(emacs, [emacs, "-nw", "-Q", "-L", str(args.root.resolve()),
                          "-l", str(SCRIPT.with_suffix(".el"))], env)
    try:
        sent = []
        end = time.monotonic() + 35
        next_key = None
        result = folder / "result"
        while time.monotonic() < end:
            if select.select([fd], [], [], .002)[0]:
                try:
                    if not os.read(fd, 65536):
                        break
                except OSError:
                    break
            if next_key is None and (folder / "ready").exists():
                next_key = time.monotonic()
                (folder / "start").touch()
            if next_key is not None and len(sent) < 120 and time.monotonic() >= next_key:
                sent.append(time.time())
                os.write(fd, b"z")
                next_key = time.monotonic() + .015
        if not result.exists():
            diag = folder / "timeout"
            raise RuntimeError(diag.read_text() if diag.exists() else "Probe timed out")
        data = json.loads(result.read_text())
        times = data.pop("times")
        assert len(times) == len(sent) == 120 and data["intact"], data
        delays = sorted(1000 * (b-a) for a, b in zip(sent, times))
        print(json.dumps(dict(data, width=args.width, peers=args.peers, per_peer=args.count,
                              p50_ms=round(delays[59], 2), p95_ms=round(delays[113], 2),
                              max_ms=round(delays[-1], 2))))
        if args.max_p95_ms is not None and delays[113] > args.max_p95_ms:
            raise RuntimeError(f"Input p95 {delays[113]:.1f} ms exceeds {args.max_p95_ms} ms")
    finally:
        os.close(fd)
        if os.waitpid(pid, os.WNOHANG)[0] == 0:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            os.waitpid(pid, 0)


if __name__ == "__main__":
    if "--peer" in sys.argv:
        peer()
    else:
        parser = argparse.ArgumentParser()
        parser.add_argument("--max-p95-ms", type=float)
        parser.add_argument("--dock", action="store_true")
        parser.add_argument("--worker", action="store_true")
        parser.add_argument("--ade", type=Path)
        parser.add_argument("--root", type=Path, default=SCRIPT.parent.parent)
        parser.add_argument("--peers", type=int, default=3)
        parser.add_argument("--count", type=int, default=6000)
        parser.add_argument("--width", type=int, default=140)
        parser.add_argument("--pause", type=float, default=.011)
        with tempfile.TemporaryDirectory() as temp:
            run(parser.parse_args(), Path(temp))
