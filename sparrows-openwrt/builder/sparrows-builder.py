#!/usr/bin/env python3
"""The Sparrows builder page: build the station images in a browser, without the command line.

A small web server on this laptop only. It serves builder.html and runs ../build.sh for it: every check
and every step is build.sh's own, so the page and the terminal always build the same images.
Python's standard library only. Started by  ./build.sh  on a desktop, or  ./build.sh page.
Stopped by Ctrl+C in its terminal, or by Close in the page.

Safety (the Sparrows Tao, "Security audit"):
- It listens on 127.0.0.1 only: nothing on the Wi-Fi or the village can reach it.
- The page's address ends with a key, after #. The browser never sends that part in a request; the page
  sends it in a header, and every request for the API without it is refused. So another web page open
  in the same browser can't drive it.
- The Host header must be this address, so a web page can't reach it under a name of its own (DNS
  rebinding), and an Origin header, when there is one, must be this address too.
- Secrets (a radio key, an SSH key's passphrase, the sudo password) go to build.sh on stdin, or to sudo
  through its askpass helper: never on a command line, never in the log, never written by this server.

In the builder's container (--container, for Windows and macOS: Containerfile, build-windows.cmd,
build-mac.command), it listens inside the container, and the launcher publishes that port on the
computer's 127.0.0.1 only. The launcher makes the key and opens the page; it shares copies of the
person's SSH public keys only, never a private key. --container refuses to run outside a container.
"""
import argparse
import hmac
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent          # sparrows-openwrt/builder
KIT = HERE.parent                               # sparrows-openwrt
BUILD_SH = KIT / "build.sh"
PAGE = HERE / "builder.html"
TAO = KIT.parent / "tao" / "index.html"
ASKPASS = HERE / "askpass"

KEY = secrets.token_urlsafe(24)
PORT = 0                                        # set once the server listens
CONTAINER = False                               # --container: in the builder's container
HOST_DIR = ""                                   # there, the build folder as the person's computer names it
MAX_BODY = 64 * 1024
KEEP_LINES = 4000                               # the log keeps the last lines of a job

RE_VER = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(-rc[0-9]+)?$")
RE_ROLE = re.compile(r"^[a-z][a-z0-9+-]{0,40}$")
RE_TARGET = re.compile(r"^[a-z0-9_-]+/[a-z0-9_-]+$")
RE_PROFILE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.,-]{0,80}$")
RE_TX = re.compile(r"^(-|[0-9]|[12][0-9]|30)$")
RE_USES = re.compile(r"^uses=[a-z+-]+,[a-z+-]+,[a-z+-]+,[a-z+-]+$")
# A LoRa board: its use and the power at the board, as lora= in profiles.txt
RE_LORA = re.compile(r"^(village|flyway),([0-9]|1[0-9]|2[0-2])$")
RE_COUNTRY = re.compile(r"^[A-Za-z]{2}$")
RE_DEV = re.compile(r"^/dev/[A-Za-z0-9]+$")


def build_env(extra=None):
    """The environment of build.sh: this one, plus what lets the page follow it and answer sudo"""
    env = dict(os.environ)
    env.update({
        "TERM": "dumb",
        "SPARROWS_PROGRESS": "1",                # wget shows its progress bar without a terminal
        "SUDO_ASKPASS": str(ASKPASS),            # build.sh then runs sudo -A: the password comes from the page
        "SPARROWS_PAGE_URL": "http://127.0.0.1:%d" % PORT,
        "SPARROWS_PAGE_KEY": KEY,
    })
    for k in ("VER", "UI", "CHECK_SIG", "CHECK_RULES"):
        env.pop(k, None)                         # the page says these itself, or the defaults apply
    env.update(extra or {})
    return env


def api(args, stdin_text=None, timeout=60, extra=None):
    """build.sh api <args>: (ok, stdout, the refusal's code, the refusal's words)"""
    try:
        p = subprocess.run(["bash", str(BUILD_SH), "api"] + args, cwd=KIT, env=build_env(extra),
                           input=stdin_text if stdin_text is not None else "", capture_output=True,
                           text=True, timeout=timeout, start_new_session=True)
    except subprocess.TimeoutExpired:
        return False, "", "timeout", "build.sh took too long to answer"
    err = p.stderr.strip().splitlines()
    last = err[-1] if err else ""
    m = re.match(r"^([a-z-]+): (.*)$", last)
    code, words = (m.group(1), m.group(2)) if m else ("error", last)
    return p.returncode == 0, p.stdout, code, words


