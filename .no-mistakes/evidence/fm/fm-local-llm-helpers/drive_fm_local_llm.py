"""Drive bin/fm-local-llm.py as a CLI against a disposable OpenAI-compatible stub endpoint.

Usage: python3 drive_fm_local_llm.py <path-to-fm-local-llm.py>
Prints a human-readable transcript of every invocation and the request the endpoint received.
"""
import json
import os
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

CLI = sys.argv[1]
mode = {"v": "commit"}
seen = []
R = {
    "commit": {"choices": [{"finish_reason": "stop", "message": {"content": "feat(app): add greeting module\n\nAdd hello.txt with a greeting."}}]},
    "summary": {"choices": [{"finish_reason": "stop", "message": {"content": "* test_login failed\n* cause: timeout in auth.py\n- inspect src/auth.py first"}}]},
    "length": {"choices": [{"finish_reason": "length", "message": {"content": "- test_login failed because the auth serv"}}]},
    "length_commit": {"choices": [{"finish_reason": "length", "message": {"content": "feat(app): add greeting"}}]},
    "badchoice": {"choices": ["oops"]},
    "empty": {"choices": []},
    "six": {"choices": [{"finish_reason": "stop", "message": {"content": "- a\n- b\n- c\n- d\n- e\n- f"}}]},
    "badsubject": {"choices": [{"finish_reason": "stop", "message": {"content": "Added a greeting"}}]},
}


class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        user = body["messages"][1]["content"]
        seen.append({"path": self.path, "model": body.get("model"), "max_tokens": body.get("max_tokens"),
                     "chat_template_kwargs": body.get("chat_template_kwargs"), "stream": body.get("stream"),
                     "user_len": len(user), "user_head": user[:70], "user_tail": user[-30:]})
        if mode["v"] == "http500":
            self.send_response(500)
            self.end_headers()
            return
        d = json.dumps(R[mode["v"]]).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(d)))
        self.end_headers()
        self.wfile.write(d)

    def log_message(self, *a):
        pass


srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
Thread(target=srv.serve_forever, daemon=True).start()
port = srv.server_port

with tempfile.TemporaryDirectory() as w:
    w = Path(w)
    home = w / "home"
    (home / "config").mkdir(parents=True)
    env = {k: v for k, v in os.environ.items() if k != "FM_CONFIG_OVERRIDE"}
    env["FM_HOME"] = str(home)

    def run(title, m, args, stdin=""):
        mode["v"] = m
        before = len(seen)
        p = subprocess.run([sys.executable, CLI, *args], input=stdin, text=True, capture_output=True, env=env)
        print(f"## {title}  [endpoint reply: {m}]")
        print(f"$ fm-local-llm.py {' '.join(args)}")
        print(f"exit={p.returncode}")
        print("--stdout--\n" + p.stdout + "--stderr--\n" + p.stderr)
        for r in seen[before:]:
            print("endpoint received:", json.dumps(r))
        print()

    run("S1 missing config", "commit", ["commit-msg"], "diff")
    (home / "config" / "local-llm.json").write_text(json.dumps({"base_url": f"http://127.0.0.1:{port}/v1", "model": "lab-model"}))
    repo = w / "repo"
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    (repo / "hello.txt").write_text("hi\n")
    subprocess.run(["git", "-C", str(repo), "add", "hello.txt"], check=True)
    run("S2 commit-msg --repo staged diff", "commit", ["commit-msg", "--repo", str(repo)])
    log = w / "ci.log"
    log.write_text("FAIL test_login\nTimeout in auth.py\n")
    run("S3 summarise-log file (mixed * / - markers)", "summary", ["summarise-log", str(log)])
    big = w / "big.log"
    big.write_text("noise\n" * 40000 + "FINAL ERROR LINE\n")
    run("S4 large log trimmed (240k chars in)", "summary", ["summarise-log", str(big)])
    run("S5 summary cut off at token limit", "length", ["summarise-log", str(log)])
    run("S5b commit cut off at token limit", "length_commit", ["commit-msg"], "diff --git a/x b/x\n+x")
    run("S6 malformed (non-object) choice", "badchoice", ["summarise-log", str(log)])
    run("S6b empty choices list", "empty", ["commit-msg"], "diff")
    run("S6c six bullets rejected", "six", ["summarise-log", str(log)])
    run("S6d non-conventional subject rejected", "badsubject", ["commit-msg"], "diff")
    run("S7 HTTP 500 from endpoint", "http500", ["commit-msg"], "diff")
    (home / "config" / "local-llm.json").write_text(json.dumps({"base_url": "http://127.0.0.1:1/v1", "model": "lab-model"}))
    run("S8 unreachable endpoint", "commit", ["commit-msg"], "diff")

srv.shutdown()
