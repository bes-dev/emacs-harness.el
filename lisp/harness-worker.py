"""Optional POSIX ACP transport. Only contiguous, equivalent text deltas merge."""
# SPDX-License-Identifier: MIT
import json
import os
import selectors
import signal
import subprocess
import sys
import time


def text_frame(line):
    """Split off text only when all other fields can be compared."""
    if b'agent_message_chunk' not in line:
        return None
    try:
        msg = json.loads(line)
        if 'id' in msg or msg['method'] != 'session/update':
            return None
        update = msg['params']['update']
        body = update['content']
        if update['sessionUpdate'] != 'agent_message_chunk' or body['type'] != 'text':
            return None
        text = body.pop('text')
        if isinstance(text, str):
            return msg, text
    except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
        pass
    return None


class Batch:
    def __init__(self, output):
        self.output = output
        self.template = None
        self.parts = []
        self.deadline = None
        self.size = 0

    def flush(self):
        if self.template is not None:
            self.template['params']['update']['content']['text'] = ''.join(self.parts)
            self.output.write(json.dumps(self.template, separators=(',', ':')).encode() + b'\n')
            self.template = self.deadline = None
            self.parts.clear()
            self.size = 0
        self.output.flush()

    def add(self, line):
        frame = text_frame(line)
        if frame is None:
            self.flush()
            self.output.write(line + b'\n')
            self.output.flush()
            return
        template, text = frame
        if self.template != template:
            self.flush()
            self.template = template
            self.deadline = time.monotonic() + 0.008
        self.parts.append(text)
        self.size += len(text)
        if self.size >= 8192 or len(self.parts) >= 192 or time.monotonic() >= self.deadline:
            self.flush()


def relay(agent, output):
    batch = Batch(output)
    partial = bytearray()
    with selectors.DefaultSelector() as selector:
        selector.register(agent.stdout, selectors.EVENT_READ)
        while True:
            delay = None if batch.deadline is None else max(0, batch.deadline-time.monotonic())
            if not selector.select(delay):
                batch.flush()
                continue
            block = os.read(agent.stdout.fileno(), 65536)
            if not block:
                batch.flush()
                if partial:
                    output.write(partial)
                    output.flush()
                return
            lines = block.split(b'\n')
            if len(lines) == 1:
                partial.extend(block)
                continue
            batch.add(bytes(partial) + lines[0])
            for line in lines[1:-1]:
                batch.add(line)
            partial = bytearray(lines[-1])


def main():
    # Inherit stdin and stderr. Prompt/cancel traffic never waits for a batch.
    with subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE) as agent:
        def stop(*_):
            raise SystemExit(1)
        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            signal.signal(sig, stop)
        try:
            relay(agent, sys.stdout.buffer)
            return agent.wait()
        finally:
            if agent.poll() is None:
                agent.terminate()
                try:
                    agent.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    agent.kill()


if __name__ == '__main__':
    sys.exit(main())