def state():
    """What the page shows: build.sh's answer to "api state", made into one JSON object"""
    ok, out, code, words = api(["state"])
    st = {"ok": ok, "error": None if ok else words, "lines": [], "images": [], "keys": {},
          "sshkeys": ssh_keys(), "job": JOB.summary() if JOB else None, "tao": TAO.is_file(),
          "container": CONTAINER, "hostdir": HOST_DIR}
    for row in out.splitlines():
        f = row.split("\t")
        k = f[0]
        if k in ("version", "openwrt", "country", "roles", "dir", "latest") and len(f) > 1:
            st[k] = f[1]
        elif k == "adminkeys":
            st["adminkeys"] = int(f[1] or 0)
        elif k == "key" and len(f) > 2:
            st["keys"][f[1]] = f[2]
        elif k == "approvers":
            st["approvers"] = f[1]
        elif k == "missing":
            st["missing"] = f[1].split() if len(f) > 1 else []
        elif k == "devname" and len(f) > 2:
            st.setdefault("devnames", {})[f[1]] = f[2]
        elif k == "gituser" and len(f) > 2:
            st["gituser"] = {"name": f[1], "email": f[2]}
        elif k == "line" and len(f) >= 11:
            ln = {"n": int(f[1]), "role": f[2], "target": f[3], "profile": f[4], "tx2": f[5], "tx5": f[6],
                  "ui": f[7] == "ui", "spec": "" if f[8] == "-" else f[8], "ok": f[9] == "ok"}
            if ln["ok"] and len(f) >= 13:
                ports, u2, u5, rns, nest, lora = (f[10].split("|") + [""] * 6)[:6]
                ln.update({"ports": ports, "u2": u2.split() if u2 != "off" else [],
                           "u5": u5.split() if u5 != "off" else [], "reticulum": rns == "1",
                           "nest": nest == "1", "lora": lora_of(lora), "needs": [] if f[11] == "-" else f[11].split(),
                           "home": f[12] == "1"})
            else:
                ln["why"] = f[10]
            st["lines"].append(ln)
        elif k == "image" and len(f) >= 4:
            st["images"].append({"name": f[1], "size": int(f[2] or 0), "sha256": "" if f[3] == "-" else f[3]})
    return st


def ssh_keys():
    """The admin's own SSH public keys in ~/.ssh, offered as "use this key": name, type, and whether the
    build tree has it already. Only .pub files are read"""
    have = set()
    for f in (KIT / "keys").glob("*.pub"):
        try:
            for line in f.read_text(errors="replace").splitlines():
                p = line.split()
                if len(p) >= 2:
                    have.add(p[1])
        except OSError:
            pass
    out = []
    # In the container: the copies of the person's public keys the launcher shares (SPARROWS_SSH_DIR)
    for f in sorted(Path(os.environ.get("SPARROWS_SSH_DIR") or Path.home() / ".ssh").glob("*.pub")):
        try:
            p = f.read_text(errors="replace").split()
        except OSError:
            continue
        if len(p) >= 2 and re.match(r"^(ssh-|ecdsa-|sk-)", p[0]):
            out.append({"file": f.name, "type": p[0], "added": p[1] in have})
    return out


