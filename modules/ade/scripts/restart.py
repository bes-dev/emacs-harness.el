"""Three independent Emacs processes, real elmee and a disposable local provider."""
# SPDX-License-Identifier: MIT
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

calls = []


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, value):
        body = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.send({"data": [{"id": "stub", "object": "model"}]})

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        calls.append(req["messages"])
        if "Interrupt this turn" in str(calls[-1]):
            (Path(home) / "provider-received").touch()
            time.sleep(8)
            return
        self.send({"choices": [{"message": {"role": "assistant", "content": "Fixture complete"}}],
                   "usage": {"prompt_tokens": 8, "completion_tokens": 2}})


if __name__ == "__main__":
    root = Path(__file__).resolve().parent.parent
    harness = Path(os.environ.get("HARNESS_DIR", root.parent.parent)).resolve() / "lisp"
    with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        for phase in ("write", "interrupt", "restore"):
            env = dict(PATH=os.environ["PATH"], HOME=home, ADE_TEST=phase,
                       ELMEE_BASE_URL=f"http://127.0.0.1:{server.server_port}/v1",
                       ELMEE_API_KEY="stub", LANG="en_US.UTF-8")
            command = ["emacs", "-Q", "--batch", "-L", harness, "-L", root,
                       "-l", root / "scripts/restart.el"]
            if phase == "interrupt":
                with subprocess.Popen(command, cwd=home, env=env) as editor:
                    try:
                        deadline = time.monotonic() + 22
                        while not (Path(home) / "checkpoint-ready").exists():
                            assert editor.poll() is None and time.monotonic() < deadline
                            time.sleep(.05)
                    finally:
                        if editor.poll() is None:
                            editor.kill()
            else:
                subprocess.run(command, cwd=home, env=env, timeout=25, check=True)
            for path in (Path(home) / ".emacs.d/harness-ade").rglob("*.eld"):
                assert not path.stat().st_mode & 0o077
                assert "NO-ATTACHMENT" not in path.read_text()
            if phase == "restore":
                assert "Explicit follow-up" in str(calls[2])
                assert "Interrupt this turn" in str(calls[-1])
                assert "NO-SOURCE" not in str(calls[-1])
            assert len(calls) == (4 if phase == "restore" else 2), (phase, len(calls))
            assert all("Do not send" not in str(turn) for turn in calls)
            print(phase, "total provider requests:", len(calls))
        server.shutdown()
