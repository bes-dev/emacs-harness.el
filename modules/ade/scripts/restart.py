"""Two independent Emacs processes, real elmee and a disposable local provider."""
# SPDX-License-Identifier: MIT
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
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
        self.send({"choices": [{"message": {"role": "assistant", "content": "Fixture complete"}}],
                   "usage": {"prompt_tokens": 8, "completion_tokens": 2}})


if __name__ == "__main__":
    root = Path(__file__).resolve().parent.parent
    harness = Path(os.environ.get("HARNESS_DIR", root.parent.parent)).resolve()
    with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        for phase in ("write", "restore"):
            env = dict(PATH=os.environ["PATH"], HOME=home, ADE_TEST=phase,
                       ELMEE_BASE_URL=f"http://127.0.0.1:{server.server_port}/v1",
                       ELMEE_API_KEY="stub", LANG="en_US.UTF-8")
            subprocess.run(["emacs", "-Q", "--batch", "-L", harness, "-L", root,
                            "-l", root / "scripts/restart.el"],
                           cwd=home, env=env, timeout=25, check=True)
            assert len(calls) == 2, (phase, len(calls))
            assert all("Do not send" not in str(turn) for turn in calls)
            print(phase, "total provider requests:", len(calls))
        server.shutdown()