class Job:
    """One build.sh run at a time, followed by the page: its log, and whether sudo waits for a password"""

    def __init__(self, kind, args, extra=None):
        self.id = secrets.token_hex(4)
        self.kind = kind
        self.lines = []                          # finished lines, the last KEEP_LINES of them
        self.dropped = 0                         # lines dropped from the start
        self.cur = ""                            # the line being written (a progress bar rewrites it)
        self.code = None
        self.started = time.time()
        self.ended = None
        self.ask = False                         # sudo waits for the password
        self.ask_wrong = False                   # ... after a refused one
        self.used_saved = False                  # the remembered password was given in this job
        self.lock = threading.Lock()
        self.proc = subprocess.Popen(["bash", str(BUILD_SH)] + args, cwd=KIT, env=build_env(extra),
                                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     start_new_session=True)  # no terminal: build.sh never waits for a key
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        buf = b""
        fd = self.proc.stdout.fileno()
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            buf += chunk
            # \n ends a line; \r (a progress bar) starts the same line again
            while True:
                i = min([x for x in (buf.find(b"\n"), buf.find(b"\r")) if x >= 0], default=-1)
                if i < 0:
                    break
                text, sep, buf = buf[:i].decode("utf-8", "replace"), buf[i:i + 1], buf[i + 1:]
                with self.lock:
                    if sep == b"\n":
                        self.lines.append(self.cur + text if not text and self.cur else text)
                        self.cur = ""
                        if len(self.lines) > KEEP_LINES:
                            cut = len(self.lines) - KEEP_LINES
                            del self.lines[:cut]
                            self.dropped += cut
                    elif text:
                        self.cur = text
            with self.lock:
                if buf:
                    self.cur = buf.decode("utf-8", "replace")
        code = self.proc.wait()
        with self.lock:
            if self.cur:
                self.lines.append(self.cur)
                self.cur = ""
            self.code = code
            self.ended = time.time()
            self.ask = False
        PASSWORD.job_ended()
        print("  [%s] %s: %s" % (time.strftime("%H:%M"), self.kind, "done" if code == 0 else "stopped (%d)" % code),
              flush=True)

    @property
    def running(self):
        return self.code is None

    def stop(self):
        if self.running:
            try:
                os.killpg(self.proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass

    def summary(self):
        with self.lock:
            return self.summary_nolock()

    def since(self, n):
        with self.lock:
            start = max(n - self.dropped, 0)
            s = self.summary_nolock()
            s.update({"from": self.dropped + start, "lines": self.lines[start:], "next": self.dropped + len(self.lines),
                      "cur": self.cur})
            if not self.running and self.kind == "sd-look":
                s["result"] = self._sd_result()
            return s

    def summary_nolock(self):
        return {"id": self.id, "kind": self.kind, "running": self.running, "code": self.code,
                "elapsed": int((self.ended or time.time()) - self.started), "ask": self.ask,
                "askWrong": self.ask_wrong}

    def _sd_result(self):
        table, home = [], None
        for ln in self.lines:
            if ln.startswith("table\t"):
                table.append(ln[6:])
            elif ln.startswith("home\t"):
                f = ln.split("\t")
                home = None if f[1] == "none" else {"start": int(f[1]), "size": int(f[2])}
        return {"table": table, "home": home}


class Password:
    """The sudo password, asked in the page when sudo needs it (askpass). Kept in memory only, for five
    minutes after its last use, so one card asks once; forgotten when this server stops. A sudo that
    asks a second time was refused the password: then it is forgotten and the page asks again"""

    def __init__(self):
        self.cond = threading.Condition()
        self.value = None
        self.until = 0
        self.answer = None
        self.waiting = False
        self.answered = set()                    # the sudo processes already given a password

    def ask(self, sudo_pid, timeout=300):
        job = JOB
        with self.cond:
            if sudo_pid in self.answered:        # the same sudo again: the password was refused
                self.value = None
                if job:
                    job.ask_wrong = True
            elif self.value and time.time() < self.until:
                self.answered.add(sudo_pid)
                self.until = time.time() + 300
                return self.value
            self.answer, self.waiting = None, True
            if job:
                job.ask = True
            self.cond.wait_for(lambda: self.answer is not None, timeout=timeout)
            self.waiting = False
            if job:
                job.ask = False
            pw, self.answer = self.answer, None
            if not pw or pw == "\0":            # cancelled, or no answer: sudo gets none and stops
                return ""
            self.value, self.until = pw, time.time() + 300
            self.answered.add(sudo_pid)
            return pw

    def give(self, pw):
        with self.cond:
            if not self.waiting:
                return False
            self.answer = pw if pw else "\0"     # "\0": cancelled
            self.cond.notify_all()
            return True

    def job_ended(self):
        with self.cond:
            if self.waiting:
                self.answer = "\0"
                self.cond.notify_all()


PASSWORD = Password()
JOB = None
JOB_LOCK = threading.Lock()


def start_job(kind, args, extra=None):
    global JOB
    with JOB_LOCK:
        if JOB and JOB.running:
            return None
        JOB = Job(kind, args, extra)
        print("  [%s] %s: %s" % (time.strftime("%H:%M"), kind, " ".join(a for a in args if not a.startswith("/"))),
              flush=True)
        return JOB


def busy():
    return JOB is not None and JOB.running


def ver_env(body):
    v = str(body.get("ver") or "")
    return {"VER": v} if RE_VER.match(v) else {}


class Handler(BaseHTTPRequestHandler):
    server_version = "sparrows-builder"
    sys_version = ""

    def log_message(self, fmt, *args):            # quiet: no request log (it could hold names of files)
        pass

    # ------------------------------------------------------------ checks

    def _host_ok(self):
        return self.headers.get("Host", "") in ("127.0.0.1:%d" % PORT, "localhost:%d" % PORT)

    def _origin_ok(self):
        o = self.headers.get("Origin")
        return o is None or o in ("http://127.0.0.1:%d" % PORT, "http://localhost:%d" % PORT)

    def _key_ok(self):
        return hmac.compare_digest(self.headers.get("X-Sparrows-Key", ""), KEY)

    def _send(self, code, body, ctype="application/json; charset=utf-8", extra=None):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Frame-Options", "DENY")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def _page(self, path):
        csp = ("default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; "
               "connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
        try:
            data = path.read_bytes()
        except OSError:
            return self._send(404, b"Not found", "text/plain; charset=utf-8")
        self._send(200, data, "text/html; charset=utf-8", {"Content-Security-Policy": csp})

    # ------------------------------------------------------------ GET

    def do_GET(self):
        if not self._host_ok():
            return self._send(403, b"Forbidden", "text/plain")
        path = self.path.split("?", 1)[0]
        if path == "/":
            return self._page(PAGE)
        if path in ("/tao", "/tao/"):
            return self._page(TAO)
        if not path.startswith("/api/"):
            return self._send(404, b"Not found", "text/plain")
        if not self._key_ok():
            return self._send(403, {"error": "key"})
        if path == "/api/state":
            return self._send(200, state())
        if path == "/api/job":
            m = re.search(r"[?&]from=([0-9]+)", self.path)
            return self._send(200, {"job": JOB.since(int(m.group(1)) if m else 0) if JOB else None})
        return self._send(404, {"error": "unknown"})

    # ------------------------------------------------------------ POST

    def do_POST(self):
        if not (self._host_ok() and self._origin_ok() and self._key_ok()):
            return self._send(403, {"error": "key"})
        n = int(self.headers.get("Content-Length") or 0)
        if n > MAX_BODY or not self.headers.get("Content-Type", "").startswith("application/json"):
            return self._send(400, {"error": "body"})
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
            assert isinstance(body, dict)
        except Exception:
            return self._send(400, {"error": "body"})
        path = self.path.split("?", 1)[0]
        name = "post_" + path[len("/api/"):].replace("-", "_") if path.startswith("/api/") else ""
        fn = getattr(self, name, None)
        if not fn:
            return self._send(404, {"error": "unknown"})
        changes = name not in ("post_askpass", "post_password", "post_stop", "post_check", "post_find",
                               "post_roles", "post_approvers", "post_open", "post_sd_images", "post_sd_disks")
        if changes and busy():
            return self._send(409, {"error": "busy"})
        return fn(body)

    def _answer(self, ok, out, code, words, **more):
        r = {"ok": ok, "out": out.strip(), "code": None if ok else code, "error": None if ok else words}
        r.update(more)
        self._send(200, r)

    # The admin's SSH key: one of ~/.ssh/*.pub by name, or pasted
    def post_admin_key(self, b):
        text = b.get("text")
        f = str(b.get("file") or "")
        if f:
            if not re.match(r"^[A-Za-z0-9_.@-]+\.pub$", f):
                return self._answer(False, "", "not-a-key", "not a .pub file")
            try:
                text = (Path(os.environ.get("SPARROWS_SSH_DIR") or Path.home() / ".ssh") / f).read_text(errors="replace")
            except OSError:
                return self._answer(False, "", "not-a-key", "cannot read ~/.ssh/" + f)
        text = str(text or "").strip().splitlines()[0] if str(text or "").strip() else ""
        self._answer(*api(["add-admin-key"], text + "\n"))

    def post_country(self, b):
        c = str(b.get("country") or "")
        if not RE_COUNTRY.match(c):
            return self._answer(False, "", "country", "two letters")
        self._answer(*api(["set-country", c]))

    def post_radio_key(self, b):
        which, how = b.get("which"), b.get("how")
        if which not in ("flyway", "hedge", "lora") or how not in ("random", "given"):
            return self._answer(False, "", "set-key", "flyway, hedge or lora, random or given")
        args = ["set-key", which, how] + (["replace"] if b.get("replace") is True else [])
        self._answer(*api(args, str(b.get("value") or "") + "\n" if how == "given" else ""))

    # A new SSH key for the admin, in ~/.ssh, its public half put in the images. The passphrase goes to
    # build.sh on stdin, and from there to ssh-keygen on its stdin
    def post_ssh_key_new(self, b):
        pw = b.get("passphrase")
        if not isinstance(pw, str) or not 10 <= len(pw) <= 512 or any(ord(c) < 32 or ord(c) == 127 for c in pw):
            return self._answer(False, "", "passphrase", "at least 10 characters, one line")
        ok, out, code, words = api(["make-ssh-key"], pw + "\n")
        r = {"ok": ok, "code": None if ok else code, "error": None if ok else words}
        for row in out.splitlines():
            f = row.split("\t")
            if len(f) == 2 and f[0] in ("made", "added"):
                r[f[0]] = home_short(f[1]) if f[0] == "made" else f[1]
        self._send(200, r)

    # The approvers: the list, with where each key comes from, and this computer's own key
    def post_approvers(self, b):
        ok, out, code, words = api(["approvers"], timeout=60)
        r = {"ok": ok, "list": [], "error": None if ok else words}
        for row in out.splitlines():
            f = row.split("\t")
            if f[0] in ("file", "mine", "minepq", "tool", "rns", "exists") and len(f) > 1:
                r[f[0]] = f[1]
            elif f[0] == "appr" and len(f) >= 5:
                r["list"].append({"key": f[1], "note": f[2], "mine": f[3] == "1", "ok": f[4] == "ok",
                                  "pq": len(f) > 5 and f[5] == "1"})
        r["exists"] = r.get("exists") == "1"
        r["minepq"] = r.get("minepq") == "1"
        r["identity"] = home_short(str(Path.home() / ".sparrows-approver" / "identity"))
        self._send(200, r)

    def post_approver_add(self, b):
        # An approver line: 128 hex, then maybe pq1: and 1664 base64 characters (about 1800 in all)
        key = re.sub(r"\s", "", str(b.get("key") or ""))[:2000]
        note = re.sub(r"[\x00-\x1f\x7f]", " ", str(b.get("note") or ""))[:60]
        self._answer(*api(["add-approver"], key + "\n" + note + "\n"))

    def post_approver_remove(self, b):
        key = str(b.get("key") or "")
        if not re.match(r"^[0-9a-fA-F]{1,128}$", key):
            return self._answer(False, "", "not-a-key", "not a key")
        self._answer(*api(["remove-approver", key]))

    def post_approvers_none(self, b):
        self._answer(*api(["no-approvers"]))

    def post_approver_make(self, b):
        self._answer(*api(["make-approver"] + (["new"] if b.get("new") is True else []), timeout=120))

    def post_check(self, b):
        args = line_args(b)
        if args is None:                         # a name or a power the page can say in its words
            return self._send(200, {"ok": False, "form": True})
        ok, out, code, words = api(["check"] + args)
        f = out.splitlines()
        first = f[0].split("\t") if f else ["bad", words]
        r = {"ok": ok and first[0] == "ok", "exists": "exists" in f[1:]}
        if r["ok"]:
            ports, u2, u5, rns, nest, lora = (first[1].split("|") + [""] * 6)[:6]
            r.update({"ports": ports, "u2": [] if u2 == "off" else u2.split(), "u5": [] if u5 == "off" else u5.split(),
                      "reticulum": rns == "1", "nest": nest == "1", "lora": lora_of(lora)})
        else:
            r["why"] = first[1] if len(first) > 1 else words
        self._send(200, r)

    def post_find(self, b):
        words = re.sub(r"[^A-Za-z0-9 ._+-]", " ", str(b.get("words") or "")).strip()[:60]
        if not words:
            return self._send(200, {"ok": True, "found": []})
        ok, out, code, err = api(["find"] + words.split(), timeout=180, extra=ver_env(b))
        found, nolist = [], False
        for row in out.splitlines():
            f = row.split("\t")
            if f[0] == "nolist":
                nolist = True
            elif f[0] in ("known", "openwrt") and len(f) >= 4:
                found.append({"known": f[0] == "known", "target": f[1], "profile": f[2], "name": f[3],
                              "see": f[4] if len(f) > 4 and f[4] != "-" else ""})
        self._send(200, {"ok": ok, "found": found[:80], "more": len(found) > 80, "nolist": nolist,
                         "code": None if ok else code, "error": None if ok else err})

    # What a device can be: each role, with its powers and what each port and radio does, or why not
    def post_roles(self, b):
        target, profile = str(b.get("target") or ""), str(b.get("profile") or "")
        if not (RE_TARGET.match(target) and RE_PROFILE.match(profile)):
            return self._send(200, {"ok": False, "error": "device"})
        ok, out, code, words = api(["roles", target, profile])
        r = {"ok": ok, "roles": [], "error": None if ok else words}
        for row in out.splitlines():
            f = row.split("\t")
            if f[0] == "device" and len(f) >= 4:
                r.update({"tx2": f[1], "tx5": f[2], "ui": f[3] == "ui",
                          "canl": [] if len(f) < 5 or f[4] == "-" else f[4].split()})
            elif f[0] == "role" and len(f) >= 9 and f[2] == "ok":
                ports, u2, u5, rns, nest = (f[5].split("|") + [""] * 5)[:5]
                r["roles"].append({"role": f[1], "ok": True, "tx2": f[3], "tx5": f[4], "ports": ports,
                                   "u2": [] if u2 == "off" else u2.split(), "u5": [] if u5 == "off" else u5.split(),
                                   "reticulum": rns == "1", "nest": nest == "1",
                                   "needs": [] if f[6] == "-" else f[6].split(), "home": f[7] == "1",
                                   "n": None if f[8] == "-" else int(f[8]),
                                   "lora": None if len(f) < 10 or f[9] == "-" else f[9]})
            elif f[0] == "role" and len(f) >= 5 and f[2] == "bad":
                r["roles"].append({"role": f[1], "ok": False, "code": f[3], "why": f[4]})
        self._send(200, r)

    # The radio power of a line of profiles.txt
    def post_set_power(self, b):
        role, profile = str(b.get("role") or ""), str(b.get("profile") or "")
        tx2, tx5 = str(b.get("tx2") or ""), str(b.get("tx5") or "")
        lora = str(b.get("lora") or "")          # empty: as it is; "-": no LoRa board; else village,17
        if not (RE_ROLE.match(role) and RE_PROFILE.match(profile) and RE_TX.match(tx2) and RE_TX.match(tx5)) \
                or (lora and lora != "-" and not RE_LORA.match(lora)):
            return self._answer(False, "", "form", "not a power")
        self._answer(*api(["set-power", role, profile, tx2, tx5] + ([lora] if lora else [])))

    def post_add(self, b):
        args = line_args(b)
        if args is None:
            return self._send(200, {"ok": False, "error": "not a device line"})
        j = start_job("add", ["api", "add"] + args, ver_env(b))
        self._send(200, {"ok": j is not None, "job": j.id if j else None})

    def post_build(self, b):
        # The lines, by number, each with its role and profile as the page saw them: if profiles.txt
        # changed since, the numbers may point elsewhere, so nothing is built
        want = b.get("lines")
        if not isinstance(want, list) or not want or len(want) > 200:
            return self._send(200, {"ok": False, "error": "lines"})
        now = {ln["n"]: ln for ln in state()["lines"]}
        nums = []
        for w in want:
            if not isinstance(w, dict):
                return self._send(200, {"ok": False, "error": "lines"})
            ln = now.get(w.get("n"))
            if not ln or ln["role"] != w.get("role") or ln["profile"] != w.get("profile"):
                return self._send(200, {"ok": False, "error": "changed"})
            nums.append(str(ln["n"]))
        extra = ver_env(b)
        extra["UI"] = "1" if b.get("web") is True else "0"
        extra["CHECK_SIG"] = "0" if b.get("skipSig") is True else "1"
        extra["CHECK_RULES"] = "0" if b.get("skipRules") is True else "1"
        j = start_job("build", nums, extra)
        self._send(200, {"ok": j is not None, "job": j.id if j else None})

    def post_sd_images(self, b):
        ok, out, code, words = api(["sd-images"])
        imgs = [{"path": p, "name": os.path.basename(p), "size": file_size(p)} for p in out.splitlines() if p]
        self._send(200, {"ok": ok, "images": imgs})

    def post_sd_disks(self, b):
        ok, out, code, words = api(["sd-disks"])
        disks = []
        for row in out.splitlines():
            f = row.split("\t")
            if len(f) == 3:
                disks.append({"dev": f[0], "size": f[1], "model": f[2]})
        self._send(200, {"ok": ok, "disks": disks, "error": None if ok else words})

    def post_sd_look(self, b):
        dev = str(b.get("dev") or "")
        if not RE_DEV.match(dev):
            return self._send(200, {"ok": False, "error": "dev"})
        j = start_job("sd-look", ["api", "sd-look", dev])
        self._send(200, {"ok": j is not None, "job": j.id if j else None})

    def post_sd_write(self, b):
        dev, img, mode, typed = (str(b.get(k) or "") for k in ("dev", "image", "mode", "typed"))
        if not RE_DEV.match(dev) or mode not in ("keep", "erase", "new") or not img.startswith("/") \
                or not re.match(r"^[A-Za-z0-9]{1,32}$", typed):
            return self._send(200, {"ok": False, "error": "args"})
        j = start_job("sd-write", ["api", "sd-write", img, dev, mode, typed])
        self._send(200, {"ok": j is not None, "job": j.id if j else None})

    def post_stop(self, b):
        if JOB:
            JOB.stop()
        self._send(200, {"ok": True})

    # sudo's helper asks here, and waits for the page's answer (askpass)
    def post_askpass(self, b):
        pid = b.get("sudo")
        pw = PASSWORD.ask(pid if isinstance(pid, int) else 0)
        if not pw:
            return self._send(403, b"", "text/plain")
        self._send(200, pw.encode(), "text/plain; charset=utf-8")

    def post_password(self, b):
        pw = b.get("password")
        ok = PASSWORD.give(pw if isinstance(pw, str) and 0 < len(pw) <= 512 and "\n" not in pw else "")
        self._send(200, {"ok": ok})

    # Open a folder of the build tree in the file manager: the images, or the secrets (to back them up)
    def post_open(self, b):
        where = {"images": KIT / "build" / "images" / "latest", "secrets": KIT / "secrets", "keys": KIT / "keys"}
        p = where.get(b.get("which"))
        if CONTAINER or not p or not p.is_dir():          # in the container: the page shows the path instead
            return self._send(200, {"ok": False})
        try:
            subprocess.Popen(["xdg-open", str(p.resolve())], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
            ok = True
        except OSError:
            ok = False
        self._send(200, {"ok": ok, "path": str(p)})

    def post_quit(self, b):
        self._send(200, {"ok": True})
        threading.Thread(target=self.server.shutdown, daemon=True).start()


def line_args(b):
    """A device line from the page, checked for its form: role target profile tx2 tx5 ui [uses=...] [lora=...]"""
    role, target, profile = (str(b.get(k) or "") for k in ("role", "target", "profile"))
    tx2, tx5 = str(b.get("tx2") or ""), str(b.get("tx5") or "")
    spec, lora = str(b.get("spec") or ""), str(b.get("lora") or "")
    if not (RE_ROLE.match(role) and RE_TARGET.match(target) and RE_PROFILE.match(profile)
            and RE_TX.match(tx2) and RE_TX.match(tx5)) or (spec and not RE_USES.match(spec)) \
            or (lora and not RE_LORA.match(lora)):
        return None
    return [role, target, profile, tx2, tx5, "ui" if b.get("ui") is True else "-"] + ([spec] if spec else []) \
        + (["lora=" + lora] if lora else [])


def lora_of(field):
    """The LoRa use of a line, from the 6th part of build.sh's uses: off, or village,17"""
    if not field or field == "off" or "," not in field:
        return None
    use, tx = field.split(",", 1)
    return {"use": use, "tx": tx}


def home_short(p):
    """A path in the home folder, as ~/... (what the person knows it as)"""
    h = str(Path.home())
    return "~" + p[len(h):] if p == h or p.startswith(h + "/") else p


def file_size(p):
    try:
        return os.path.getsize(p)
    except OSError:
        return 0


def stop_signal(signum, frame):
    raise KeyboardInterrupt


def in_container():
    """A container engine's own marks: Docker writes /.dockerenv, Podman /run/.containerenv"""
    return os.environ.get("SPARROWS_CONTAINER") == "1" and (os.path.exists("/.dockerenv")
                                                             or os.path.exists("/run/.containerenv"))


def main():
    global PORT, KEY, CONTAINER, HOST_DIR
    ap = argparse.ArgumentParser(description="The Sparrows builder page, on this laptop only (127.0.0.1)")
    ap.add_argument("--port", type=int, default=0,
                    help="a port of your choice (default: 8471, or any free one when it is taken)")
    ap.add_argument("--no-browser", action="store_true", help="only print the address")
    ap.add_argument("--container", action="store_true",
                    help="in the builder's container only (the launchers use it): listen inside the container")
    a = ap.parse_args()
    if not BUILD_SH.is_file() or not PAGE.is_file():
        sys.exit("build.sh or builder.html is missing next to this file")
    try:
        if not os.access(ASKPASS, os.X_OK):
            os.chmod(ASKPASS, 0o755)               # a copy that lost its modes (not from git)
    except OSError:
        pass
    if a.container:
        # Listening on every address of the container is safe only inside one: there the launcher
        # publishes the port on the computer's 127.0.0.1. Anywhere else it would open the page to the
        # whole network, so it refuses
        if not in_container():
            sys.exit("--container is for the builder's container only. On Linux: ./build.sh")
        CONTAINER = True
        k = os.environ.get("SPARROWS_PAGE_KEY", "")
        if re.match(r"^[A-Za-z0-9_-]{32,128}$", k):
            KEY = k                                  # made by the launcher, which opens the page with it
        HOST_DIR = os.environ.get("SPARROWS_HOST_DIR", "")[:400]
        srv = ThreadingHTTPServer(("0.0.0.0", 8471), Handler)
    else:
        # The same port each time when it is free, so the page keeps its language from one day to the next
        try:
            srv = ThreadingHTTPServer(("127.0.0.1", a.port or 8471), Handler)
        except OSError:
            if a.port:
                sys.exit("Port %d is taken: choose another one with --port" % a.port)
            srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    srv.daemon_threads = True
    PORT = srv.server_address[1]
    url = "http://127.0.0.1:%d/#%s" % (PORT, KEY)
    print("Sparrows builder page:  " + url)
    print("  EN  It opens in your browser; if not, open this address. Keep this window open: Ctrl+C here closes the page.")
    print("  FR  Elle s'ouvre dans le navigateur ; sinon, ouvrez cette adresse. Gardez cette fenêtre ouverte : Ctrl+C ici ferme la page.")
    print("  ES  Se abre en el navegador; si no, abra esta dirección. Deje esta ventana abierta: Ctrl+C aquí cierra la página.")
    if os.geteuid() == 0 and not CONTAINER:
        print("  Running as root: better as your own user (the build needs no root; the SD card asks for sudo).")
    sys.stdout.flush()
    if not a.no_browser and not CONTAINER:
        threading.Timer(0.5, lambda: webbrowser.open(url)).start()
    # A stop from the container engine (SIGTERM) closes it as Ctrl+C does. As the container's first
    # process it would otherwise be ignored, and the engine would kill it ten seconds later
    signal.signal(signal.SIGTERM, stop_signal)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        if JOB and JOB.running:
            print("Stopping the job that was running (%s)." % JOB.kind)
            if JOB.kind == "sd-write":
                print("The card was being written: write it again before using it.")
            JOB.stop()
        srv.server_close()
        print("Builder page closed.")


if __name__ == "__main__":
    main()
