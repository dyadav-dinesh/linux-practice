# 🐧 Linux Practice

47 hands-on Linux command-line exercises, from **basic** to **expert**, with a built-in checker.

- `./lp check` tells you whether your answer is **right or wrong**.
- The answers are **not in this repo** (or its history). Only salted one-way hashes of the expected results are stored, so you can't peek, even by browsing the files.
- **Hints** start at the intermediate level. Each one is a small nudge, not the solution. Basic questions have no hints.
- Practise in the **terminal** (`./lp ...`) or in a **browser app** (`./lp gui`). Both use the same answers and progress.

Every exercise runs against a realistic practice dataset in `sandbox/`: web and app logs, an SSH auth log, a server inventory, `/etc/passwd`, configs, a small code project, archives and files with nasty names.

## Quick start

```bash
git clone https://github.com/dyadav-dinesh/linux-practice.git
cd linux-practice

./lp list            # all questions and your progress
./lp show b01        # read the first question
nano answers/b01.sh  # write your command(s) there (any editor)
./lp check b01       # ✔ Correct!  or  ✘ Not quite.
```

## Browser app

```bash
./lp gui
```

This opens the practice app in your browser:
- **Disk-shelf progress bar:** one drive bay per question; its LED turns green when you solve it. Click a bay to jump to that question.
- **Answer editor:** with **Run**, **Check answer** and **Show hint** buttons.
- **Try commands console:** runs your experiments in a scratch copy of the sandbox.

Shortcuts: <kbd>Ctrl</kbd>+<kbd>Enter</kbd> checks, <kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>Enter</kbd> runs, <kbd>Ctrl</kbd>+<kbd>S</kbd> saves.
Your answers are the same `answers/*.sh` files the terminal uses, so you can switch between the two whenever you like.

- **Security:** the app listens on `127.0.0.1` only, and every request needs the private key in the link that `./lp gui` prints.
- **On a remote server over SSH**, forward the port from your laptop, then open the printed link in your laptop's browser:
  ```bash
  ssh -L 8765:127.0.0.1:8765 you@your-server
  cd linux-practice && ./lp gui
  ```
- **Options:** `--port 9000` uses a different port, `--no-browser` doesn't try to open a browser, and Ctrl+C stops the app.

**Requirements:** Linux with `bash`, the usual GNU tools (coreutils, findutils, grep, sed, awk, tar, gzip) and Python 3.7+.
Ubuntu, Debian and WSL work out of the box. On macOS, use a Linux VM or container, because the BSD tools behave differently.

## Commands

| Command | What it does |
|---|---|
| `./lp gui` | Open the browser app (see above) |
| `./lp list [level]` | All questions with status: ✔ solved, ✘ not yet right, · not tried, 💡 hint used |
| `./lp show ID` | Print a question |
| `./lp next` | Show the next unsolved question |
| `./lp shell [ID]` | Open a **throw-away copy** of the sandbox to experiment in |
| `./lp run ID` | Run your answer and show what it printed (not judged) |
| `./lp check ID` | Check one answer. Also `./lp check basic`, `./lp check all` |
| `./lp hint ID` | Show a small hint (intermediate, advanced and expert only) |
| `./lp progress` | Progress bars per level |
| `./lp restore` | Put `sandbox/` back to its original state |
| `./lp reset` | Clear your progress (your answers are kept) |

## Levels

| Level | IDs | Hints | What you practise |
|---|---|---|---|
| Basic | `b01`–`b12` | ❌ | find, wc, grep, head/tail/sed, cut, sort, mkdir, chmod, deleting safely |
| Intermediate | `i01`–`i13` | ✅ | pipelines with sort/uniq, awk fields, find by size and date, sed -i, tar, bulk renames |
| Advanced | `a01`–`a12` | ✅ | awk sums and joins, rotated .gz logs, checksums, weird file names, CRLF files, INI parsing, version sorting |
| Expert | `e01`–`e10` | ✅ | scripts with arguments and exit codes, getopts, stream redirection, reports, templating, parsing stdin, spotting a brute-force attack |

## How answers are checked

1. Your `answers/<ID>.sh` runs with **bash**, from **inside a fresh copy of `sandbox/`**, with `LC_ALL=C` and `TZ=UTC`.
2. The checker collects the result: what you printed, the files you changed, or the exit codes of your script, depending on the question.
3. It hashes that result (PBKDF2-SHA256, salted per question) and compares it with the stored hash.

To be fair about formatting, the checker ignores:
- extra spaces or tabs, including leading spaces like the ones `uniq -c` prints,
- blank lines at the start or end,
- a leading `./` on paths.

When order doesn't matter, the question says so.

### Tips
- **Experiment in `./lp shell ID`, not directly inside `sandbox/`.** The shell is a disposable copy with the same setup the checker uses: file timestamps, permissions and the extra weird files. If you change `sandbox/` by accident, run `./lp restore`.
- Some files are created by the setup and are only visible in `./lp shell`, for example the file names with newlines in `weird/`.
- Script questions (`e01`, `e02`, `e04`, `e08`, `e09`) run your file several times, with different arguments or stdin.
- Committing `answers/` pushes your solutions to this public repo. That's fine if you want to show your work; otherwise keep them uncommitted.

### Fair play
Like any offline checker, someone very determined could guess-and-hash a tiny numeric answer. The slow hash makes that tedious. This is for practice, though, so the only person you'd fool is yourself. 🙂

## Repo layout

```
lp                 the checker (Python 3, standard library only)
questions/<level>/ question texts
answers/           your answers, one file per question (start here)
sandbox/           practice data the exercises run against
.lp/checks.dat     hashed expected results, hints and test setup
.lp/gui.html       the browser app (a single offline HTML file)
```
