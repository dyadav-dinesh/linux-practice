#!/usr/bin/env python3
"""lp - Linux Practice.

Checks your answers against salted, one-way hashes of the expected result,
so the repo never contains the answers themselves.

Run ./lp help for usage.
"""
import base64
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zlib

ROOT = os.path.dirname(os.path.realpath(__file__))
DATA_FILE = os.path.join(ROOT, ".lp", "checks.dat")
PROGRESS_FILE = os.path.join(ROOT, ".lp", "progress.json")
SANDBOX = os.path.join(ROOT, "sandbox")
QUESTIONS = os.path.join(ROOT, "questions")
ANSWERS = os.path.join(ROOT, "answers")
LEVELS = ["basic", "intermediate", "advanced", "expert"]
HINT_LEVELS = {"intermediate", "advanced", "expert"}   # no hints for basic
TIMEOUT = 20

# ------------------------------------------------------------------ output
USE_COLOR = sys.stdout.isatty() and "NO_COLOR" not in os.environ


def _c(code):
    return lambda t: f"\033[{code}m{t}\033[0m" if USE_COLOR else str(t)


green, red, yellow, cyan, dim, bold = _c("32"), _c("31"), _c("33"), _c("36"), _c("2"), _c("1")
OK, BAD, NEW, HINT = green("✔"), red("✘"), dim("·"), yellow("💡")


def die(msg, code=1):
    print(red(msg), file=sys.stderr)
    sys.exit(code)


# ------------------------------------------------------------------ data
def load_data():
    try:
        with open(DATA_FILE, "rb") as f:
            return json.loads(zlib.decompress(base64.b64decode(f.read())))
    except FileNotFoundError:
        die("Missing .lp/checks.dat - is this the linux-practice repo?")


def load_progress():
    try:
        with open(PROGRESS_FILE) as f:
            p = json.load(f)
    except (FileNotFoundError, ValueError):
        p = {}
    p.setdefault("status", {})
    p.setdefault("solved_at", {})
    p.setdefault("attempts", {})
    p.setdefault("hints", [])
    return p


def save_progress(p):
    os.makedirs(os.path.dirname(PROGRESS_FILE), exist_ok=True)
    tmp = PROGRESS_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(p, f, indent=2, sort_keys=True)
    os.replace(tmp, PROGRESS_FILE)


def questions(data):
    return data["questions"]


def find_q(data, qid):
    qid = qid.lower()
    for q in questions(data):
        if q["id"] == qid:
            return q
    die(f"No question '{qid}'. Run ./lp list to see them all.")


def answer_path(qid):
    return os.path.join(ANSWERS, qid + ".sh")


def question_path(q):
    return os.path.join(QUESTIONS, q["level"], q["id"] + ".md")


def has_answer(qid):
    try:
        with open(answer_path(qid), errors="replace") as f:
            for line in f:
                s = line.strip()
                if s and not s.startswith("#"):
                    return True
    except FileNotFoundError:
        pass
    return False


# ------------------------------------------------------------------ sandbox
def env():
    e = dict(os.environ)
    e.update(LC_ALL="C", LANG="C", TZ="UTC")
    e.pop("CDPATH", None)
    return e


def tree_hash(path):
    h = hashlib.sha256()
    for dirpath, dirnames, filenames in os.walk(path):
        dirnames.sort()
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, path)
            h.update(rel.encode("utf-8", "surrogateescape") + b"\0")
            with open(full, "rb") as f:
                h.update(hashlib.sha256(f.read()).digest())
    return h.hexdigest()


def sandbox_ok(data, warn=True):
    ok = os.path.isdir(SANDBOX) and tree_hash(SANDBOX) == data["sandbox_hash"]
    if not ok and warn:
        print(yellow("⚠  sandbox/ has been changed (files edited, added or removed)."))
        print(yellow("   Checks use a copy of sandbox/, so results may be wrong. Fix it with: ./lp restore\n"))
    return ok


def prepare(data, q=None):
    tmp = tempfile.mkdtemp(prefix="lp-")
    sb = os.path.join(tmp, "sandbox")
    shutil.copytree(SANDBOX, sb, symlinks=True)
    for script in (data["setup"], (q or {}).get("setup")):
        if script:
            r = subprocess.run(["bash", "-c", script], cwd=sb, env=env(),
                               stdin=subprocess.DEVNULL, capture_output=True)
            if r.returncode != 0:
                cleanup(tmp)
                raise RuntimeError("Sandbox setup failed:\n" + r.stderr.decode(errors="replace"))
    return tmp, sb


