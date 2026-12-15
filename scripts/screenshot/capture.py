#!/usr/bin/env python3
"""Capture the README screenshot: pim as an ACP agent inside Toad."""

import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
TMUX = os.environ.get("TMUX_BIN", "tmux")
TOAD = os.environ.get("TOAD_BIN", "toad")
PROMPT = "Run the tests and explain how this coding agent is organized."
ANSWER = (
    "All **83 tests passed**. pim is a native **ACP agent**:\n\n"
    "- `sdk/acp_agent`: ACP server, tool streaming, prompt queue\n"
    "- `sdk/coding_agent`: bash tool, attachments, sessions\n"
    "- `sdk/agent_session`: agent loop and JSONL journals\n\n"
    "Use it from Toad with `toad acp \"pim acp\"`, or from Zed/Devin via ACP."
)


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def sse(events):
    return "".join(
        f"event: {kind}\ndata: {json.dumps({'type': kind, **data})}\n\n"
        for kind, data in events
    )


def mock_events(call):
    if call == 1:
        tool = {
            "type": "function_call",
            "id": "fc_demo",
            "call_id": "call_demo",
            "name": "bash",
            "arguments": json.dumps({"command": 'echo "83 tests passed"'}),
            "status": "completed",
        }
        return [
            ("response.created", {"response": {"status": "in_progress"}}),
            ("response.output_item.added", {"output_index": 0, "item": {**tool, "arguments": "", "status": "in_progress"}}),
            ("response.function_call_arguments.delta", {"output_index": 0, "delta": '{"command":'}),
            ("response.function_call_arguments.delta", {"output_index": 0, "delta": '"echo \\"83 tests passed\\""}'}),
            ("response.output_item.done", {"output_index": 0, "item": tool}),
            ("response.completed", {"response": {
                "status": "completed", "output": [tool], "error": None, "incomplete_details": None,
                "usage": {"input_tokens": 100, "output_tokens": 16, "total_tokens": 116},
            }}),
        ]
    message = {
        "type": "message",
        "id": "msg_demo",
        "role": "assistant",
        "status": "completed",
        "content": [{"type": "output_text", "text": ANSWER, "annotations": []}],
    }
    events = [
        ("response.created", {"response": {"status": "in_progress"}}),
        ("response.output_item.added", {"output_index": 0, "item": {**message, "content": [], "status": "in_progress"}}),
    ]
    for chunk in ("All **83 tests passed**. ", "pim is a native **ACP agent**:\n\n",
                  "- `sdk/acp_agent`: ACP server, tool streaming, prompt queue\n",
                  "- `sdk/coding_agent`: bash tool, attachments, sessions\n",
                  "- `sdk/agent_session`: agent loop and JSONL journals\n\n",
                  'Use it from Toad with `toad acp "pim acp"`, or from Zed/Devin via ACP.'):
        events.append(("response.output_text.delta", {"output_index": 0, "delta": chunk}))
    events.extend([
        ("response.output_item.done", {"output_index": 0, "item": message}),
        ("response.completed", {"response": {
            "status": "completed", "output": [message], "error": None, "incomplete_details": None,
            "usage": {"input_tokens": 120, "output_tokens": 48, "total_tokens": 168},
        }}),
    ])
    return events


class MockHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        self.rfile.read(length)
        self.server.calls += 1
        body = sse(mock_events(self.server.calls)).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def start_mock_server():
    server = ThreadingHTTPServer(("127.0.0.1", 0), MockHandler)
    server.calls = 0
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def wait_for(tmux, deadline, needle, message):
    while time.monotonic() < deadline:
        pane = run(*tmux, "capture-pane", "-t", "capture", "-p",
                   capture_output=True).stdout
        if needle in pane:
            return pane
        time.sleep(0.15)
    raise RuntimeError(f"{message}:\n{pane}")


def main():
    for executable in (TMUX, "node", "moon", TOAD):
        if not shutil.which(executable):
            raise SystemExit(f"Missing {executable}; see scripts/screenshot/README.md")
    run("moon", "build", cwd=ROOT)
    pim = ROOT / "_build/native/debug/build/cmd/pim/pim.exe"
    if not pim.exists():
        raise SystemExit(f"Native pim binary not found at {pim}")
    server = start_mock_server()
    try:
        with tempfile.TemporaryDirectory(prefix="pim-demo-", dir="/tmp") as temporary:
            base = Path(temporary)
            cwd = base / "demo"
            bin_dir = base / "bin"
            xdg_config = base / "xdg-config"
            xdg_data = base / "xdg-data"
            xdg_state = base / "xdg-state"
            config = base / "config"
            sessions = base / "sessions"
            for directory in (cwd, bin_dir, xdg_config / "toad", xdg_data, xdg_state, config, sessions):
                directory.mkdir(parents=True)
            (cwd / "README.md").write_text("# demo\n")
            (xdg_config / "toad" / "toad.json").write_text("{}\n")
            os.symlink(pim, bin_dir / "pim")
            tmux = [TMUX, "-f", "/dev/null", "-S", str(base / "tmux.sock")]
            command = shlex.join([
                "env",
                f"PATH={bin_dir}:{os.environ.get('PATH', '')}",
                f"XDG_CONFIG_HOME={xdg_config}",
                f"XDG_DATA_HOME={xdg_data}",
                f"XDG_STATE_HOME={xdg_state}",
                f"PIM_CONFIG_DIR={config}",
                f"PIM_SESSION_DIR={sessions}",
                "DEEPSEEK_API_KEY=screenshot-only",
                f"DEEPSEEK_BASE_URL=http://127.0.0.1:{server.server_address[1]}",
                "COLORTERM=truecolor",
                "TERM=xterm-256color",
                TOAD, "acp", "pim acp", str(cwd),
            ])
            try:
                run(*tmux, "new-session", "-d", "-s", "capture", "-x", "120", "-y", "36",
                    "-c", str(cwd), command)
                deadline = time.monotonic() + 20
                wait_for(tmux, deadline, "pim connected", "pim did not connect to Toad")
                wait_for(tmux, deadline, "How can I help", "Toad input did not appear")
                time.sleep(0.4)
                run(*tmux, "send-keys", "-t", "capture", "-l", PROMPT)
                run(*tmux, "send-keys", "-t", "capture", "Enter")
                wait_for(tmux, deadline, "All 83 tests passed", "Toad did not render the reply")
                time.sleep(0.5)
                ansi = run(*tmux, "capture-pane", "-t", "capture", "-p", "-e", "-N",
                           capture_output=True).stdout
                for root in [os.path.realpath(str(base)), str(base)]:
                    ansi = ansi.replace(root, "~/projects/pi.mbt")
                output = ROOT / "docs/assets/toad-session.png"
                run("node", str(HERE / "render.mjs"), str(output), input=ansi, cwd=ROOT)
                print(f"Generated {output.relative_to(ROOT)}")
            finally:
                subprocess.run([*tmux, "kill-server"], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    main()
