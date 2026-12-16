"""Run from the repo root. Real Emacs and elmee, disposable HOME, stub model."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, result):
        body = json.dumps(result).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply({"data": [{"id": "stub", "object": "model"}]})

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        names = [tool["function"]["name"] for tool in request.get("tools", [])]
        messages = request["messages"]
        message = {"role": "assistant", "content": "OK"}
        expected = {"mcp__coauthor__" + name for name in
                    ("read_draft", "note", "suggest", "materials")}
        if {"mcp__emacs__wiki_search", "mcp__emacs__wiki_read", "mcp__emacs__wiki_write"} <= set(names):
            if messages[-1]["role"] == "tool" and "\u041f\u0440\u0438\u0432\u0435\u0442 \U0001f30d" not in str(messages[-1]):
                message["content"] = "Missing Unicode in Wiki tool result"
            elif "Synthetic evidence" in str(messages[-1]) and "projects/demo/item" not in str(messages[-1]):
                message["content"] = "See [[projects/demo/item]]"
            else:
                reading = "projects/demo/item" in str(messages[-1])
                name = "wiki_read" if reading else "wiki_search"
                args = {"id": "projects/demo/item"} if reading else {"query": "sample"}
                call = {"name": "mcp__emacs__" + name, "arguments": json.dumps(args)}
                message.update(content="", tool_calls=[
                    {"id": f"wiki-{len(messages)}", "type": "function", "function": call}
                ])
        elif "mcp__emacs__context" in names:
            if expected.intersection(names):
                message["content"] = "Tools leaked"
            elif messages[-1]["role"] == "user":
                call = {"name": "mcp__emacs__context", "arguments": "{}"}
                message.update(content="", tool_calls=[
                    {"id": "editor-call", "type": "function", "function": call}
                ])
            elif "Origin-selection" in str(messages[-1]):
                message["content"] = "Editor context received"
            else:
                message["content"] = "Missing editor context"
        elif not expected <= set(names):
            message["content"] = "Unexpected tools " + repr(names)
        elif messages[-1]["role"] == "user":
            sources = "Use only the materials tool" in str(messages[-2:])
            name = "materials" if sources else "read_draft"
            args = {"source": "1/source.md"} if sources else {}
            call = {"name": "mcp__coauthor__" + name, "arguments": json.dumps(args)}
            message.update(content="", tool_calls=[
                {"id": f"call-{len(messages)}", "type": "function", "function": call}
            ])
        elif "Source excerpt" in str(messages[-1]):
            message["content"] = "source.md"
        elif "Test run" not in str(messages[-1]):
            message["content"] = "Missing draft"
        elif "First line of the final reply must be Topic:" in str(messages):
            message["content"] = "Topic: Open question about the draft\nOK"
        self.reply({"choices": [{"message": message}],
                    "usage": {"prompt_tokens": 7, "completion_tokens": 2}})


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory() as home:
            env = dict(PATH=os.environ["PATH"], HOME=home, AUDIT_CASE="local",
                       ELMEE_BASE_URL=f"http://127.0.0.1:{server.server_port}/v1",
                       ELMEE_API_KEY="stub", LANG="en_US.UTF-8")
            if "--wiki" in sys.argv:
                env["WIKI_PATH"] = str(Path("../wiki").resolve())
            if "--worker" in sys.argv:
                env["LAB_WORKER"] = "1"
            if "--with-workbench" in sys.argv:
                env["WORKBENCH_PATH"] = str(Path(os.environ.get("WORKBENCH_PATH", "../workbench")).resolve())
            subprocess.run(["emacs", "-Q", "--batch", "-L", os.getcwd(),
                            "-L", Path(os.environ.get("HARNESS_DIR", "../..")).resolve() / "lisp",
                            "-l", Path(__file__).resolve().with_suffix(".el")],
                           cwd=home, env=env, timeout=15, check=True)
        server.shutdown()