def cleanup(tmp):
    subprocess.run(["chmod", "-R", "u+rwX", tmp], stderr=subprocess.DEVNULL)
    shutil.rmtree(tmp, ignore_errors=True)


def _run(cmd, cwd, stdin_text=None):
    kw = {"input": stdin_text.encode()} if stdin_text is not None else {}
    p = subprocess.Popen(cmd, cwd=cwd, env=env(), start_new_session=True,
                         stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        out, err = p.communicate(timeout=TIMEOUT, **kw)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        out, err = p.communicate()
        err += f"\n(stopped: took longer than {TIMEOUT}s)".encode()
        rc = -9
    dec = lambda b: b.decode("utf-8", "surrogateescape")
    return dec(out), dec(err), rc


def execute(data, q, script):
    """Run `script` for question q in a fresh sandbox copy. Returns (runs, probe_output)."""
    tmp, sb = prepare(data, q)
    try:
        results = []
        for run in q.get("runs") or [{}]:
            args = run.get("args", [])
            out, err, rc = _run(["bash", script] + args, sb, run.get("stdin"))
            results.append({"args": args, "stdin": run.get("stdin"), "out": out, "err": err, "rc": rc})
        probe = None
        if q.get("probe"):
            probe, _, _ = _run(["bash", "-c", q["probe"]], sb)
        return results, probe
    finally:
        cleanup(tmp)


def normalize(text, mode="exact"):
    lines = []
    for ln in text.split("\n"):
        ln = re.sub(r"[ \t\r\v\f]+", " ", ln).strip()
        if ln.startswith("./"):
            ln = ln[2:]
        lines.append(ln)
    while lines and lines[-1] == "":
        lines.pop()
    while lines and lines[0] == "":
        lines.pop(0)
    if mode == "sorted":
        lines.sort()
    return "\n".join(lines)


def fingerprint(q, results, probe):
    parts = []
    for r in results:
        piece = normalize(r["out"], q.get("mode", "exact")) if q.get("stdout", True) else ""
        if q.get("rc"):
            piece += f"\n[rc={r['rc']}]"
        parts.append(piece)
    if probe is not None:
        parts.append(normalize(probe, q.get("probe_mode", "exact")))
    return "\x1e".join(parts)


def digest(data, q, fp):
    return hashlib.pbkdf2_hmac("sha256", fp.encode("utf-8", "surrogateescape"),
                               bytes.fromhex(q["salt"]), data["iter"]).hex()


def check_one(data, q):
    """Run and judge the saved answer for q. Returns (ok, results)."""
    results, probe = execute(data, q, answer_path(q["id"]))
    return digest(data, q, fingerprint(q, results, probe)) == q["hash"], results


def record_result(prog, qid, ok):
    prog["attempts"][qid] = prog["attempts"].get(qid, 0) + 1
    prog["status"][qid] = "pass" if ok else "fail"
    if ok:
        prog["solved_at"].setdefault(qid, time.strftime("%Y-%m-%d %H:%M"))


# ------------------------------------------------------------------ commands
def cmd_list(data, args):
    prog = load_progress()
    want = args[0].lower() if args else None
    for level in LEVELS:
        if want and want != level:
            continue
        qs = [q for q in questions(data) if q["level"] == level]
        done = sum(1 for q in qs if prog["status"].get(q["id"]) == "pass")
        tag = "  (hints available)" if level in HINT_LEVELS else ""
        print(bold(f"\n{level.upper()}  {done}/{len(qs)}") + dim(tag))
        for q in qs:
            st = prog["status"].get(q["id"])
            mark = OK if st == "pass" else BAD if st == "fail" else NEW
            hint = " " + HINT if q["id"] in prog["hints"] else ""
            print(f"  {mark} {cyan(q['id'])}  {q['title']}{hint}")
    print(dim(f"\n{OK} solved  {BAD} not yet right  {NEW} not tried  {HINT} hint used"))
    print(dim("Start with:  ./lp show b01     or use the app:  ./lp gui"))


def cmd_show(data, args):
    if not args:
        die("Usage: ./lp show ID")
    q = find_q(data, args[0])
    with open(question_path(q)) as f:
        print(f.read().rstrip())
    rel = os.path.relpath(answer_path(q["id"]), os.getcwd())
    print(dim(f"\n----\nWrite your answer in: {rel}"))
    print(dim(f"Then run:  ./lp check {q['id']}     (./lp run {q['id']} shows what your answer prints)"))
    if q["level"] in HINT_LEVELS:
        print(dim(f"Stuck?     ./lp hint {q['id']}"))


def _resolve_targets(data, args):
    if not args or args[0].lower() == "all":
        return [q for q in questions(data)], True
    a = args[0].lower()
    if a in LEVELS:
        return [q for q in questions(data) if q["level"] == a], True
    return [find_q(data, a)], False


def cmd_check(data, args):
    targets, many = _resolve_targets(data, args)
    sandbox_ok(data)
    prog = load_progress()
    passed = tried = 0
    for q in targets:
        qid = q["id"]
        if not has_answer(qid):
            if not many:
                print(f"{NEW} {qid}: no answer yet - write your command in answers/{qid}.sh")
            continue
        tried += 1
        ok, results = check_one(data, q)
        record_result(prog, qid, ok)
        if ok:
            passed += 1
            print(f"{OK} {cyan(qid)}  {green('Correct!')}  {dim(q['title'])}")
        else:
            print(f"{BAD} {cyan(qid)}  {red('Not quite.')}  {dim(q['title'])}")
            errs = [r["err"].strip() for r in results if r["err"].strip() and not q.get("rc")]
            if errs and not many:
                print(dim("   Your answer wrote this to stderr:"))
                for line in errs[0].splitlines()[:6]:
                    print(dim("   | " + line))
            if not many:
                print(dim(f"   See exactly what your answer printed: ./lp run {qid}"))
    save_progress(prog)
    if many:
        total = len(targets)
        print(bold(f"\n{passed}/{tried} attempted answers correct") + dim(f"  ({total} questions in scope)"))


def cmd_run(data, args):
    if not args:
        die("Usage: ./lp run ID")
    q = find_q(data, args[0])
    if not has_answer(q["id"]):
        die(f"answers/{q['id']}.sh has no commands yet.")
    sandbox_ok(data)
    results, probe = execute(data, q, answer_path(q["id"]))
    for r in results:
        argv = " ".join(_shq(a) for a in r["args"])
        print(bold(f"$ bash answers/{q['id']}.sh {argv}".rstrip()))
        if r["stdin"] is not None:
            print(dim("  (stdin:)"))
            for line in r["stdin"].splitlines():
                print(dim("  < " + line))
        print(r["out"], end="" if r["out"].endswith("\n") or not r["out"] else "\n")
        for line in r["err"].splitlines():
            print(yellow("stderr| ") + line)
        print(dim(f"[exit code {r['rc']}]\n"))
    if probe is not None:
        print(bold("What the checker inspects after your answer ran:"))
        print(probe, end="" if probe.endswith("\n") else "\n")
    print(dim(f"Ready?  ./lp check {q['id']}"))


def _shq(s):
    return s if re.fullmatch(r"[\w@%+=:,./-]+", s) else "'" + s.replace("'", "'\\''") + "'"


def cmd_hint(data, args):
    if not args:
        die("Usage: ./lp hint ID")
    yes = "-y" in args or "--yes" in args
    q = find_q(data, [a for a in args if not a.startswith("-")][0])
    if q["level"] not in HINT_LEVELS:
        print(yellow("Hints unlock from the Intermediate level."))
        print("Basic questions have no hints - read the question again and try it in ./lp shell " + q["id"])
        return
    prog = load_progress()
    if q["id"] not in prog["hints"] and not yes and sys.stdin.isatty():
        a = input(f"Show the hint for {q['id']}? It's noted in your progress. [y/N] ").strip().lower()
        if a not in ("y", "yes"):
            return
    if q["id"] not in prog["hints"]:
        prog["hints"].append(q["id"])
        save_progress(prog)
    print(f"{HINT} {bold(q['id'])}: {q['hint']}")


def cmd_shell(data, args):
    q = find_q(data, args[0]) if args else None
    sandbox_ok(data)
    tmp, sb = prepare(data, q)
    rc = os.path.join(tmp, "rc")
    with open(rc, "w") as f:
        f.write('[ -f ~/.bashrc ] && . ~/.bashrc\n'
                'export LC_ALL=C LANG=C TZ=UTC\n'
                'PS1="\\[\\e[36m\\][lp-sandbox]\\[\\e[0m\\] \\w \\$ "\n')
    label = f" for {q['id']}" if q else ""
    print(cyan(f"Practice shell{label}: a throw-away copy of sandbox/ (LC_ALL=C, TZ=UTC)."))
    print(dim("Anything you change here is deleted when you type 'exit'.\n"))
    try:
        subprocess.run(["bash", "--rcfile", rc, "-i"], cwd=sb, env=env())
    finally:
        cleanup(tmp)
    print(dim("Sandbox copy removed."))


def cmd_progress(data, args):
    prog = load_progress()
    allq = questions(data)
    total_done = 0
    print()
    for level in LEVELS:
        qs = [q for q in allq if q["level"] == level]
        done = sum(1 for q in qs if prog["status"].get(q["id"]) == "pass")
        total_done += done
        width = 24
        fill = round(width * done / len(qs)) if qs else 0
        bar = green("█" * fill) + dim("░" * (width - fill))
        print(f"  {level.capitalize():<13} {bar} {done:>2}/{len(qs)}")
    print(bold(f"\n  Total: {total_done}/{len(allq)} solved") +
          dim(f"   hints used: {len(prog['hints'])}"))
    nxt = next((q for q in allq if prog["status"].get(q["id"]) != "pass"), None)
    if nxt:
        print(dim(f"  Next up: ./lp show {nxt['id']}  ({nxt['title']})\n"))
    else:
        print(green("  Everything solved. Impressive!\n"))


def cmd_next(data, args):
    prog = load_progress()
    nxt = next((q for q in questions(data) if prog["status"].get(q["id"]) != "pass"), None)
    if not nxt:
        print(green("All questions solved!"))
        return
    cmd_show(data, [nxt["id"]])


def cmd_restore(data, args):
    if sandbox_ok(data, warn=False):
        print(green("sandbox/ is already in its original state."))
        return
    if not shutil.which("git") or not os.path.isdir(os.path.join(ROOT, ".git")):
        die("Can't restore automatically (no git checkout). Re-download sandbox/ from the repo.")
    subprocess.run(["git", "-C", ROOT, "checkout", "--", "sandbox"], check=False)
    subprocess.run(["git", "-C", ROOT, "clean", "-fdq", "--", "sandbox"], check=False)
    if sandbox_ok(data, warn=False):
        print(green("sandbox/ restored."))
    else:
        die("sandbox/ still differs from the original. Check 'git status sandbox'.")


def cmd_reset(data, args):
    if sys.stdin.isatty():
        a = input("Clear all progress (solved marks and hint history)? Your answers stay. [y/N] ")
        if a.strip().lower() not in ("y", "yes"):
            return
    if os.path.exists(PROGRESS_FILE):
        os.remove(PROGRESS_FILE)
    print("Progress cleared.")



# ------------------------------------------------------------------ gui
MAX_OUT = 200_000


def _clip(text):
    return text if len(text) <= MAX_OUT else text[:MAX_OUT] + f"\n... (output cut at {MAX_OUT} characters)"


def cmd_gui(data, args):
    """Serve a small web app on localhost. Every API call needs the random access key."""
    import http.server
    import secrets
    import threading
    import urllib.parse
    import webbrowser

    host, port = "127.0.0.1", 8765
    it = iter(args)
    for a in it:
        if a == "--port":
            port = int(next(it, port))
        elif a == "--host":
            host = next(it, host)
        elif a in ("--no-browser",):
            pass
        else:
            die(f"Unknown option {a}. Usage: ./lp gui [--port N] [--host ADDR] [--no-browser]")
    page_file = os.path.join(ROOT, ".lp", "gui.html")
    if not os.path.exists(page_file):
        die("Missing .lp/gui.html")
    token = secrets.token_urlsafe(18)
    loopback = host in ("127.0.0.1", "localhost", "::1")
    lock = threading.Lock()
    scratch = {}                                   # question id -> (tmp, sandbox) for the try-console
    by_id = {q["id"]: q for q in questions(data)}

    def q_or_none(qid):
        return by_id.get(str(qid or "").lower())

    def state():
        prog = load_progress()
        qs = [{"id": q["id"], "level": q["level"], "title": q["title"],
               "status": prog["status"].get(q["id"], "new"),
               "hint_used": q["id"] in prog["hints"]} for q in questions(data)]
        return {"questions": qs, "levels": LEVELS, "hint_levels": sorted(HINT_LEVELS),
                "sandbox_ok": sandbox_ok(data, warn=False)}

    def question(qid):
        q = q_or_none(qid)
        if not q:
            return 404, {"error": f"No question {qid}"}
        with open(question_path(q)) as f:
            text = f.read()
        try:
            with open(answer_path(q["id"])) as f:
                code = f.read()
        except FileNotFoundError:
            code = "#!/usr/bin/env bash\n\n"
        prog = load_progress()
        return 200, {"id": q["id"], "level": q["level"], "title": q["title"], "markdown": text,
                     "answer": code, "hints": q["level"] in HINT_LEVELS,
                     "hint": q.get("hint") if q["id"] in prog["hints"] else None,
                     "status": prog["status"].get(q["id"], "new")}

    def save(q, code):
        code = code.replace("\r\n", "\n")
        if not code.endswith("\n"):
            code += "\n"
        path = answer_path(q["id"])
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(code)
        os.replace(tmp, path)

    def api(path, body):
        q = q_or_none(body.get("id"))
        if path == "/api/state":
            return 200, state()
        if path == "/api/question":
            return question(body.get("id"))
        if path == "/api/restore":
            if not shutil.which("git") or not os.path.isdir(os.path.join(ROOT, ".git")):
                return 400, {"error": "Can't restore automatically without git. Re-download sandbox/ from the repo."}
            subprocess.run(["git", "-C", ROOT, "checkout", "--", "sandbox"], capture_output=True)
            subprocess.run(["git", "-C", ROOT, "clean", "-fdq", "--", "sandbox"], capture_output=True)
            return 200, {"sandbox_ok": sandbox_ok(data, warn=False)}
        if not q:
            return 404, {"error": "Unknown question"}
        if path == "/api/save":
            save(q, body.get("code", ""))
            return 200, {"saved": True}
        if path in ("/api/run", "/api/check"):
            if "code" in body:
                save(q, body["code"])
            if not has_answer(q["id"]):
                return 200, {"empty": True}
            if path == "/api/run":
                results, probe = execute(data, q, answer_path(q["id"]))
                return 200, {"runs": [{"args": r["args"], "stdin": r["stdin"], "out": _clip(r["out"]),
                                       "err": _clip(r["err"]), "rc": r["rc"]} for r in results],
                             "probe": None if probe is None else _clip(probe)}
            ok, results = check_one(data, q)
            with lock:
                prog = load_progress()
                record_result(prog, q["id"], ok)
                save_progress(prog)
            errs = [r["err"].strip() for r in results if r["err"].strip() and not q.get("rc")]
            return 200, {"ok": ok, "stderr": _clip(errs[0]) if (errs and not ok) else ""}
        if path == "/api/hint":
            if q["level"] not in HINT_LEVELS:
                return 403, {"error": "Hints unlock from the Intermediate level."}
            with lock:
                prog = load_progress()
                if q["id"] not in prog["hints"]:
                    prog["hints"].append(q["id"])
                    save_progress(prog)
            return 200, {"hint": q["hint"]}
        if path == "/api/try":
            with lock:
                if body.get("reset") and q["id"] in scratch:
                    cleanup(scratch.pop(q["id"])[0])
                if q["id"] not in scratch:
                    scratch[q["id"]] = prepare(data, q)
                sb = scratch[q["id"]][1]
            cmd = str(body.get("cmd", ""))
            if not cmd.strip():
                return 200, {"out": "", "err": "", "rc": 0}
            out, err, rc = _run(["bash", "-c", cmd], sb)
            return 200, {"out": _clip(out), "err": _clip(err), "rc": rc}
        return 404, {"error": "Unknown endpoint"}

    class Handler(http.server.BaseHTTPRequestHandler):
        server_version = "lp-gui"

        def log_message(self, *a):
            pass

        def _send(self, code, payload, ctype="application/json"):
            body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Security-Policy",
                             "default-src 'self'; script-src 'self' 'unsafe-inline'; "
                             "style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'")
            self.end_headers()
            self.wfile.write(body)

        def _host_ok(self):
            if not loopback:
                return True
            h = (self.headers.get("Host") or "").lower()
            return h in {f"127.0.0.1:{port}", f"localhost:{port}", f"[::1]:{port}"}

        def do_GET(self):
            if not self._host_ok():
                return self._send(403, {"error": "Bad host"})
            u = urllib.parse.urlparse(self.path)
            if u.path in ("/", "/index.html"):
                with open(page_file, "rb") as f:
                    return self._send(200, f.read(), "text/html; charset=utf-8")
            if u.path == "/favicon.ico":
                return self._send(204, b"", "image/x-icon")
            return self._send(404, {"error": "Not found"})

        def do_POST(self):
            if not self._host_ok():
                return self._send(403, {"error": "Bad host"})
            if not secrets.compare_digest(self.headers.get("X-LP-Key", ""), token):
                return self._send(401, {"error": "Missing or wrong access key. Open the link printed by ./lp gui."})
            try:
                n = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(n) or b"{}") if n else {}
                code, payload = api(urllib.parse.urlparse(self.path).path, body)
            except Exception as e:                     # keep the server alive whatever happens
                code, payload = 500, {"error": f"{type(e).__name__}: {e}"}
            self._send(code, payload)

    class Server(http.server.ThreadingHTTPServer):
        daemon_threads = True
        address_family = __import__("socket").AF_INET6 if ":" in host else __import__("socket").AF_INET

    srv = None
    for p in range(port, port + 20):
        try:
            port = p
            srv = Server((host, p), Handler)
            break
        except OSError:
            continue
    if srv is None:
        die(f"No free port between {port - 19} and {port}. Try ./lp gui --port 9000")
    shown = "127.0.0.1" if host in ("0.0.0.0", "::") else host
    url = f"http://{'[' + shown + ']' if ':' in shown else shown}:{port}/?key={token}"
    print(bold("Linux Practice is running in your browser."))
    print(f"  Open:  {cyan(url)}")
    if os.environ.get("SSH_CONNECTION"):
        print(dim(f"  You're on SSH. On your laptop run:  ssh -L {port}:127.0.0.1:{port} "
                  f"{os.environ.get('USER', 'you')}@<this-server>"))
        print(dim("  then open the link above in your laptop's browser."))
    print(dim("  Keep this terminal open. Press Ctrl+C to stop."))
    if "--no-browser" not in args and not os.environ.get("SSH_CONNECTION"):
        try:
            threading.Timer(0.6, lambda: webbrowser.open(url)).start()
        except Exception:
            pass
    def _stop(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGINT, signal.default_int_handler)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _stop)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        srv.server_close()
        for tmp, _ in scratch.values():
            cleanup(tmp)


