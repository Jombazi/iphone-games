"""Simulator test: fake server here, real touches in ui/UITests.swift. run.py <Host.app> <screenshots folder>"""
import json
import re
import shutil
import ssl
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
        ["Now test it", "نعم، تابع من فضلك", "Can I switch from Individual to Organization later?"], ["Third best", "Third two", "Third three"]]
HTTP, HTTPS = 8765, 8766
state = {}


def reset():
    state.update(turn=1, ready={}, sent=[], dismissed=[], refused=0, generated=0, redirected=0)


class Server(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, code, body, cookie=None):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        if cookie:
            self.send_header("Set-Cookie", cookie)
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
        if self.server.server_port == HTTP:  # like the real server's plain address: only redirects
            state["redirected"] += "quick-replies" in url.path
            self.send_response(301)
            self.send_header("Location", f"https://127.0.0.1:{HTTPS}{self.path}")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if url.path == "/api/status":
            return self.reply(200, {"ok": True})
        if url.path == "/auth/password-login":
            return self.reply(200, {"ok": True}, "session=test; Path=/; Secure; HttpOnly")
        turn = state["turn"]
        if self.headers.get("Authorization") != "Bearer test" and "session=test" not in self.headers.get("Cookie", ""):
            state["refused"] += 1
            return self.reply(401, {})
        if url.path == "/api/sent":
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


def certificate(folder):
    """A throwaway authority and a 127.0.0.1 certificate, made fresh for every run."""
    def openssl(*args):
        subprocess.run(["openssl", *args], cwd=folder, check=True, capture_output=True)
    (folder / "ca.cnf").write_text("[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n[dn]\nCN=Test CA\n"
                                   "[v3]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n"
                                   "subjectKeyIdentifier=hash\n")
    (folder / "leaf.cnf").write_text("subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n"
                                     "basicConstraints=CA:FALSE\n")
    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "30", "-config", "ca.cnf",
            "-keyout", "ca.key", "-out", "ca.pem")
    openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-config", "ca.cnf", "-subj", "/CN=127.0.0.1",
            "-keyout", "leaf.key", "-out", "leaf.csr")
    openssl("x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-sha256",
            "-days", "30", "-extfile", "leaf.cnf", "-out", "leaf.pem")
    return folder / "ca.pem", folder / "leaf.pem", folder / "leaf.key"


def serve(folder):
    ca, chain, key = certificate(folder)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(chain, key)
    secure = ThreadingHTTPServer(("127.0.0.1", HTTPS), Server)
    secure.socket = context.wrap_socket(secure.socket, server_side=True)
    for server in (ThreadingHTTPServer(("127.0.0.1", HTTP), Server), secure):
        threading.Thread(target=server.serve_forever, daemon=True).start()
    return ca


def run(*command, check=True):
    return subprocess.run(command, check=check, capture_output=True, text=True).stdout


def simctl(*args, check=True):
    return run("xcrun", "simctl", *args, check=check)


devices = json.loads(simctl("list", "devices", "available", "-j"))["devices"]
DEVICE = next(d["udid"] for runtime in sorted(devices, reverse=True) if "iOS" in runtime
              for d in devices[runtime] if d["name"].startswith("iPhone") and "Pro" in d["name"])
reset()
ca = serve(Path(tempfile.mkdtemp()))
simctl("boot", DEVICE, check=False)
simctl("bootstatus", DEVICE, "-b")
simctl("keychain", DEVICE, "add-root-cert", str(ca))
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

# The add-on copies the system Handoff tone, 7 dB louder, into the app's Library/Sounds as a PCM file.
data = Path(simctl("get_app_container", DEVICE, "com.jombazi.quickreplies.host", "data").strip())
tone = data / "Library/Sounds/Handoff7.caf"
info = run("afinfo", str(tone), check=False) if tone.exists() else ""
duration = re.search(r"estimated duration: ([\d.]+)", info)
tone_ok = re.search(r"Data format:.*('lpcm'|Int16)", info) is not None and duration is not None and 0 < float(duration.group(1)) < 30
print(f"TONE {'ok' if tone_ok else 'FAILED'}: {tone}")
if tone.exists():
    shutil.copy(tone, SHOTS / tone.name)
print("\n".join(line for line in info.splitlines() if "Data format" in line or "duration" in line))
sys.exit(test.returncode or (0 if tone_ok else 1))
