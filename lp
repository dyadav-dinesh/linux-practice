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
                die("Sandbox setup failed:\n" + r.stderr.decode(errors="replace"))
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
    print(dim("Start with:  ./lp show b01"))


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
        results, probe = execute(data, q, answer_path(qid))
        ok = digest(data, q, fingerprint(q, results, probe)) == q["hash"]
        prog["attempts"][qid] = prog["attempts"].get(qid, 0) + 1
        prog["status"][qid] = "pass" if ok else "fail"
        if ok:
            passed += 1
            prog["solved_at"].setdefault(qid, time.strftime("%Y-%m-%d %H:%M"))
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


HELP = f"""{bold('lp - Linux Practice')}

  ./lp list [LEVEL]     all questions with your status
  ./lp show ID          read a question            (e.g. ./lp show b01)
  ./lp next             show the next unsolved question
  ./lp shell [ID]       practice shell in a throw-away copy of the sandbox
  ./lp run ID           run your answer and see its output (not judged)
  ./lp check ID         is my answer right?  (also: ./lp check basic | all)
  ./lp hint ID          a small hint - intermediate level and above only
  ./lp progress         progress bars per level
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
             "next": cmd_next, "restore": cmd_restore, "reset": cmd_reset}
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
    except KeyboardInterrupt:
        print()
        sys.exit(130)


if __name__ == "__main__":
    main()
