"""Simulator test: fake server, real taps. run.py <Host.app> <screenshots folder>"""
import json
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

APP, SHOTS = sys.argv[1], Path(sys.argv[2])
SHOTS.mkdir(parents=True, exist_ok=True)
BUNDLE = "com.jombazi.quickreplies.host"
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
        if self.headers.get("Authorization") != "Bearer test":
            state["refused"] += 1
            return self.reply(401, {})
        turn = state["turn"]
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


def elements():
    found = []

    def walk(node):
        if isinstance(node, list):
            for item in node:
                walk(item)
        elif isinstance(node, dict):
            found.append(node)
            walk(node.get("children") or [])
    walk(json.loads(run("axe", "describe-ui", "--udid", DEVICE)))
    return found


def find(label):
    return next((e for e in elements() if e.get("AXLabel") == label), None)


def wait_for(what, test, seconds=25):
    end = time.time() + seconds
    while time.time() < end:
        value = test()
        if value:
            print("ok:", what, flush=True)
            return value
        time.sleep(0.5)
    simctl("io", DEVICE, "screenshot", str(SHOTS / "failed.png"), check=False)
    print("state:", state, "\nscreen:", [(e.get("AXLabel"), e.get("AXValue")) for e in elements()])
    raise SystemExit(f"FAILED: {what}")


def middle(element):
    f = element["frame"]
    return str(round(f["x"] + f["width"] / 2)), str(round(f["y"] + f["height"] / 2))


def touch(attempts):
    """First way of touching the screen that the tap tool accepts; prints why the others failed."""
    for number, attempt in enumerate(attempts):
        if number == len(attempts) - 1:
            subprocess.run(["open", "-a", "Simulator", "--args", "-CurrentDeviceUDID", DEVICE], check=False)
            time.sleep(8)
        result = subprocess.run(["axe", *attempt, "--udid", DEVICE], capture_output=True, text=True)
        if result.returncode == 0:
            print("touched with:", " ".join(attempt[:1] + attempt[5:]) or "point", flush=True)
            return
        print("touch failed:", attempt, (result.stderr + result.stdout).strip()[:1500], flush=True)
    print(subprocess.run(["axe", "doctor", "--udid", DEVICE], capture_output=True, text=True).stdout[:3000])
    raise SystemExit("FAILED: the tap tool cannot touch this simulator")


def tap(label):
    x, y = middle(find(label))
    point = ["tap", "-x", x, "-y", y]
    touch([point, point + ["--tap-style", "physical"], point + ["--tap-style", "simulator"],
           ["touch", "-x", x, "-y", y, "--down", "--up", "--delay", "0.05"], point])


def hold(label):
    x, y = middle(find(label))
    long = ["touch", "-x", x, "-y", y, "--down", "--up", "--delay", "1"]
    touch([long, ["tap", "-x", x, "-y", y, "--hold", "1"], long])


def shot(name):
    time.sleep(0.7)
    simctl("io", DEVICE, "screenshot", str(SHOTS / f"{name}.png"))


def box():
    return any("No, leave it" in str(e.get("AXValue")) for e in elements())


def launch(*args):
    simctl("terminate", DEVICE, BUNDLE, check=False)
    reset()
    simctl("launch", DEVICE, BUNDLE, *args)


devices = json.loads(simctl("list", "devices", "available", "-j"))["devices"]
DEVICE = next(d["udid"] for runtime in sorted(devices, reverse=True) if "iOS" in runtime
              for d in devices[runtime] if d["name"].startswith("iPhone") and "Pro" in d["name"])
reset()
threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", 8765), Server).serve_forever, daemon=True).start()
simctl("boot", DEVICE, check=False)
simctl("bootstatus", DEVICE, "-b")
simctl("install", DEVICE, APP)

launch()
wait_for("three replies appear after the last reply", lambda: all(find(t) for t in SETS[0]))
shot("1-replies")
assert state["generated"] == 1, state
wait_for("keychain and shared folder work in a re-signed copy",
         lambda: "keychain 0 0 saved" in state["reports"] and "folder ok" in state["reports"])
tap(SETS[0][0])
wait_for("tap sends the reply once", lambda: state["sent"] == [SETS[0][0]])
wait_for("used replies go away", lambda: not find(SETS[0][1]))
wait_for("new replies follow the next answer", lambda: all(find(t) for t in SETS[1]))
shot("2-next")
assert state["sent"] == [SETS[0][0]] and state["dismissed"], state

launch()
wait_for("replies return after relaunch", lambda: find(SETS[0][1]))
hold(SETS[0][1])
wait_for("hold puts the text in the box", box)
time.sleep(1)
assert not state["sent"], state
print("ok: hold sends nothing")
shot("3-hold")

launch("-noKeyboardSend")
wait_for("replies appear", lambda: find(SETS[0][1]))
tap(SETS[0][1])
wait_for("without keyboard send, it is sent by the Send button or stays in the box",
         lambda: state["sent"] == [SETS[0][1]] or box())
print("fallback:", "Send button" if state["sent"] else "text left in the box")
print("ALL PASSED; requests without sign-in:", state["refused"])
