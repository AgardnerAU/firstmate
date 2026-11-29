"""Live driver: runs the real bin/fm-local-llm.py against real local HTTP endpoints,
one per candidate home, and records which endpoint received the request."""
import json, os, subprocess, sys, tempfile, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

helper = sys.argv[1]
tmp = Path(tempfile.mkdtemp(prefix="fm-llm-live."))
seen = []


def mk(tag):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            seen.append((tag, self.path, body["model"]))
            out = json.dumps({"choices": [{"finish_reason": "stop",
                              "message": {"content": "- served by %s endpoint" % tag}}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(out)
    return H


servers = {}
for tag in ("root", "home", "cfg"):
    s = HTTPServer(("127.0.0.1", 0), mk(tag))
    threading.Thread(target=s.serve_forever, daemon=True).start()
    servers[tag] = s


def home(name, tag):
    d = tmp / name / "config"
    d.mkdir(parents=True)
    (d / "local-llm.json").write_text(json.dumps(
        {"base_url": "http://127.0.0.1:%d/v1" % servers[tag].server_port, "model": tag + "-model"}))
    return tmp / name


root = home("rootsel", "root")
fh = home("fmhome", "home")
cfg = home("cfgov", "cfg") / "config"
empty = tmp / "emptyroot"
(empty / "config").mkdir(parents=True)
base = {k: v for k, v in os.environ.items() if not k.startswith("FM_")}


def run(label, extra):
    seen.clear()
    p = subprocess.run([sys.executable, helper, "summarise-log"], input="FAIL test_x: boom\n",
                       env={**base, **extra}, capture_output=True, text=True)
    shown = {k: v.replace(str(tmp), "$TMP") for k, v in extra.items()}
    print(f"## {label}\n env: {shown}\n exit={p.returncode}\n stdout={p.stdout.strip()!r}\n"
          f" stderr={p.stderr.strip().replace(str(tmp), '$TMP')!r}\n endpoint hits={seen}\n")


print(f"helper: {helper}\n")
run("S1 FM_ROOT_OVERRIDE only -> selected home's endpoint", {"FM_ROOT_OVERRIDE": str(root)})
run("S2 FM_HOME beats FM_ROOT_OVERRIDE", {"FM_ROOT_OVERRIDE": str(root), "FM_HOME": str(fh)})
run("S3 FM_CONFIG_OVERRIDE beats both", {"FM_ROOT_OVERRIDE": str(root), "FM_HOME": str(fh),
                                         "FM_CONFIG_OVERRIDE": str(cfg)})
run("S4 adversarial: FM_ROOT_OVERRIDE to unconfigured home -> missing-config error naming it, no request",
    {"FM_ROOT_OVERRIDE": str(empty)})
run("S5 no FM_* vars -> falls back to code checkout config", {})
for s in servers.values():
    s.shutdown()
import shutil
shutil.rmtree(tmp)
