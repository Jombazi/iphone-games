"""Simulator test: fake server here, real touches in ui/UITests.swift. run.py <Host.app> <screenshots folder>"""
import json
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

APP, SHOTS = sys.argv[1], Path(sys.argv[2])
SHOTS.mkdir(parents=True, exist_ok=True)
SETS = [["Yes, go ahead", "No, leave it", "What would change if you did that, and can it be undone later?"],
        ["Now test it", "نعم، تابع من فضلك", "Stop"], ["Third best", "Third two", "Third three"]]
state = {}


def reset():
    state.update(turn=1, ready={}, sent=[], dismissed=[], reports=[], refused=0, generated=0)


class Server(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/test/reset":
            reset()
            return self.reply(200, {})
        if url.path == "/test/state":
            return self.reply(200, state)
        turn = state["turn"]
        if self.headers.get("Authorization") != "Bearer test":
            state["refused"] += 1
            return self.reply(401, {})
        if url.path == "/api/report":
            state["reports"].append(query["text"])
        elif url.path == "/api/sent":
            state["sent"].append(query["text"])
            state["turn"] += 1
        elif url.path.startswith("/api/plugins/quick-replies/"):
            assert query["session_id"] == "chat-1", query
            action = url.path.rsplit("/", 1)[1]
            if action == "dismiss":
                state["dismissed"].append(turn)
                return self.reply(200, {"ok": True})
            if action == "generate":
                state["generated"] += 1
                time.sleep(1)
                state["ready"][turn] = SETS[(turn - 1) % len(SETS)]
            ready = state["ready"].get(turn)
            return self.reply(200, {"state": "ready" if ready else "context", "replies": ready or [], "turn_at": turn})
        self.reply(200, {"ok": True})

    do_GET = do_POST = handle_any


def run(*command, check=True):
    return subprocess.run(command, check=check, capture_output=True, text=True).stdout


def simctl(*args, check=True):
    return run("xcrun", "simctl", *args, check=check)


devices = json.loads(simctl("list", "devices", "available", "-j"))["devices"]
DEVICE = next(d["udid"] for runtime in sorted(devices, reverse=True) if "iOS" in runtime
              for d in devices[runtime] if d["name"].startswith("iPhone") and "Pro" in d["name"])
reset()
threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", 8765), Server).serve_forever, daemon=True).start()
simctl("boot", DEVICE, check=False)
simctl("bootstatus", DEVICE, "-b")
simctl("install", DEVICE, APP)

work = Path(tempfile.mkdtemp()).resolve() / "ui"
shutil.copytree(Path(__file__).resolve().parent / "ui", work)
subprocess.run(["xcodegen", "generate", "--quiet"], cwd=work, check=True)
test = subprocess.run(["xcodebuild", "test", "-project", str(work / "QuickRepliesUI.xcodeproj"), "-scheme", "Dummy",
                       "-destination", f"id={DEVICE}", "-parallel-testing-enabled", "NO",
                       "-resultBundlePath", str(work / "result.xcresult"), "-derivedDataPath", str(work / "derived")],
                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
print("\n".join(line for line in test.stdout.splitlines()
                if re.search(r"error:|Test Case|FALLBACK|Executed|TEST |warning: .*UITests", line)))
if test.returncode and "Test Case" not in test.stdout:
    print(test.stdout[-4000:])
subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(work / "result.xcresult"),
                "--output-path", str(SHOTS)], check=False, stdout=subprocess.DEVNULL)
sys.exit(test.returncode)
