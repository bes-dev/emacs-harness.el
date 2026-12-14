"""Keyboard lab: four independent, local ACP fixtures in a fresh Emacs."""
# SPDX-License-Identifier: MIT
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve()


def serve(role):
    def send(**fields):
        print(json.dumps(dict(jsonrpc="2.0", **fields)), flush=True)

    def update(**fields):
        send(method="session/update", params=dict(sessionId=role, update=fields))

    def text(value):
        update(sessionUpdate="agent_message_chunk", content=dict(type="text", text=value))

    def finish(reason="end_turn"):
        nonlocal pending
        send(id=pending, result=dict(stopReason=reason))
        pending = None

    pending = None
    turn = 0
    progress = 0
    while True:
        if role == "Tests" and pending and not select.select([sys.stdin], [], [], .45)[0]:
            progress += 1
            text(f"Suite {progress}/40 passed\n")
            if progress == 40:
                finish()
            continue
        line = sys.stdin.readline()
        if not line:
            return
        req = json.loads(line)
        method = req.get("method")
        if method == "session/prompt":
            pending = req["id"]
            turn += 1
            if turn > 1:
                text("Local follow-up received. No network request was made.")
                finish()
            elif role == "API":
                text("The price parser rounds twice. See ./price.py:3\n")
                field = dict(title="Scope", description="Which scope?", enum=["parser", "project"])
                form = dict(scope=dict(sessionId=role), requestedSchema=dict(properties=dict(scope=field)))
                send(id="scope", method="elicitation/create", params=dict(mode=dict(form=form)))
            elif role == "Tests":
                text("Checking the invoice suite…\n")
            elif role == "Docs":
                time.sleep(.6)
                text("The migration guide is ready. See ./guide.md:2\n")
                finish()
            elif role == "Build":
                time.sleep(.9)
                send(id=pending, error=dict(code=-32001, message="Fixture build failed · missing target"))
                pending = None
        elif method == "session/cancel" and pending:
            finish("cancelled")
        elif method == "_session/steering":
            send(id=req["id"], result={"outcome": "injected"})
            text("Local steering received.\n")
        elif req.get("id") == "scope" and pending:
            result = req.get("result", {})
            scope = result.get("content", {}).get("scope", "declined")
            text("Scope: " + scope + "\n")
            finish()
        elif method and "id" in req:
            result = {"initialize": dict(protocolVersion=1, agentCapabilities={}),
                      "session/new": dict(sessionId=role)}.get(method, {})
            send(id=req["id"], result=result)


if __name__ == "__main__":
    if "--peer" in sys.argv:
        serve(sys.argv[-1])
    else:
        with tempfile.TemporaryDirectory() as home:
            for project in ("Billing", "Handbook"):
                (Path(home) / project).mkdir()
            (Path(home) / "Billing/price.py").write_text(
                "# Example only\ndef price(value):\n    return round(round(value, 3), 2)\n")
            (Path(home) / "Handbook/guide.md").write_text("# Upgrade\nCheck your local settings.\n")
            env = dict(PATH=os.environ["PATH"], TERM=os.environ.get("TERM", "xterm-256color"),
                       LANG="en_US.UTF-8", HOME=home, LAB_RUN=home,
                       LAB_PYTHON=sys.executable, LAB_SCRIPT=str(HERE))
            args = ["emacs", "-Q", "-L", str(Path(os.environ.get("HARNESS_DIR", HERE.parents[3])).resolve()), "-L", str(HERE.parent.parent), "-l", str(HERE.with_suffix(".el"))]
            if "--dock" in sys.argv:
                env["LAB_DOCK"] = "1"
            if "--gui" not in sys.argv:
                args.insert(1, "-nw")
            check = "--check" in sys.argv
            result = Path(home) / "result"
            if check:
                env["LAB_RESULT"] = str(result)
            process = subprocess.run(args, cwd=home, env=env, timeout=16 if check else None)
            if check:
                print(result.read_text())
            process.check_returncode()