HELP = f"""{bold('lp - Linux Practice')}

  ./lp list [LEVEL]     all questions with your status
  ./lp show ID          read a question            (e.g. ./lp show b01)
  ./lp next             show the next unsolved question
  ./lp shell [ID]       practice shell in a throw-away copy of the sandbox
  ./lp run ID           run your answer and see its output (not judged)
  ./lp check ID         is my answer right?  (also: ./lp check basic | all)
  ./lp hint ID          a small hint - intermediate level and above only
  ./lp progress         progress bars per level
  ./lp gui [--port N]   open the practice app in your web browser
  ./lp restore          put sandbox/ back to its original state
  ./lp reset            clear progress (keeps your answers)

Answers go in answers/<ID>.sh and always run from inside sandbox/."""


def main():
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)   # quiet exit on `./lp list | head`
    if sys.version_info < (3, 7):
        die("lp needs Python 3.7 or newer.")
    argv = sys.argv[1:]
    cmd = argv[0].lower() if argv else "list"
    rest = argv[1:]
    if cmd in ("help", "-h", "--help"):
        print(HELP)
        return
    table = {"list": cmd_list, "ls": cmd_list, "show": cmd_show, "check": cmd_check,
             "run": cmd_run, "hint": cmd_hint, "shell": cmd_shell, "progress": cmd_progress,
             "next": cmd_next, "restore": cmd_restore, "reset": cmd_reset, "gui": cmd_gui}
    if cmd not in table:
        # allow "./lp b01" as a shortcut for "./lp show b01"
        if re.fullmatch(r"[biae]\d\d", cmd):
            return cmd_show(load_data(), [cmd])
        print(HELP)
        sys.exit(1)
    if not shutil.which("bash"):
        die("bash is required.")
    try:
        table[cmd](load_data(), rest)
    except RuntimeError as e:
        die(str(e))
    except KeyboardInterrupt:
        print()
        sys.exit(130)


if __name__ == "__main__":
    main()
