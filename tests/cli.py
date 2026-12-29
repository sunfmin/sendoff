"""Run one case of the real executable against isolated local programs."""
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import time

EXE, HOME = map(Path, sys.argv[1:3])
BIN = HOME / "bin"
BIN.mkdir()
ENV = dict(HOME=str(HOME), PATH=str(BIN), XDG_DATA_HOME=str(HOME / "data"),
           SENDOFF_DB=str(HOME / "test.db"),
           GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
           GIT_ALLOW_PROTOCOL="file", GIT_CEILING_DIRECTORIES=str(HOME),
           GIT_TERMINAL_PROMPT="0", LC_ALL="C")


def cli(*args, code=0, words=False, cwd=HOME):
    command = [EXE, *([] if words else ["--json"]), *args]
    got = subprocess.run(command, cwd=cwd, env=ENV, capture_output=True,
                         text=True, timeout=60)
    assert got.returncode == code, (command, got.returncode, got.stdout, got.stderr)
    if words:
        return got.stdout
    assert got.stdout.startswith("{"), got.stdout
    return json.loads(got.stdout)


def doctor():
    findings = cli("doctor")["findings"]
    assert all(row["fix"] for row in findings)
    for name in ("git", "gh", "brew", "greenlight"):
        assert any(name + " is missing" == row["finding"] for row in findings)
    # A file on PATH holds no tool, though looking inside it is an error.
    (HOME / "file").touch()
    ENV["PATH"] = f"{HOME / 'file'}:{BIN}"
    assert cli("doctor")["findings"] == findings
    ENV["PATH"] = str(BIN)
    assert "only when the owner asks" in cli("--help", words=True)
    assert cli("--version", words=True).startswith("sendoff 0.1.0")
    assert "fix: " in cli("run", code=2, words=True)
    assert cli("run", "missing", code=1)["faults"][0]["code"] == "unknown_plan"
    assert cli("status", code=1)["faults"][0]["fix"]
    assert cli("changes", words=True) == '{"changes":[],"cursor":"0"}\n'
    assert "tables" in cli("db", "export")


TOOLS = Path(__file__).resolve().parent / "standins"
ROOT = HOME / "Developments"


def programs():
    import shutil
    for name in ("git", "sh", "cat", "tar", "shasum", "mkdir", "chmod", "python3", "id"):
        (BIN / name).symlink_to(sys.executable if name == "python3" else shutil.which(name))
    for tool in TOOLS.iterdir():
        if tool.is_file():
            (BIN / tool.name).symlink_to(tool)
    assert ENV["GIT_ALLOW_PROTOCOL"] == "file"
    ENV.update(TEST_WORLD=str(HOME), RELEASE_POLL="0", RELEASE_WAIT_LIMIT="3",
               GIT_AUTHOR_NAME="Fixture",
               GIT_COMMITTER_NAME="Fixture", GIT_AUTHOR_EMAIL="ci@example.invalid",
               GIT_COMMITTER_EMAIL="ci@example.invalid")


def executable(path, body):
    path.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
    path.chmod(0o755)


def pause_points():
    # Only the test process sends a signal, and only to the child it started.
    # Hooks report the boundary after a real side effect. No sleeps guess
    # whether git, the workflow or the installer has already changed state.
    pause = HOME / "pause"
    pause.write_text(r'''#!/usr/bin/env python3
import os
from pathlib import Path
import sys
import time
if os.environ.get("STOP_AT") == sys.argv[1]:
    home = Path(os.environ["HOME"])
    if os.getenv("SHARED_TAP"):
        home = home / Path.cwd().name
        home.mkdir(exist_ok=True)
    (home / "paused").write_text(str(os.getpid()))
    until = time.monotonic() + 30
    while not (home / "go").exists():
        if time.monotonic() > until:
            sys.exit(1)
        time.sleep(.02)
    (home / "resumed").touch()
''')
    pause.chmod(0o755)


def start(plan_id, point, env=ENV):
    home = Path(env["HOME"])
    for marker in ("paused", "go", "resumed"):
        (home / marker).unlink(missing_ok=True)
    return subprocess.Popen([EXE, "--json", "--db", env["SENDOFF_DB"], "run", plan_id], cwd=home,
                            env=dict(env, STOP_AT=point), text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def await_pause(proc, home=HOME, timeout=45):
    until = time.monotonic() + timeout
    while not (home / "paused").exists():
        assert proc.poll() is None, proc.communicate()
        assert time.monotonic() < until, f"{home.name} did not reach pause point"
        time.sleep(.02)


def interrupt(plan_id, point, expected, sig=signal.SIGKILL, state="running"):
    proc = start(plan_id, point)
    try:
        await_pause(proc)
        row = cli("status", plan_id)["repositories"][0]
        assert row["state"] == state and row["step"] == expected, (point, row)
        if point == "gate":
            assert cli("run", plan_id, code=1)["faults"][0]["code"] == "busy"
        proc.send_signal(sig)
        proc.wait(timeout=15)
    finally:
        (HOME / "go").touch()
        if proc.poll() is None:
            proc.kill()
        out, err = proc.communicate(timeout=15)
    assert proc.returncode in (-sig, 128 + sig) and not out, (point, out, err)
    await_resume(HOME)


def await_status(proc, plan_id, timeout, reached, *args):
    until = time.monotonic() + timeout
    while True:
        rows = cli(*args, "status", plan_id)["repositories"]
        if reached(rows):
            return rows
        assert proc.poll() is None and time.monotonic() < until, rows
        time.sleep(.03)


def await_resume(home):
    until = time.monotonic() + 10
    while not (home / "resumed").exists():
        # A handled TERM may already have stopped and reaped the child.
        child = (home / "paused").read_text()
        if child:
            try:
                os.kill(int(child), 0)
            except ProcessLookupError:
                break
        assert time.monotonic() < until, home
        time.sleep(.02)


def push_points(path):
    executable(remote(path) / "hooks/post-receive", r'''
while read -r old new ref; do
    case "$ref:$new" in
    refs/tags/*:0000000000000000000000000000000000000000) "$TEST_WORLD/pause" removed ;;
    refs/tags/*:*) "$TEST_WORLD/pause" tagged ;;
    esac
done
''')


def project(name, config=""):
    path = ROOT / name
    (path / "packaging").mkdir(parents=True)
    (path / "sendoff.toml").write_text(config)
    executable(path / "gate.sh", 'echo gate >> "$HOME/steps"')
    header = r'''
name=${PWD##*/}
echo "$1 $name $2" >> "$HOME/steps"
'''
    if 'after =' in config:
        header += r'''
if [ "$1" = scoop ] || [ "$1" = notify ]; then
    test "$#" = 2
    test "$("$name" --version)" = "$name ${2#v}"
    if [ "${STOP_AT:-}" = after ]; then exec "$TEST_WORLD/pause" after; fi
    case "${TEST_AFTER:-}" in
        fail) echo 'private output' >&2; exit 23 ;;
        hang) exec python3 -c 'import time; time.sleep(15)' ;;
    esac
    exit 0
fi
'''
    publisher = r'''
if [ "$1" = publish ]; then
    test "$TEST_WORLD" = "$HOME"
    test -x "$3/$name" && test -f "$4"
    if [ "${MODE:-}" = before ]; then echo 'private output' >&2; exit 1; fi
    "$TEST_WORLD/bin/gh" release create "$2" -R "tools/$name" --notes-file "$4" "$3/$name"
    case "${MODE:-}" in partial|complete) echo 'private output' >&2; exit 1;; esac
    exit 0
fi
''' if 'publish = "self"' in config else ''
    executable(path / "packaging/release.sh", header + publisher + r'''
test "$1" = build
test "$CARGO_NET_OFFLINE" = true
if [ "${DIRTY_BUILD:-}" = "$name" ]; then echo change > changed; fi
if [ "${BROKEN:-}" = build ]; then
    echo private-diagnostic
    echo "${BUILD_ERROR:-}" >&2
    exit 1
fi
version=${2#v}
mkdir -p "$3"
echo '#!/bin/sh' > "$3/$name"
echo "echo $name ${REPORTED:-$version}" >> "$3/$name"
chmod +x "$3/$name"
if [ "${STOP_AT:-}" = build ]; then "$TEST_WORLD/pause" build; fi
cat > "$3/$name.rb" <<EOF
class Example < Formula
  version "$version"
  url "${URL:-@URL@}"
  sha256 "@SHA256@"
  ${DEPENDS:-}
  def install
    bin.install "$name"
  end
end
EOF
''')
    return path


def offline():
    programs()
    path = project("example", 'needs = ["reader"]\narchs = "arm64"\nafter = "notify"\n')
    ENV.update(TEST_ARCHS="arm64", DEPENDS="depends_on arch: :arm64")
    result = cli("check", "--tag", "v1.2.3", cwd=path)
    assert result == dict(repo="example", version="1.2.3", archs="arm64",
                          needs=["reader"], publish="tap", ok=True)
    assert (HOME / "steps").read_text() == "build example v1.2.3\n"
    for key, value, detail in [
        ("BROKEN", "build", "build"), ("URL", "bad", "@URL@"),
        ("REPORTED", "1.2.30", "--version"), ("TEST_ARCHS", "x86_64", "arm64"),
        ("DEPENDS", "missing", "arch"),
    ]:
        previous = ENV.get(key)
        ENV[key] = value
        error = cli("check", str(path), code=1)
        fault = error["faults"][0]
        assert detail in fault["message"] and fault["fix"], error
        assert "private-diagnostic" not in str(error)
        if previous is None:
            del ENV[key]
        else:
            ENV[key] = previous
    for word in ("build", "publish", "", "A", "two words", "a-b", "a1", "a;exit"):
        (path / "sendoff.toml").write_text(f'after = "{word}"')
        assert "after" in cli("check", cwd=path, code=1)["error"], word
    (path / "sendoff.toml").write_text("release = true")
    assert "sendoff.toml" in cli("check", cwd=path, code=1)["error"]
    (path / "sendoff.toml").unlink()
    assert "sendoff.toml" in cli("check", cwd=path, code=1)["error"]
    assert not (HOME / "data").exists() and not (HOME / "calls").exists()


def build_error():
    programs()
    path = checkout("example")
    tail = "checking --version\nexpected 1.9.10, got 1.9.10+dev"
    ENV.update(BROKEN="build", BUILD_ERROR="early\n" + "progress\n" * 10 + tail)
    args = ("check", "--tag", "v1.9.10")
    fault = cli(*args, cwd=path, code=1)["faults"][0]
    assert fault["message"].splitlines()[1:] == ["progress"] * 8 + tail.splitlines(), fault
    assert 'packaging/release.sh build v1.9.10 "$(mktemp -d)"' in fault["fix"], fault
    words = cli(*args, cwd=path, code=1, words=True)
    assert all(line in words for line in tail.splitlines()) and fault["fix"] in words, words
    ENV["BUILD_ERROR"] = "x" * 8000 + "\n" + tail
    plan_id = cli("plan", "example")["id"]
    [row] = cli("run", plan_id, code=1)["repositories"]
    assert row["step"] == "build" and row["reason"].endswith(tail), row
    assert len(row["reason"].split("\n", 1)[1]) == 2047 and "private-diagnostic" not in str(row)
    assert cli("status", plan_id)["repositories"] == [row] and not tagged(path)


def git(path, *args):
    assert path.resolve().is_relative_to(HOME.resolve())
    return subprocess.run(["git", *args], cwd=path, env=ENV, check=True,
                          capture_output=True, text=True).stdout.strip()


def remote(path):
    return HOME / (path.name + ".git")


def sync(path):
    git(remote(path), "fetch", "-q", str(path), "refs/heads/*:refs/heads/*",
        "refs/tags/*:refs/tags/*")


def commit(path, title):
    git(path, "add", "--", "gate.sh", "packaging", "sendoff.toml")
    git(path, "commit", "--allow-empty", "-qm", title)
    return git(path, "rev-parse", "HEAD")


def checkout(name, config="", titles=("Improve help",), tag="v1.9.9", branch="main"):
    path = project(name, config)
    git(path, "init", "-q", "-b", branch)
    git(path, "init", "-q", "--bare", "-b", branch, str(remote(path)))
    git(path, "remote", "add", "origin", str(remote(path)))
    commit(path, "Initial build")
    if tag:
        git(path, "tag", "-a", tag, "-m", "Earlier release")
        (HOME / (name + ".prior")).write_text(tag)
    for title in titles:
        commit(path, title)
    sync(path)
    return path


def plan():
    programs()
    editor = checkout("editor", 'needs = ["parser"]\n', titles=["Read tabs", "Fix quotes"])
    parser = checkout("parser", 'after = "scoop"', tag="v0.9.99")
    git(parser, "tag", "v0.10.0", "HEAD~1")
    (HOME / "parser.prior").write_text("v0.10.0")
    sync(parser)
    before = git(editor, "show-ref")
    draft = cli("plan", "editor", "parser@2.0.0", "--root", str(ROOT), "--dry-run")
    assert draft["order"] == ["parser", "editor"], draft
    assert cli("db", "export")["tables"]["plans"] == []
    plan = cli("plan", "editor", "parser@2.0.0")
    assert plan["order"] == draft["order"] and plan["changed"] and plan["id"]
    rows = {row["repo"]: row for row in plan["repositories"]}
    assert rows["parser"]["after"] == "scoop" and not rows["editor"].get("after")
    assert rows["editor"]["needs"] == ["parser"]
    assert rows["editor"]["from"] == "1.9.9" and rows["editor"]["to"] == "1.9.10"
    assert rows["parser"]["from"] == "0.10.0" and rows["parser"]["to"] == "2.0.0"
    assert [c["title"] for c in rows["editor"]["commits"]] == ["Read tabs", "Fix quotes"]
    assert rows["editor"]["notes"] == "Read tabs\nFix quotes"
    again = cli("plan", "editor", "--also", "parser@2.0.0")
    assert not again["changed"] and again["id"] == plan["id"]
    status = cli("status")
    assert status["id"] == plan["id"] and cli("status", plan["id"]) == status
    assert all(item["state"] == "planned" for item in status["repositories"])
    assert not cli("changes", "--since", status["cursor"])["changes"]
    calls = (HOME / "calls").read_text()
    assert cli("run", plan["id"], "--dry-run")["id"] == plan["id"]
    assert (HOME / "calls").read_text() == calls
    assert git(editor, "show-ref") == before and not (HOME / "steps").exists()
    assert git(editor, "status", "--porcelain") == ""


def refusals():
    programs()
    checkout("empty", titles=())
    dirty = checkout("dirty")
    (dirty / "untracked").write_text("work")
    ahead = checkout("ahead")
    commit(ahead, "Unpushed")
    off = checkout("side", branch="side")
    git(off, "symbolic-ref", "HEAD", "refs/heads/other")
    git(off, "update-ref", "HEAD", git(off, "rev-parse", "side"))
    ENV["DEFAULT"] = "side"
    wrong = cli("plan", "side")["repositories"][0]
    assert "default branch" in wrong["reason"], wrong
    del ENV["DEFAULT"]
    missing = checkout("missing")
    (missing / "sendoff.toml").unlink()
    git(missing, "rm", "--cached", "sendoff.toml")
    git(missing, "commit", "-qm", "Remove release file")
    sync(missing)
    clash = checkout("clash")
    previous = git(clash, "rev-parse", "HEAD~1")
    checkout("one", 'needs = ["two"]')
    checkout("two", 'needs = ["one"]')
    checkout("three", 'needs = ["one"]')
    checkout("ok", tag="")
    result = cli("plan", "empty", "dirty", "ahead", "missing", "clash@1.9.9",
                 "one", "two", "three", "ok")
    assert result["order"] == ["ok"], result
    rows = {e["repo"]: e for e in result["repositories"]}
    assert rows["ok"]["to"] == "0.0.1"
    for repo, word in [("empty", "nothing new"), ("dirty", "dirty"),
                       ("ahead", "not origin"), ("missing", "sendoff.toml"),
                       ("clash", previous), ("one", "cycle"), ("two", "cycle"),
                       ("three", "one -> two -> one")]:
        assert word in rows[repo]["reason"], rows[repo]
    assert not (HOME / "steps").exists()
    for bad in ["../outside", "-x"]:
        got = cli("plan", bad, code=1 if bad.startswith(".") else 2)
        assert got["faults"][0]["fix"]
    assert "newer" in cli("plan", "ok@0.0.1", "empty@0.0.1")["repositories"][1]["reason"]


def private_plan():
    programs()
    ENV["PRIVATE"] = "quiet unsafe"
    checkout("quiet", 'publish = "self"\n', titles=["Internal change"])
    checkout("unsafe", titles=["Internal change"])
    plan = cli("plan", "quiet", "unsafe")
    assert plan["order"] == ["quiet"], plan
    assert "private source" in plan["repositories"][1]["reason"], plan
    row = plan["repositories"][0]
    assert row["notes"] == "1.9.10" and row["commits"][0]["title"] == ""
    assert "Internal change" not in str(plan) + str(cli("db", "export"))


def void():
    programs()
    checkout("first")
    second = checkout("second")
    saved = cli("plan", "first", "second")
    head = commit(second, "After confirmation")
    sync(second)
    answer = cli("run", saved["id"], code=1)
    assert all(row["state"] == "void" for row in answer["repositories"]), answer
    assert head in str(answer) and "second" in str(answer)
    assert not (HOME / "steps").exists()
    assert cli("status")["repositories"] == answer["repositories"]
    assert cli("run", saved["id"], code=1)["changed"] is False
    assert cli("plan", "first", "second")["id"] != saved["id"]
    # Keep the default branch fixed. Change only the base commit, then
    # only the version, without touching the proposed v1.9.10.
    for name, tag, commitish in [("moved", "v1.9.9", "HEAD"), ("newer", "v1.9.11", "HEAD^")]:
        path = checkout(name)
        plan = cli("plan", name)
        base = git(path, "rev-parse", commitish)
        git(remote(path), "update-ref", "refs/tags/" + tag, base)
        row = cli("run", plan["id"], code=1)["repositories"][0]
        assert row["state"] == "void" and tag in row["reason"] and base in row["reason"], row
        assert git(remote(path), "rev-parse", "HEAD") == plan["repositories"][0]["head"]
        assert not tagged(path)
    assert not (HOME / "steps").exists()


def partial_void():
    programs()
    other = checkout("other")
    parser = checkout("parser")
    editor = checkout("editor", 'needs = ["parser"]')
    dirty = checkout("dirty")
    (dirty / "untracked").write_text("work")
    plan = cli("plan", "other", "parser", "editor", "dirty")
    assert plan["order"] == ["other", "parser", "editor"], plan
    # The origin recovers during the independent push. A failed preflight
    # must still keep this repository and its dependent out of this run.
    git(remote(parser), "symbolic-ref", "HEAD", "refs/heads/missing")
    executable(other / ".git/hooks/pre-push",
               'git --git-dir="$TEST_WORLD/parser.git" symbolic-ref HEAD refs/heads/main')
    rows = cli("run", plan["id"], code=1)["repositories"]
    assert [r["state"] for r in rows] == ["done", "failed", "blocked", "refused"], rows
    assert "origin" in rows[1]["reason"] and "parser" in rows[2]["reason"]
    assert rows[3]["reason"] == plan["repositories"][3]["reason"]
    assert tagged(other) and git(remote(parser), "rev-parse", "HEAD") == git(parser, "rev-parse", "HEAD")
    ENV["PRIVATE"] = "parser"
    voided = cli("run", plan["id"], code=1)["repositories"]
    assert voided[0] == rows[0] and voided[3] == rows[3], voided
    assert all(r["state"] == "void" and "visibility" in r["reason"] for r in voided[1:3]), voided
    assert cli("status", plan["id"])["repositories"] == voided
    assert not cli("run", plan["id"], code=1)["changed"]
    # A run killed between the two rows left the second one as it was.
    with sqlite3.connect(ENV["SENDOFF_DB"]) as db:
        db.execute("UPDATE progress SET progress = json_set(progress, '$.state', 'blocked') "
                   "WHERE plan_id = ? AND repo = 'editor'", (plan["id"],))
    before = (HOME / "calls").read_bytes()
    assert [r["state"] for r in cli("run", plan["id"], code=1)["repositories"][1:3]] == ["void"] * 2
    assert (HOME / "calls").read_bytes() == before, "a void plan reads nothing more"
    assert not any(tagged(path) for path in (parser, editor, dirty))
    assert (HOME / "steps").read_text().count("gate ") == 1
    assert len(calls(["gh", "workflow", "run"])) == 1


def gate():
    programs()
    path = checkout("alpha", 'version_file = "VERSION"')
    (path / "VERSION").write_text("1.9.9\n")
    git(path, "add", "VERSION")
    before = commit(path, "Start tracking a stamp")
    sync(path)
    ENV["RED"] = "alpha"
    saved = cli("plan", "alpha")
    answer = cli("run", saved["id"], code=1)
    row = answer["repositories"][0]
    assert row["state"] == "failed" and "gate" in row["reason"], row
    assert "private gate output" not in str(answer) + str(cli("db", "export"))
    head = (HOME / "steps").read_text().strip().split()[-1]
    assert head != before and git(path, "rev-parse", head + "^") == before
    assert git(path, "show", head + ":VERSION") == "1.9.10"
    assert git(path, "rev-parse", "HEAD") == before, row
    assert git(path, "status", "--porcelain") == ""
    assert (path / "VERSION").read_text() == "1.9.9\n"
    assert git(remote(path), "rev-parse", "HEAD") == before
    assert git(remote(path), "tag", "--list") == "v1.9.9"
    assert "workflow" not in (HOME / "calls").read_text()
    assert cli("plan", "alpha")["order"] == ["alpha"]
    del ENV["RED"]
    assert cli("run", saved["id"])["ok"]
    assert git(remote(path), "rev-parse", "HEAD") == head


def published(name):
    return json.loads((HOME / (name + ".json")).read_text())


def calls(prefix):
    return [a for a in map(json.loads, (HOME / "calls").read_text().splitlines())
            if a[:len(prefix)] == prefix]


def publish():
    programs()
    path = checkout("alpha", titles=("Tidy output", "Fix tabs"))
    saved = cli("plan", "alpha")
    result = cli("run", saved["id"])
    assert result["ok"] and result["changed"], result
    row = result["repositories"][0]
    assert row["state"] == "done" and row["run"] == "9000000001", row
    assert published("alpha")["body"] == "Tidy output\nFix tabs"
    oid = git(remote(path), "rev-parse", "refs/tags/v1.9.10")
    head = git(path, "rev-parse", "HEAD")
    assert git(remote(path), "rev-parse", "v1.9.10^{}") == head
    assert git(remote(path), "cat-file", "-t", oid) == "tag"
    assert git(path, "tag", "--list") == "v1.9.9"
    assert (HOME / "installed/alpha").read_text() == "1.9.10"
    assert (HOME / "steps").read_text().startswith("gate alpha " + head + "\nbuild alpha v1.9.10\n")
    assert not cli("run", saved["id"])["changed"]
    assert cli("status")["repositories"] == result["repositories"]
    assert git(remote(path), "rev-parse", "refs/tags/v1.9.10") == oid
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert len(calls(["gh", "release", "edit"])) == 1
    assert (HOME / "steps").read_text().count("brew install alpha") == 1
    assert not calls(["gh", "release", "delete"])


def after():
    programs()
    path = checkout("parser", 'after = "scoop"')
    checkout("editor", 'needs = ["parser"]')
    plan_id = cli("plan", "editor", "parser")["id"]
    ENV.update(TEST_AFTER="fail", WRONG_COMMAND="parser")
    first = cli("run", plan_id, code=1)
    assert "--version" in first["repositories"][0]["reason"]
    assert "scoop" not in (HOME / "steps").read_text()
    del ENV["WRONG_COMMAND"]
    result = cli("run", plan_id, code=1)
    [owed, dependent] = result["repositories"]
    assert not result["ok"] and owed["state"] == dependent["state"] == "done", result
    assert owed["step"] == "after scoop" and "23" in owed["reason"], owed
    assert cli("status", plan_id)["repositories"] == result["repositories"]
    assert "private output" not in str(cli("db", "export"))
    assert published("parser")["version"] == "1.9.10" and tagged(path)
    steps = (HOME / "steps").read_text()
    step = "scoop parser v1.9.10\n"
    assert steps.rindex("brew --prefix parser") < steps.index(step) < steps.index("gate editor")
    ENV.update(TEST_AFTER="hang", RELEASE_AFTER_LIMIT="1")
    timed = cli("run", plan_id, code=1)["repositories"][0]
    assert timed["state"] == "done" and "timed out" in timed["reason"], timed
    del ENV["TEST_AFTER"]
    del ENV["RELEASE_AFTER_LIMIT"]
    pause_points()
    interrupt(plan_id, "after", "after scoop", state="done")
    # Origin advances, but the checkout still holds the released commit.
    later = git(path, "commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "Later work")
    git(remote(path), "fetch", "-q", str(path), later + ":refs/heads/main")
    resumed = cli("run", plan_id)
    assert resumed["ok"] and resumed["repositories"][1] == dependent, resumed
    assert not resumed["repositories"][0]["reason"] and not cli("run", plan_id)["changed"]
    assert (HOME / "steps").read_text() == steps + step * 3
    assert len(calls(["gh", "workflow", "run"])) == 2 and tagged(path)


def after_drift():
    programs()
    pause_points()
    path = checkout("tool", 'after = "notify"')
    saved = cli("plan", "tool")
    head = saved["repositories"][0]["head"]
    interrupt(saved["id"], "version-check", "checking --version")
    executable(path / "packaging/release.sh", 'echo wrong >> "$HOME/steps"')
    for change in ("dirty", "hidden", "committed"):
        if change == "hidden":
            git(path, "update-index", "--assume-unchanged", "packaging/release.sh")
        if change == "committed":
            git(path, "update-index", "--no-assume-unchanged", "packaging/release.sh")
            commit(path, "Later work")
            sync(path)
        [row] = cli("run", saved["id"], code=1)["repositories"]
        assert row["state"] == "done" and row["step"] == "after notify", row
        if change == "hidden":
            assert "visible to git" in row["reason"], row
        else:
            assert "clean checkout" in row["reason"] and head in row["reason"], row
        assert "wrong" not in (HOME / "steps").read_text()
        assert git(remote(path), "rev-parse", "v1.9.10^{}") == head


def trial(name, mode, code=1, **options):
    path = checkout(name)
    ENV.update(MODE=mode, **options)
    saved = cli("plan", name)
    answer = cli("run", saved["id"], code=code)
    row = answer["repositories"][0]
    assert answer["ok"] == (code == 0), answer
    assert answer.get("runner", False) == (code == 75), answer
    return path, row, saved["id"]


def tagged(path):
    return git(remote(path), "tag", "--list", "v1.9.10") != ""


def runner():
    programs()
    path, row, plan_id = trial("tool", "starved", 75)
    assert not tagged(path), row
    assert row["run"] == "9000000002" and "runner" in row["reason"], row
    assert len(calls(["gh", "workflow", "run"])) == 2
    assert not calls(["gh", "run", "cancel"])
    assert not any("annotations" in a[2] for a in calls(["gh", "api"]))
    assert not cli("run", plan_id, code=75)["changed"]
    assert len(calls(["gh", "workflow", "run"])) == 2
    recovered, row, _ = trial("ready", "retry", 0)
    assert tagged(recovered) and row["run"] == "9000000002", row
    assert len(calls(["gh", "workflow", "run"])) == 4
    assert "private output" not in str(cli("db", "export"))


def red():
    programs()
    for mode in ("mixed", "cancelled", "skipped", "unreadable", "code"):
        path, row, _ = trial(mode, mode)
        assert not tagged(path), row
        assert row["run"] == "9000000001" and "gh run view" in row["reason"], row
        assert len(published(mode)["runs"]) == 1
        assert "private output" not in str(row)
    assert len(calls(["gh", "workflow", "run"])) == 5
    assert not calls(["gh", "run", "cancel"])


def timed():
    programs()
    for mode, code, count in [("queued", 75, 2), ("busy", 75, 2),
                              ("approval", 1, 1), ("pending", 1, 1),
                              ("cancelpeer", 1, 1), ("cancelerror", 1, 1)]:
        path, row, _ = trial(mode, mode, code, RELEASE_WAIT_LIMIT="0")
        assert tagged(path) == (mode == "cancelerror"), row
        assert len(published(mode)["runs"]) == count, row
        assert row["state"] == "failed", row
    assert len(calls(["gh", "run", "cancel"])) == 8


def observe():
    programs()
    old = {"databaseId": 8999999999, "status": "completed",
           "conclusion": "failure", "displayTitle": "newest v1.9.10"}
    (HOME / "newest.json").write_text(json.dumps({"runs": [old]}))
    path, row, _ = trial("newest", "flaky", 0, RELEASE_WAIT_LIMIT="30")
    assert tagged(path) and row["run"] == "9000000002", row
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert published("newest")["view"] >= 2
    path, row, plan_id = trial("maybe", "absent", RELEASE_WAIT_LIMIT="0")
    assert tagged(path) and "no new" in row["reason"], row
    assert cli("run", plan_id, code=1)["repositories"][0]["run"] == ""
    assert len(calls(["gh", "workflow", "run"])) == 2
    assert "private output" not in str(cli("db", "export"))


def protect():
    programs()
    for mode in ("published", "formula", "source", "unknown", "ongoing", "oldgreen"):
        path, row, _ = trial(mode, mode)
        assert tagged(path), (mode, row)
        assert len(published(mode)["runs"]) == (2 if mode == "oldgreen" else 1)
        assert row["state"] == "failed", row
        assert "private output" not in str(row)
        assert git(remote(path), "rev-parse", "v1.9.10^{}") == git(path, "rev-parse", "HEAD")
    assert not calls(["gh", "release", "delete"]) and not calls(["gh", "release", "edit"])
    assert "brew" not in (HOME / "steps").read_text()


def source_run(conclusion):
    return dict(databaseId=8000000001, displayTitle="release v1.9.10",
                status="completed" if conclusion else "queued", conclusion=conclusion)


def source_failure():
    programs()
    path, row, _ = trial("sourcebuild", "sourcebuild", RELEASE_WAIT_LIMIT="20")
    assert not tagged(path), row
    assert "tools/sourcebuild/actions/runs/10000000010" in row["reason"], row
    assert len(calls(["gh", "run", "cancel"])) == 1
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert len(calls(["gh", "run", "view"])) == 2
    old = dict(runs=[], source_runs=[source_run("failure")])
    (HOME / "healthy.json").write_text(json.dumps(old))
    path, row, _ = trial("healthy", "starting", 0)
    assert tagged(path) and row["state"] == "done", row
    assert len(calls(["gh", "run", "view"])) == 2
    assert len(calls(["gh", "run", "cancel"])) == 1
    assert len(calls(["gh", "workflow", "run"])) == 2


def late_source():
    programs()
    # The source build fails after the first look at it. The end of the wait
    # looks again and does not take it for a missing runner.
    path, row, _ = trial("tool", "latesource", RELEASE_POLL="30", RELEASE_WAIT_LIMIT="2")
    assert "source build failed" in row["reason"] and not tagged(path), row
    assert len(calls(["gh", "workflow", "run"])) == 1


def preexisting():
    programs()
    path = checkout("contest")
    saved = cli("plan", "contest")
    git(path, "tag", "-a", "v1.9.10", "-m", "Elsewhere")
    sync(path)
    oid = git(remote(path), "rev-parse", "refs/tags/v1.9.10")
    row = cli("run", saved["id"], code=1)["repositories"][0]
    assert row["state"] == "void" and git(path, "rev-parse", "HEAD") in row["reason"]
    assert git(remote(path), "rev-parse", "refs/tags/v1.9.10") == oid
    assert not (HOME / "steps").exists()
    for name, data in [
        ("published", {"tag": "v1.9.10", "body": "A public version", "runs": []}),
        ("archive", {"self": "v1.9.10", "body": "Archive", "runs": []}),
        ("building", {"source_runs": [source_run("")], "runs": []}),
        ("built", {"source_runs": [source_run("success")], "runs": []}),
        ("newer", {"formula": 'version "1.10.0"\n', "runs": []}),
        ("malformed", {"formula": "missing version", "runs": []}),
        ("busy", {"runs": [{"databaseId": 7, "displayTitle": "busy v1.9.10",
                            "status": "in_progress", "conclusion": ""}]})]:
        path = checkout(name)
        saved = cli("plan", name)
        (HOME / (name + ".json")).write_text(json.dumps(data))
        refused = cli("run", saved["id"], code=1)["repositories"][0]
        assert not tagged(path) and "public" in refused["reason"], refused
        assert published(name) == data
    assert not calls(["gh", "workflow", "run"])
    # The tag itself can start the source build. The same evidence now
    # rules out a second source upload but permits the first tap dispatch.
    pause_points()
    for name, config, code in [("own", 'publish = "self"', 1), ("tap", "", 0)]:
        path = checkout(name, config)
        push_points(path)
        plan_id = cli("plan", name)["id"]
        interrupt(plan_id, "tagged", "tag")
        oid = git(remote(path), "rev-parse", "v1.9.10")
        archive = dict(runs=[], self="v1.9.10", body="Archive")
        (HOME / (name + ".json")).write_text(json.dumps(archive))
        row = cli("run", plan_id, code=code)["repositories"][0]
        assert git(remote(path), "rev-parse", "v1.9.10") == oid
        if code:
            assert row["state"] == "failed" and "cannot republish" in row["reason"], row
            assert published(name) == archive and "publish own" not in (HOME / "steps").read_text()
            # Once the formula lands, verify the archive instead of rebuilding it.
            publication(name, self="v1.9.10", body="Archive", formula='version "1.9.10"\n')
            [row] = cli("run", plan_id, code=1)["repositories"]
            assert row["step"] == "verify" and "URL" in row["reason"], row
            assert (HOME / "steps").read_text().count("build own") == 1
        else:
            assert row["state"] == "done" and len(published(name)["runs"]) == 1, row
    assert not calls(["gh", "release", "create"])
    assert len(calls(["gh", "workflow", "run"])) == 1


def traced_pushes():
    with (HOME / "trace").open() as records:
        for line in records:
            event = json.loads(line)
            if event["event"] != "start":
                continue
            args = event["argv"]
            if "origin" in args and "push" in args:
                yield args[args.index("push") + 1:]


def self_publish():
    programs()
    ENV["GIT_TRACE2_EVENT"] = str(HOME / "trace")
    ENV.update(PRIVATE="quiet", MODE="split")
    path = checkout("quiet", 'publish = "self"\nversion_file = "Cargo.toml"\nafter = "notify"\n')
    (path / "Cargo.toml").write_text('[package]\nname = "quiet"\nversion = "1.9.9"\n')
    (path / "Cargo.lock").write_text('version = 4\n[[package]]\nname = "quiet"\nversion = "1.9.9"\n')
    git(path, "add", "Cargo.toml", "Cargo.lock")
    old = commit(path, "Unpublished title")
    sync(path)
    before = cli("plan", "quiet")
    result = cli("run", before["id"])
    assert result["ok"] and tagged(path), result
    assert git(remote(path), "rev-parse", "v1.9.10^{}") == git(path, "rev-parse", "HEAD")
    assert git(remote(path), "rev-parse", "HEAD^") == old
    [pushed] = list(traced_pushes())
    head = git(remote(path), "rev-parse", "HEAD")
    oid = git(remote(path), "rev-parse", "refs/tags/v1.9.10")
    assert pushed[pushed.index("origin") + 1:] == [head + ":refs/heads/main", oid + ":refs/tags/v1.9.10"]
    assert "--atomic" in pushed and not any("force" in word or word == "-f" for word in pushed)
    for file in ("Cargo.toml", "Cargo.lock"):
        assert 'version = "1.9.10"' in git(remote(path), "show", "HEAD:" + file)
    assert published("quiet")["body"] == "1.9.10"
    assert "Unpublished title" not in str(cli("db", "export"))
    assert not calls(["gh", "workflow"]) and not calls(["gh", "release", "edit"])
    steps = (HOME / "steps").read_text()
    assert steps.count("publish quiet v1.9.10") == 1, steps
    assert "verified arm64" in steps and "verified x86_64" in steps, steps
    assert steps.endswith("notify quiet v1.9.10\n"), steps
    assert cli("run", before["id"])["changed"] is False
    assert (HOME / "steps").read_text().count("publish quiet v1.9.10") == 1


def self_fail():
    programs()
    pause_points()
    for mode in ("before", "partial", "complete"):
        path = checkout(mode, 'publish = "self"')
        ENV["MODE"] = mode
        saved = cli("plan", mode)
        if mode == "before":
            interrupt(saved["id"], "publish_failed", "publish_failed")
            assert tagged(path)
        row = cli("run", saved["id"], code=1)["repositories"][0]
        assert tagged(path) == (mode != "before"), row
        assert row["step"] == ("retired" if mode == "before" else "publish_failed"), row
        assert "publisher" in row["reason"] and "private output" not in row["reason"]
        resumed = cli("run", saved["id"], code=0 if mode == "complete" else 1)
        assert resumed["ok"] == (mode == "complete")
        if mode == "partial":
            assert resumed["repositories"] == [row] and tagged(path), resumed
        assert (HOME / "steps").read_text().count("publish " + mode) == 1
    assert not calls(["gh", "workflow"]) and not calls(["gh", "release", "delete"])


def restart():
    programs()
    pause_points()
    path = checkout("tool", 'version_file = "VERSION"')
    (path / "VERSION").write_text("1.9.9\n")
    git(path, "add", "VERSION")
    base = commit(path, "Track a version")
    sync(path)
    executable(path / ".git/hooks/post-merge", '"$TEST_WORLD/pause" version')
    push_points(path)
    ENV.update(RELEASE_WAIT_LIMIT="180")
    saved = cli("plan", "tool")
    plan_id = saved["id"]
    # Only a run at the end of its wait is asked for by itself.
    for point, step in [("version", "version"), ("gate", "gate"), ("build", "build"),
                        ("tagged", "tag"), ("dispatch", "dispatch"), ("workflow", "workflow"),
                        ("public", "workflow"), ("notes", "notes"), ("download", "verify"),
                        ("install", "brew install"), ("version-check", "checking --version")]:
        ENV["RELEASE_WAIT_LIMIT"] = "0" if point in ("workflow", "public") else "180"
        interrupt(plan_id, point, step, signal.SIGTERM if point == "workflow" else signal.SIGKILL)
    result = cli("run", plan_id)
    assert result["ok"] and result["repositories"][0]["state"] == "done"
    assert git(remote(path), "rev-parse", "HEAD^") == base
    assert git(remote(path), "rev-parse", "v1.9.10^{}") == git(path, "rev-parse", "HEAD")
    assert git(path, "status", "--porcelain") == ""
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert len(calls(["gh", "release", "edit"])) == 1
    steps = (HOME / "steps").read_text()
    assert steps.count("brew install tool") == 1, steps
    assert steps.count("gate tool") == 2 and steps.count("build tool") == 2, steps


def restart_cleanup():
    programs()
    pause_points()
    path = checkout("tool")
    push_points(path)
    ENV.update(MODE="queued", RELEASE_WAIT_LIMIT="0")
    plan_id = cli("plan", "tool")["id"]
    interrupt(plan_id, "cancel", "cancelling")
    interrupt(plan_id, "removed", "retiring")
    result = cli("run", plan_id, code=75)
    assert result["runner"] and not tagged(path), result
    assert len(calls(["gh", "run", "cancel"])) == 2
    assert len(calls(["gh", "workflow", "run"])) == 2
    assert cli("plan", "tool")["id"] != plan_id


def restart_private():
    programs()
    pause_points()
    ENV.update(MODE="split", PRIVATE="tool")
    path = checkout("tool", 'publish = "self"')
    plan_id = cli("plan", "tool")["id"]
    interrupt(plan_id, "self", "publish")
    assert cli("run", plan_id)["ok"] and tagged(path)
    assert published("tool")["body"] == "1.9.10"
    assert (HOME / "steps").read_text().count("publish tool") == 1


def race():
    programs()
    pause_points()
    first = checkout("race")
    other = HOME / "other"
    (other / "bin").mkdir(parents=True)
    second = other / "Developments/race"
    second.mkdir(parents=True)
    git(second, "init", "-q", "-b", "main")
    git(second, "remote", "add", "origin", str(remote(first)))
    git(second, "fetch", "-q", "origin")
    git(second, "merge", "--ff-only", "--no-edit", "origin/main")
    for path in (first, second):
        executable(path / ".git/hooks/pre-push", '"$TEST_WORLD/pause" competing')
    env = dict(ENV, HOME=str(other), XDG_DATA_HOME=str(other / "data"),
               SENDOFF_DB=str(other / "test.db"),
               PATH=str(other / "bin") + os.pathsep + ENV["PATH"])
    a = cli("plan", "race")["id"]
    b = json.loads(subprocess.run([EXE, "--json", "plan", "race"], cwd=other, env=env,
                                  check=True, capture_output=True, text=True, timeout=30).stdout)["id"]
    procs = (start(a, "competing"), start(b, "competing", env))
    try:
        for proc, home in zip(procs, (HOME, other)):
            await_pause(proc, home)
    finally:
        for home in (HOME, other):
            (home / "go").touch()
    answers = [proc.communicate(timeout=60) for proc in procs]
    assert sorted(proc.returncode for proc in procs) == [0, 1], answers
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert len(calls(["gh", "release", "edit"])) == 1
    ref = git(remote(first), "rev-parse", "v1.9.10")
    assert git(remote(first), "rev-parse", "v1.9.10^{}") == git(first, "rev-parse", "HEAD")
    for i, proc in enumerate(procs):
        result = json.loads(answers[i][0])
        if proc.returncode == 0:
            assert result["ok"] and ((HOME, other)[i] / "installed/race").exists()
        else:
            assert not result["ok"] and not ((HOME, other)[i] / "installed/race").exists()
            assert ref not in str(result)
    assert not calls(["gh", "release", "delete"])


def swap():
    programs()
    path = checkout("contest")
    old = git(path, "rev-parse", "HEAD^")
    # Simulate another writer on the file remote after the receive-pack
    # advertisement but before it acquires the ref lock.
    executable(path / ".git/hooks/pre-push", r'''
while read -r src new dst prev; do
    if [ "$src" = "(delete)" ]; then
        test "$dst" = refs/tags/v1.9.10
        git --git-dir="$TEST_WORLD/contest.git" update-ref "$dst" "$REPLACEMENT" "$prev"
        echo checked >> "$HOME/steps"
    fi
done
''')
    ENV.update(MODE="code", REPLACEMENT=old, GIT_TRACE2_EVENT=str(HOME / "trace"))
    saved = cli("plan", "contest")
    row = cli("run", saved["id"], code=1)["repositories"][0]
    assert "checked" in (HOME / "steps").read_text(), row
    assert "removal" in row["reason"], row
    create, remove = list(traced_pushes())
    oid, ref = create[-1].split(":")
    assert remove[-2:] == ["origin", ":" + ref] and ref == "refs/tags/v1.9.10"
    assert [a for a in remove if "force" in a] == [f"--force-with-lease={ref}:{oid}"]
    assert git(remote(path), "rev-parse", "v1.9.10") == old
    assert cli("run", saved["id"], code=1)["repositories"][0]["state"] == "void"
    assert git(remote(path), "rev-parse", "v1.9.10") == old
    assert len(calls(["gh", "workflow", "run"])) == 1


def refresh():
    programs()
    path = checkout("tool")
    checkout("consumer", 'needs = ["tool"]')
    ENV["RED"] = "consumer"
    plan_id = cli("plan", "consumer", "tool")["id"]
    initial = cli("run", plan_id, code=1)
    assert initial["repositories"][0]["state"] == "done"
    commit(path, "Later work")
    sync(path)
    (path / "sendoff.toml").unlink()
    del ENV["RED"]
    finished = cli("run", plan_id)
    assert finished["ok"] and finished["repositories"][0] == initial["repositories"][0]
    reads = (HOME / "calls").read_text()
    assert not cli("run", plan_id)["changed"]
    assert (HOME / "calls").read_text() == reads
    assert len(calls(["gh", "workflow", "run"])) == 2


def resume_tool(name):
    (HOME / name).mkdir(exist_ok=True)
    (HOME / name / "go").touch()


def check_overlap(rows, label):
    runs = []
    for row in rows:
        [run] = published(row["repo"])["runs"]
        assert row["state"] == "done" and row["run"] == str(run["databaseId"]), row
        runs.append(run)
    assert runs[0]["databaseId"] != runs[1]["databaseId"]
    # Both accepted dispatches must be visible before either is observed.
    assert min(r["viewed"] for r in runs) > max(r["dispatched"] for r in runs), runs
    start = max(float((HOME / (r["repo"] + ".gate")).read_text()) for r in rows)
    end = min(float((HOME / (r["repo"] + ".prefix")).read_text()) for r in rows)
    assert end > start
    print(f"{label} overlapped from gate to brew --prefix for {end - start:.3f}s")


def parallel_plans():
    programs()
    pause_points()
    names = ("parser", "parser-cli")
    ENV.update(SHARED_TAP=" ".join(names), RELEASE_WAIT_LIMIT="90")
    for name in names:
        checkout(name, 'needs = ["common"]')
    ids = [cli("plan", name)["id"] for name in names]
    procs = [start(plan_id, "dispatch") for plan_id in ids]
    try:
        for name, proc in zip(names, procs):
            await_pause(proc, HOME / name)
        for plan_id in ids:
            [row] = cli("status", plan_id)["repositories"]
            assert (row["state"], row["step"]) == ("running", "dispatch"), row
    finally:
        for name in names:
            resume_tool(name)
        answers = [proc.communicate(timeout=60) for proc in procs]
    rows = []
    for proc, (out, err) in zip(procs, answers):
        assert proc.returncode == 0, (out, err)
        [row] = json.loads(out)["repositories"]
        rows.append(row)
    check_overlap(rows, "two plans")


def parallel_batch():
    programs()
    pause_points()
    names = ("other", "parser", "editor")
    ENV.update(SHARED_TAP=" ".join(names), RELEASE_WAIT_LIMIT="90")
    checkout("other")
    checkout("parser")
    checkout("editor", 'needs = ["parser"]')
    plan = cli("plan", "other", "editor", "parser")
    assert plan["order"] == list(names), plan
    plan_id = plan["id"]
    proc = start(plan_id, "dispatch")
    try:
        for name in names[:2]:
            await_pause(proc, HOME / name, timeout=12)
        rows = cli("status", plan_id)["repositories"]
        assert [r["step"] for r in rows] == ["dispatch", "dispatch", "plan"], rows
        assert "gate editor" not in (HOME / "steps").read_text()
        resume_tool("parser")
        # No batch-wide barrier. Editor must start with other still waiting.
        await_pause(proc, HOME / "editor", timeout=12)
        rows = cli("status", plan_id)["repositories"]
        assert [r["step"] for r in rows] == ["dispatch", "installed", "dispatch"], rows
        steps = (HOME / "steps").read_text()
        assert steps[:steps.index("gate editor")].count("checked parser\n") == 2, steps
    finally:
        for name in names:
            resume_tool(name)
        out, err = proc.communicate(timeout=60)
    assert proc.returncode == 0, (out, err)
    rows = json.loads(out)["repositories"]
    assert [r["repo"] for r in rows] == list(names)
    assert cli("status", plan_id)["repositories"] == rows
    check_overlap(rows[:2], "one plan")
    last = {}
    for change in cli("changes")["changes"]:
        if change["kind"] == "progress":
            repo = change["id"].split("/")[1]
            assert change["from"] == last.get(repo), change
            if repo == "editor":
                assert last["parser"]["step"] == "installed"
            last[repo] = change["to"]
    assert set(last) == set(names) and all(r["state"] == "done" for r in last.values())
    assert not cli("run", plan_id)["changed"]


def parallel_rollback():
    programs()
    pause_points()
    tool, parent = stamped_tool()
    sibling = checkout("sibling")
    ENV.update(SHARED_TAP="tool sibling", DIRTY="sibling")
    plan_id = cli("plan", "tool", "sibling")["id"]
    proc = start(plan_id, "build")
    try:
        await_pause(proc, HOME / "tool")
        assert git(tool, "rev-parse", "HEAD") != parent
        rows = await_status(proc, plan_id, 15, lambda rows: rows[1]["state"] == "void")
        assert rows[0]["step"] == "build" and "dirty" in rows[1]["reason"], rows
    finally:
        resume_tool("tool")
        out, err = proc.communicate(timeout=30)
    assert proc.returncode == 1, (out, err)
    assert all(row["state"] == "void" for row in json.loads(out)["repositories"])
    assert git(tool, "rev-parse", "HEAD") == parent and not git(tool, "status", "--porcelain")
    assert (sibling / "changed").read_text() == "drift\n"
    assert not tagged(tool) and not tagged(sibling) and not calls(["gh", "workflow", "run"])
    assert not calls(["gh", "run", "list"])
    assert "pushing" not in err and "pushed" not in err, err


def parallel_restart():
    programs()
    pause_points()
    names = ("parser", "other")
    ENV.update(SHARED_TAP=" ".join(names), RELEASE_WAIT_LIMIT="90")
    parser = checkout("parser")
    other = checkout("other")
    editor = checkout("editor", 'needs = ["parser"]')
    plan_id = cli("plan", *names, "editor")["id"]
    proc = start(plan_id, "dispatch")
    try:
        for name in names:
            await_pause(proc, HOME / name, timeout=12)
        proc.kill()
        proc.wait(timeout=10)
    finally:
        for name in names:
            resume_tool(name)
        proc.communicate(timeout=30)
    for name in names:
        await_resume(HOME / name)
    # The editor's unreviewed change cannot strand either owned tag.
    (editor / "changed").touch()
    assert tagged(parser) and tagged(other)
    oid = git(remote(other), "rev-parse", "v1.9.10")
    ENV["FAIL_TAP"] = "parser"
    rows = cli("run", plan_id, code=1)["repositories"]
    assert [r["state"] for r in rows] == ["failed", "done", "void"], rows
    assert rows[0]["step"] == "retired" and not tagged(parser)
    assert "dirty" in rows[2]["reason"] and not tagged(editor)
    assert git(remote(other), "rev-parse", "v1.9.10") == oid
    assert len(calls(["gh", "workflow", "run"])) == 2
    assert not cli("run", plan_id, code=1)["changed"]


def watching():
    programs()
    names = ("one", "two", "three", "four")
    for name in names:
        checkout(name)
    ENV.update(SHARED_TAP=" ".join(names), MODE="approval", RELEASE_POLL="1", RELEASE_WAIT_LIMIT="4")
    rows = cli("run", cli("plan", *names)["id"], code=1)["repositories"]
    assert all("still waiting at timeout" in row["reason"] for row in rows), rows
    # Each run is asked for by itself to end the wait, after its cancellation
    # and at most once at first, while the shared list is older than the run.
    assert 2 * len(names) <= len(calls(["gh", "run", "view"])) <= 3 * len(names)
    lists = [a for a in calls(["gh", "run", "list"]) if "--workflow" in a]
    certain = 4 * len(names)  # before the tag, the dispatch, the cancellation and the removal
    assert len(lists) <= certain + 2 * 4, len(lists)


def allowance():
    programs()
    names = ("one", "two", "three")
    for name in names:
        checkout(name)
    ENV.update(SHARED_TAP=" ".join(names), RATE="3", RELEASE_WAIT_LIMIT="60")
    plan_id = cli("plan", *names)["id"]
    ran = subprocess.run([EXE, "--json", "run", plan_id], cwd=HOME, env=ENV,
                         capture_output=True, text=True, timeout=60)
    assert ran.returncode == 0, (ran.stdout, ran.stderr)
    assert ran.stderr.count("rate limited until") == 1 and "retrying" not in ran.stderr, ran.stderr
    assert len(calls(["gh", "api", "--include"])) == 1
    since = {}
    for change in cli("changes")["changes"]:
        if change["kind"] == "progress" and change["to"]["since"]:
            since.setdefault(change["id"].split("/")[1], []).append(int(change["to"]["since"]))
    # The wait came off the clock of every job whose reads it held up.
    assert max(times[-1] - times[0] for times in since.values()) >= 2, since
    # A reset too far away ends the run, which a later one takes up again.
    (HOME / "limit").unlink()
    path, row, plan_id = trial("late", "success", RATE="9000", SHARED_TAP="late")
    assert row["state"] == "failed" and tagged(path), row
    assert row["reason"].startswith("rate limited until ") and " UTC" in row["reason"], row
    assert "unknown" not in row["reason"] and "workflow run" not in row["reason"], row
    assert plan_id in row["reason"] and "private" not in row["reason"], row
    del ENV["RATE"]
    assert cli("run", plan_id)["ok"]
    assert len(calls(["gh", "workflow", "run"])) == 4


def held_evidence():
    programs()
    # The run is started again while a read waits for the reset. Reads from
    # before it must not let a second run start beside it.
    ENV.update(RATE="2")
    for name, at in (("during", "/releases/tags/"), ("before", "/git/matching-refs/")):
        path, row, plan_id = trial(name, "retry", RATE_AT=at)
        assert len(published(name)["runs"]) == 1 and tagged(path), row
        (HOME / "limit").unlink()
        ENV.update(MODE="success", RATE_AT="none")
        assert cli("run", plan_id)["ok"]


def refused_dispatch():
    programs()
    path, row, _ = trial("soon", "success", 0, RATE="2", RATE_AT="workflow")
    assert len(calls(["gh", "workflow", "run"])) == 2 and len(published("soon")["runs"]) == 1, row
    (HOME / "limit").unlink()
    path, row, plan_id = trial("late", "success", RATE="9000")
    assert tagged(path) and row["reason"].startswith("rate limited until "), row
    # GitHub answers reads again and still refuses to dispatch.
    (HOME / "limit").unlink()
    ENV.update(RATE="1", RELEASE_RATE_LIMIT="0")
    [row] = cli("run", plan_id, code=1)["repositories"]
    assert tagged(path) and row["reason"].startswith("rate limited until "), row
    del ENV["RATE"], ENV["RELEASE_RATE_LIMIT"]
    assert cli("run", plan_id)["ok"] and len(published("late")["runs"]) == 1


def busy(plan_id, repo, holder, *args):
    before = cli(*args, "status", plan_id)
    calls_before = (HOME / "calls").read_bytes()
    fault = cli(*args, "run", plan_id, code=1)["faults"][0]
    assert fault["code"] == "busy" and repo in fault["message"], fault
    assert holder in fault["message"] and "status" in fault["fix"], fault
    assert cli(*args, "status", plan_id) == before
    assert (HOME / "calls").read_bytes() == calls_before


def reservations():
    import fcntl
    programs()
    pause_points()
    tool, parent = stamped_tool()
    free = checkout("free")
    checkout("ConsumerKit", 'needs = ["tool"]\npublish = "self"')
    owner = cli("plan", "tool")["id"]
    contender = cli("plan", "free", "tool")["id"]
    consumer = cli("plan", "ConsumerKit")["id"]
    other = ("--db", str(HOME / "other.db"))
    another = cli(*other, "plan", "tool")["id"]
    old = Path(ENV["SENDOFF_DB"] + ".run.lock")
    with old.open("a") as legacy:
        fcntl.flock(legacy, fcntl.LOCK_EX | fcntl.LOCK_NB)
        assert cli("run", owner, code=1)["faults"][0]["code"] == "busy"
        assert git(tool, "rev-parse", "HEAD") == parent
    proc = start(owner, "gate")
    try:
        await_pause(proc)
        stamp = git(tool, "rev-parse", "HEAD")
        assert stamp != parent
        for plan_id in (contender, owner, consumer):
            busy(plan_id, "tool", owner)
        busy(another, "tool", owner, *other)
        assert git(tool, "rev-parse", "HEAD") == stamp and not tagged(free)
        assert "free" not in (HOME / "steps").read_text()
        with old.open("a") as legacy:
            try:
                fcntl.flock(legacy, fcntl.LOCK_EX | fcntl.LOCK_NB)
                raise AssertionError("an older sendoff could start")
            except BlockingIOError:
                pass
        proc.kill()
        proc.wait(timeout=10)
        # The paused gate child still exists. Only the parent can own the lock.
        assert cli("run", owner)["ok"]
        assert git(tool, "rev-parse", "HEAD") == stamp
    finally:
        (HOME / "go").touch()
        proc.communicate(timeout=30)
    await_resume(HOME)
    # Refusal is symmetric. A consumer already using the tool protects it
    # against a publisher from another store, even without a shared checkout.
    proc = start(consumer, "gate")
    try:
        await_pause(proc)
        busy(another, "tool", consumer, *other)
        busy(consumer, "ConsumerKit", consumer)
    finally:
        (HOME / "go").touch()
        out, err = proc.communicate(timeout=30)
    assert proc.returncode == 0, (out, err)


def give_up():
    programs()
    pause_points()
    names = ("lib", "red", "slow", "user")
    ENV.update(RED="red", SHARED_TAP="lib slow user guest", RELEASE_WAIT_LIMIT="90")
    lib = checkout("lib")
    checkout("red")
    checkout("slow")
    checkout("user", 'needs = ["lib"]')
    checkout("guest", 'needs = ["lib"]')
    plan_id = cli("plan", *names)["id"]
    other = ("--db", str(HOME / "other.db"))
    rival, stuck, failed = (cli(*other, "plan", name)["id"] for name in ("lib", "slow", "red"))
    guest = cli("plan", "guest")["id"]
    proc = start(plan_id, "dispatch")
    try:
        for name in ("lib", "slow"):
            await_pause(proc, HOME / name)
        busy(guest, "lib", plan_id)
        resume_tool("lib")
        # Released, but the gate of its dependent in this run used it. Others
        # may use it as well and nobody may replace it.
        await_pause(proc, HOME / "user")
        busy(rival, "lib", plan_id, *other)
        assert cli("run", guest)["ok"]
        resume_tool("user")
        await_status(proc, plan_id, 30, lambda rows: rows[-1]["step"] == "installed")
        commit(lib, "More")
        sync(lib)
        until = time.monotonic() + 10
        newer = cli(*other, "plan", "lib")
        assert newer["repositories"][0]["to"] == "1.9.11", newer
        # The status can show the last step a moment before the name is free.
        while True:
            ran = subprocess.run([EXE, "--json", *other, "run", newer["id"]], cwd=HOME, env=ENV,
                                 capture_output=True, text=True, timeout=60)
            if "busy" not in ran.stdout or time.monotonic() > until:
                break
            time.sleep(.1)
        assert json.loads(ran.stdout).get("ok"), (ran.stdout, ran.stderr)
        busy(stuck, "slow", plan_id, *other)
        # What failed stays held until the run ends.
        busy(failed, "red", plan_id, *other)
        busy(plan_id, "", plan_id)
    finally:
        for name in names:
            resume_tool(name)
        out, err = proc.communicate(timeout=60)
    states = [row["state"] for row in json.loads(out)["repositories"]]
    assert states == ["done", "failed", "done", "done"], (out, err)


def brew_race():
    programs()
    pause_points()
    checkout("first")
    checkout("second")
    (HOME / "installed").mkdir()
    (HOME / "installed/second").write_text("1.9.9")
    other = ("--db", str(HOME / "other.db"))
    a = cli("plan", "first")["id"]
    b = cli(*other, "plan", "second")["id"]
    first = start(a, "install")
    procs = [first]
    try:
        await_pause(first)
        second = start(b, "", dict(ENV, SENDOFF_DB=other[1]))
        procs.append(second)
        await_status(second, b, 30, lambda rows: rows[0]["step"] == "waiting for Homebrew", *other)
        assert published("second")["version"] == "1.9.10"
        assert "brew list second" not in (HOME / "steps").read_text()
    finally:
        (HOME / "go").touch()
        answers = [proc.communicate(timeout=30) for proc in procs]
    assert all(proc.returncode == 0 for proc in procs), answers
    assert ["waiting for Homebrew" in err for _, err in answers] == [False, True], answers
    steps = (HOME / "steps").read_text()
    assert steps.index("brew --prefix first") < steps.index("brew list second"), steps
    assert "brew update\nbrew upgrade second\n" in steps, steps


def batch_brew():
    programs()
    pause_points()
    names = ("left", "right")
    ENV["SHARED_TAP"] = " ".join(names)
    for name in names:
        checkout(name)
    plan_id = cli("plan", *names)["id"]
    proc = start(plan_id, "install")
    try:
        blocked = lambda rows: [r["repo"] for r in rows if r["step"] == "waiting for Homebrew"]
        waiting = blocked(await_status(proc, plan_id, 20, blocked))
        [held] = set(names) - set(waiting)
        await_pause(proc, HOME / held)
        assert "brew list " + waiting[0] not in (HOME / "steps").read_text()
    finally:
        for name in names:
            resume_tool(name)
        out, err = proc.communicate(timeout=30)
    assert proc.returncode == 0, (out, err)
    steps = (HOME / "steps").read_text()
    assert steps.index("brew --prefix " + held) < steps.index("brew list " + waiting[0]), steps


def batch():
    programs()
    editor = checkout("editor", 'needs = ["parser"]\n')
    checkout("parser")
    other = checkout("other")
    (HOME / "installed").mkdir()
    (HOME / "installed/parser").write_text("1.9.9")
    ENV["RED"] = "parser"
    plan = cli("plan", "editor", "parser", "other")
    result = cli("run", plan["id"], code=1)
    rows = {r["repo"]: r for r in result["repositories"]}
    assert rows["other"]["state"] == "done" and tagged(other), rows
    assert rows["parser"]["state"] == "failed" and "gate" in rows["parser"]["reason"]
    assert rows["editor"]["state"] == "blocked" and "parser" in rows["editor"]["reason"]
    assert not tagged(editor) and "gate editor" not in (HOME / "steps").read_text()
    del ENV["RED"]
    ENV["WRONG_COMMAND"] = "parser"
    failed = cli("run", plan["id"], code=1)
    assert "--version" in str(failed) and "blocked" in str(failed)
    assert not tagged(editor) and "gate editor" not in (HOME / "steps").read_text()
    del ENV["WRONG_COMMAND"]
    resumed = cli("run", plan["id"])
    assert all(row["state"] == "done" for row in resumed["repositories"])
    assert tagged(editor) and len(calls(["gh", "workflow", "run"])) == 3
    steps = (HOME / "steps").read_text()
    assert steps.count("gate other") == 1 and steps.count("brew upgrade parser") == 1
    assert steps.index("brew upgrade parser") < steps.index("brew --prefix parser") < steps.index("gate editor")
    assert len(calls(["gh", "release", "edit"])) == 3


def verify():
    programs()
    path = checkout("tool")
    plan_id = cli("plan", "tool")["id"]
    for mode, hint in [("wrongformula", "version"), ("wrongurl", "outside"),
                       ("download", "download"), ("digest", "SHA-256"),
                       ("archive", "contain"), ("thin", "lipo"), ("adhoc", "Developer ID"),
                       ("team", "team"), ("unsigned", "signature"), ("brew", "brew install")]:
        ENV["MODE"] = mode
        failed = cli("run", plan_id, code=1)
        row = failed["repositories"][0]
        assert hint in row["reason"] and tagged(path), (mode, row)
        assert "private output" not in str(failed)
        assert not (HOME / "installed/tool").exists()
    ENV["MODE"] = "success"
    assert cli("run", plan_id)["ok"]
    assert len(calls(["gh", "workflow", "run"])) == len(calls(["gh", "release", "edit"])) == 1
    assert not calls(["gh", "release", "delete"])
    assert (HOME / "steps").read_text().count("brew install tool") == 2


def migration():
    programs()
    first = checkout("first")
    later = checkout("later", 'needs = ["first"]')
    (later / "sendoff.toml").unlink()
    legacy = later / "packaging/release.sh"
    executable(legacy, 'exit 3')
    assert 'publish' not in (first / "packaging/release.sh").read_text()
    assert cli("check", cwd=first)["publish"] == "tap"
    alone = cli("plan", "first")
    assert alone["order"] == ["first"]
    assert cli("run", alone["id"])["ok"]
    assert tagged(first) and not tagged(later) and legacy.read_text().endswith("exit 3\n")
    assert cli("plan", "later")["order"] == []
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert "later" not in (HOME / "steps").read_text()


def contract_identity():
    programs()
    ignored = checkout("ignored")
    git(ignored, "rm", "-q", "--cached", "sendoff.toml")
    (ignored / ".git/info/exclude").write_text("sendoff.toml\n")
    git(ignored, "commit", "-qm", "Untrack contract")
    sync(ignored)
    two = checkout("double")
    git(two, "config", "--add", "remote.origin.url", str(remote(ignored)))
    different = checkout("pushurl")
    git(different, "config", "remote.origin.pushurl", str(remote(ignored)))
    hidden = checkout("hidden")
    git(hidden, "update-index", "--assume-unchanged", "sendoff.toml")
    (hidden / "sendoff.toml").write_text('publish = "self"\n')
    checkout("dependent", 'needs = ["ignored"]')
    checkout("transitive", 'needs = ["dependent"]')
    result = cli("plan", "double", "pushurl", "hidden", "transitive", "dependent", "ignored")
    rows = {r["repo"]: r for r in result["repositories"]}
    assert not result["order"], result
    for name in ("double", "pushurl"):
        assert "destination" in rows[name]["reason"], rows[name]
    for name in ("hidden", "ignored"):
        assert "tracked" in rows[name]["reason"], rows[name]
    for name, blocked in (("dependent", "ignored"), ("transitive", "dependent")):
        assert blocked in rows[name]["reason"], rows[name]
    assert str(remote(ignored)) not in str(cli("db", "export"))
    assert not (HOME / "steps").exists()


def drift():
    programs()
    path = checkout("alpha")
    checkout("beta")
    saved = cli("plan", "alpha", "beta")
    ENV["DIRTY"] = "alpha"
    result = cli("run", saved["id"], code=1)
    assert "dirty" in str(result) and all(r["state"] == "void" for r in result["repositories"])
    assert not tagged(path) and "beta" not in (HOME / "steps").read_text()
    del ENV["DIRTY"]
    ENV["DIRTY_BUILD"] = "beta"
    second = cli("plan", "beta")
    answer = cli("run", second["id"], code=1)
    assert "dirty" in str(answer) and answer["repositories"][0]["state"] == "void", answer
    assert not calls(["gh", "workflow", "run"])


def changed_contract():
    programs()
    for name in ("missing", "edited", "invisible"):
        path = checkout(name)
        saved = cli("plan", name)
        if name == "missing":
            (path / "sendoff.toml").unlink()
        else:
            if name == "invisible":
                git(path, "update-index", "--assume-unchanged", "sendoff.toml")
            (path / "sendoff.toml").write_text('archs = "arm64"\n')
        row = cli("run", saved["id"], code=1)["repositories"][0]
        assert row["state"] == "void" and name in row["reason"], row
        assert not tagged(path)
    assert not (HOME / "steps").exists()


def patient():
    programs()
    path, row, _ = trial("queued", "transient", 0, RELEASE_WAIT_LIMIT="30")
    assert tagged(path) and row["run"] == "9000000001"
    assert published("queued")["reading"] >= 7
    path, row, _ = trial("failed", "unreadable", RELEASE_WAIT_LIMIT="30")
    assert not tagged(path) and "gh run view" in row["reason"]
    reads = [a for a in calls(["gh", "api"]) if "/jobs" in a[2]]
    assert len(reads) == 5 and "private output" not in str(cli("db", "export"))


def progress():
    programs()
    ENV.update(TEST_ARCHS="arm64", DEPENDS="depends_on arch: :arm64")
    checkout("native", 'archs = "arm64"')
    saved = cli("plan", "native")
    ran = subprocess.run([EXE, "run", saved["id"], "--json"], cwd=HOME, env=ENV,
                         capture_output=True, text=True, timeout=60)
    assert ran.returncode == 0, (ran.stdout, ran.stderr)
    assert json.loads(ran.stdout)["ok"] and len(ran.stdout.splitlines()) == 1
    assert "greenlight run ./gate.sh" in ran.stderr and "waiting for https://" in ran.stderr, ran.stderr
    assert "brew install" in ran.stderr and "--version" in ran.stderr
    assert "private output" not in ran.stdout + ran.stderr + str(cli("db", "export"))
    [sent] = calls(["gh", "workflow", "run"])
    assert sent[-2:] == ["-f", "archs=arm64"], sent


def rejected():
    programs()
    path, row, plan_id = trial("rejected", "rejected", RELEASE_WAIT_LIMIT="0")
    assert not tagged(path) and row["reason"] == "GitHub rejected the release.yml dispatch", row
    assert not cli("run", plan_id, code=1)["changed"]
    # With real intervals a list from before the dispatch is still at hand.
    accepted, row, _ = trial("accepted", "accepted", 0, RELEASE_POLL="30", RELEASE_WAIT_LIMIT="2")
    assert tagged(accepted) and row["run"] == "9000000001"
    # The last look before removing the tag is as fresh. It finds a run
    # that nobody can yet tell is not this release's.
    hidden, row, _ = trial("hidden", "hidden")
    assert tagged(hidden) and "cannot be excluded" in row["reason"], row
    assert len(calls(["gh", "workflow", "run"])) == 3
    assert not calls(["gh", "run", "cancel"])
    assert "private output" not in str(cli("db", "export"))


def unnamed():
    programs()
    # GitHub's reply to the dispatch names the run before its title does.
    path, row, _ = trial("known", "nameless", 75, RELEASE_WAIT_LIMIT="0")
    assert row["run"] == "9000000002" and "runner" in row["reason"] and not tagged(path), row
    assert len(calls(["gh", "run", "cancel"])) == len(calls(["gh", "workflow", "run"])) == 2
    # With that reply lost, a run without a name may be anyone's.
    path, row, plan_id = trial("lost", "unnamed", RELEASE_WAIT_LIMIT="0")
    assert tagged(path) and row["run"] == "" and "has not named run 9000000001" in row["reason"], row
    assert "workflow run" not in row["reason"] and plan_id in row["reason"], row
    assert cli("run", plan_id, code=1)["repositories"][0] == row
    data = published("lost")
    # Another run got this title first. Ours may still be the untitled one.
    twin = dict(data["runs"][0], databaseId=9000000000, displayTitle="lost v1.9.10",
                status="completed", conclusion="failure")
    (HOME / "lost.json").write_text(json.dumps(dict(data, runs=[twin, *data["runs"]])))
    [row] = cli("run", plan_id, code=1)["repositories"]
    assert tagged(path) and row["run"] == "" and "has not named" in row["reason"], row
    data["runs"][0]["displayTitle"] = "lost v1.9.10"
    (HOME / "lost.json").write_text(json.dumps(data))
    ENV["MODE"] = "success"
    [row] = cli("run", plan_id)["repositories"]
    assert row["run"] == "9000000001" and len(calls(["gh", "workflow", "run"])) == 3, row


def preflight():
    programs()
    invalid = checkout("bad_name")
    assert "release.yml" in cli("check", cwd=invalid, code=1)["error"]
    assert "release.yml" in cli("plan", "bad_name")["repositories"][0]["reason"]
    path = checkout("good")
    plan_id = cli("plan", "good")["id"]
    (BIN / "codesign").unlink()
    got = cli("run", plan_id, code=1)
    assert "codesign" in str(got) and not tagged(path), got
    assert not (HOME / "steps").exists() and not calls(["gh", "workflow", "run"])
    assert "codesign" in str(cli("doctor"))


def reject_push():
    programs()
    ENV["GIT_TRACE2_EVENT"] = str(HOME / "trace")
    path = checkout("tool", 'version_file = "moon.mod"')
    (path / "moon.mod").write_text('name = "tool"\nversion = "1.9.9"\n')
    git(path, "add", "moon.mod")
    original = commit(path, "Keep a stamp")
    sync(path)
    executable(remote(path) / "hooks/update", r'''
case "$1" in refs/tags/*) test -e "$TEST_WORLD/allow" ;; esac
''')
    plan_id = cli("plan", "tool")["id"]
    result = cli("run", plan_id, code=1)
    assert "rejected the push" in str(result) and not tagged(path), result
    assert not calls(["gh", "workflow", "run"])
    assert git(remote(path), "rev-parse", "HEAD") == original
    head = git(path, "rev-parse", "HEAD")
    assert head != original and git(path, "rev-parse", "HEAD^") == original
    assert head in result["repositories"][0]["reason"], result
    publication("tool", tag="v1.10.0", body="Published elsewhere")
    [row] = cli("run", plan_id, code=1)["repositories"]
    assert "v1.10.0" in row["reason"] and head in row["reason"], row
    assert git(path, "rev-parse", "HEAD") == head
    publication("tool")
    (HOME / "allow").touch()
    assert cli("run", plan_id)["ok"]
    rejected, retried = traced_pushes()
    ref = "refs/tags/v1.9.10"
    assert rejected[-1] == retried[-1] == git(remote(path), "rev-parse", ref) + ":" + ref
    assert git(remote(path), "rev-parse", "HEAD") == head
    assert git(remote(path), "rev-parse", "v1.9.10^{}") == head
    assert (HOME / "steps").read_text().count("gate tool") == 1


def store_faults():
    import sqlite3
    bad = HOME / "bad.db"
    bad.write_text("not a database")
    error = cli("--db", str(bad), "status", code=3)
    assert error["faults"][0]["code"] == "bad_store"
    assert cli("changes", "--since", "xyz", code=2)["faults"][0]["code"] == "usage"
    fresh = HOME / "newer.db"
    cli("--db", str(fresh), "db", "export")
    store = sqlite3.connect(fresh)
    store.execute("PRAGMA user_version=9999")
    store.close()
    error = cli("--db", str(fresh), "run", "old-plan", code=4)
    assert error["faults"][0]["code"] == "store_newer"
    store = sqlite3.connect(fresh)
    assert store.execute("PRAGMA user_version").fetchone() == (9999,)
    store.close()
    assert not (HOME / "steps").exists()


def publishing():
    programs()
    pause_points()
    ENV.update(MODE="propagating", PRIVATE="tool", RELEASE_WAIT_LIMIT="30")
    path = checkout("tool", 'publish = "self"')
    plan_id = cli("plan", "tool")["id"]
    interrupt(plan_id, "self", "publish")
    assert tagged(path) and published("tool")["self"] == "v1.9.10"
    assert cli("run", plan_id)["ok"]
    assert len(calls(["gh", "release", "create"])) == 1
    assert not calls(["gh", "workflow", "run"])
    assert not calls(["gh", "release", "delete"])


def target_origin():
    programs()
    ENV["GH_REPO"] = "unrelated/owned"
    checkout("owned")
    saved = cli("plan", "owned")
    dump = str(cli("db", "export"))
    assert saved["order"] == ["owned"] and "unrelated" not in dump, dump[:500]
    del ENV["GH_REPO"]
    for owner in ("tools", "elsewhere"):
        path = checkout(owner)
        # Git rewrites this local alias to our bare directory. Neither
        # direction has a network transport, including on a failed test.
        alias = "standin:" + owner + "/"
        git(path, "config", f"url.{HOME}/.insteadOf", alias)
        git(path, "remote", "set-url", "origin", alias + path.name + ".git")
        assert git(path, "remote", "get-url", "--push", "origin") == str(remote(path))
    plan = cli("plan", "tools", "elsewhere")
    assert plan["order"] == ["tools"], plan
    assert "origin" in plan["repositories"][1]["reason"]
    assert not calls(["gh", "workflow", "run"])


def source_retry():
    programs()
    for phase in ("active", "green", "released"):
        path, row, _ = trial(phase, "retry", 0, SOURCE=phase)
        assert row["run"] == "9000000002" and tagged(path), row
        assert len(published(phase)["runs"]) == 2
    path, row, plan_id = trial("twice", "starved", 75, SOURCE="released")
    assert tagged(path) and "runner" in row["reason"], row
    assert not cli("run", plan_id, code=75)["changed"]
    assert len(calls(["gh", "workflow", "run"])) == 8


def mirror():
    programs()
    path, row, plan_id = trial("tool", "mirror", 0)
    assert tagged(path) and row["state"] == "done", row
    assert "mirror" in row["warning"] and row["run"] in row["warning"], row
    assert cli("status", plan_id)["repositories"] == [row]
    assert not cli("run", plan_id)["changed"]
    assert len(calls(["gh", "workflow", "run"])) == 1
    steps = (HOME / "steps").read_text()
    assert steps.index("verified") < steps.index("brew install tool"), steps
    assert (HOME / "installed/tool").read_text() == "1.9.10"
    assert published("tool")["body"] == "Improve help"


def tagged_drift():
    programs()
    pause_points()
    for name, point, step, code in [("locked", "tagged", "tag", 0),
                                    ("dead", "dispatch", "dispatch", 1)]:
        path = checkout(name)
        push_points(path)
        head = git(path, "rev-parse", "HEAD")
        plan_id = cli("plan", name)["id"]
        interrupt(plan_id, point, step)
        later = commit(path, "Later work")
        sync(path)
        ENV["MODE"] = "code" if code else "success"
        row = cli("run", plan_id, code=code)["repositories"][0]
        assert row["step"] == ("retired" if code else "installed"), row
        assert tagged(path) == (not code), row
        assert git(path, "rev-parse", "HEAD") == git(remote(path), "rev-parse", "HEAD") == later
        if not code:
            assert git(remote(path), "rev-parse", "v1.9.10^{}") == head
        nxt = cli("plan", name)["repositories"][0]
        assert nxt["from"] == ("1.9.9" if code else "1.9.10"), nxt
        assert len(nxt["commits"]) == (2 if code else 1), nxt
    assert len(calls(["gh", "workflow", "run"])) == 2
    ENV["MODE"] = "success"
    for name, point, step in [("rival", "tagged", "tag"), ("lost", "dispatch", "dispatch")]:
        path = checkout(name)
        push_points(path)
        plan_id = cli("plan", name)["id"]
        interrupt(plan_id, point, step)
        origin = remote(path)
        tag = "v1.9.10"
        ours = git(origin, "rev-parse", tag)
        git(origin, "update-ref", "-d", "refs/tags/" + tag, ours)
        if name == "rival":
            git(origin, "tag", "-a", tag, "-m", "Another machine", "HEAD")
            theirs = git(origin, "rev-parse", tag)
            assert theirs != ours and git(origin, "rev-parse", tag + "^{}") == git(path, "rev-parse", "HEAD")
        row = cli("run", plan_id, code=1)["repositories"][0]
        assert row["state"] == "void" and tag in row["reason"], row
        if name == "rival":
            assert "another release" in row["reason"] and git(origin, "rev-parse", tag) == theirs
        else:
            assert "lost" in row["reason"] and not tagged(path)
            assert published(name)["runs"][0]["status"] == "queued"
    assert len(calls(["gh", "workflow", "run"])) == 3


def publisher_drift():
    programs()
    pause_points()
    path = checkout("tool", 'publish = "self"')
    push_points(path)
    plan_id = cli("plan", "tool")["id"]
    interrupt(plan_id, "tagged", "tag")
    tagged_head = git(path, "rev-parse", "HEAD")
    ENV["DIRTY_BUILD"] = "tool"
    row = cli("run", plan_id, code=1)["repositories"][0]
    assert row["state"] == "failed" and "clean checkout" in row["reason"], row
    steps = (HOME / "steps").read_text()
    assert steps.count("build tool") == 2 and "publish tool" not in steps
    assert (path / "changed").read_text() == "change\n" and tagged(path)
    del ENV["DIRTY_BUILD"]
    (path / "changed").unlink()
    executable(path / "packaging/release.sh", 'echo wrong >> "$HOME/steps"')
    commit(path, "Another version")
    sync(path)
    row = cli("run", plan_id, code=1)["repositories"][0]
    assert row["state"] == "failed" and tagged_head in row["reason"], row
    assert "wrong" not in (HOME / "steps").read_text() and tagged(path)


def executing():
    programs()
    path, row, _ = trial("warming", "warming", 0, RELEASE_WAIT_LIMIT="30")
    assert tagged(path) and row["state"] == "done"
    path, row, _ = trial("slow", "slow", 0, RELEASE_WAIT_LIMIT="0", RELEASE_EXECUTION_LIMIT="30")
    assert tagged(path) and row["state"] == "done"
    for mode in ("running", "afterlost", "late"):
        path, row, plan_id = trial(mode, mode, RELEASE_EXECUTION_LIMIT="0")
        assert row["step"] == "executing" and tagged(path) and "keeping tag" in row["reason"], row
        assert row["run"] in row["reason"] and row["state"] == "failed", row
        assert len(published(mode)["runs"]) == (2 if mode == "afterlost" else 1)
        ENV["MODE"] = "success"
        assert cli("run", plan_id)["ok"]
    assert not calls(["gh", "run", "cancel"])
    assert len(calls(["gh", "workflow", "run"])) == 6


def dispatch_adoption():
    programs()
    path = checkout("native", 'archs = "arm64"')
    ENV.update(TEST_ARCHS="arm64", DEPENDS="depends_on arch: :arm64", MODE="absent",
               RELEASE_WAIT_LIMIT="0")
    plan_id = cli("plan", "native")["id"]
    failed = cli("run", plan_id, code=1)["repositories"][0]
    [sent] = calls(["gh", "workflow", "run"])
    assert sent[-2:] == ["-f", "archs=arm64"]
    assert " ".join(sent) in failed["reason"] and plan_id in failed["reason"], failed
    assert "confirm" in failed["reason"] and tagged(path)
    assert cli("run", plan_id, code=1)["repositories"][0] == failed
    assert len(calls(["gh", "workflow", "run"])) == 1
    ENV["MODE"] = "success"
    subprocess.run([BIN / "gh", *sent[1:]], cwd=path, env=ENV, check=True, capture_output=True)
    result = cli("run", plan_id)
    assert result["ok"] and result["repositories"][0]["run"] == "9000000001"
    assert len(calls(["gh", "workflow", "run"])) == 2 and len(published("native")["runs"]) == 1
    assert (HOME / "steps").read_text().count("gate native") == 1


def preserve_red():
    programs()
    for name in ("dirty", "moved", "pushed", "shared"):
        path = checkout(name, 'version_file = "VERSION"')
        (path / "VERSION").write_text("1.9.9\n")
        git(path, "add", "VERSION")
        before = commit(path, "Track the stamp")
        sync(path)
        ENV.update(RED=name, DURING_GATE=name)
        plan_id = cli("plan", name)["id"]
        row = cli("run", plan_id, code=1)["repositories"][0]
        gated = (HOME / "steps").read_text().split()[-1]
        assert "git status" in row["reason"] and gated in row["reason"], row
        assert git(path, "rev-parse", "HEAD^" if name == "moved" else "HEAD") == gated
        assert git(remote(path), "rev-parse", "HEAD") == (gated if name == "pushed" else before)
        if name == "shared":
            assert git(remote(path), "rev-parse", "refs/review/stamp") == gated
        assert (path / "VERSION").read_text() == "1.9.10\n" + ("work\n" if name == "dirty" else "")
        assert not tagged(path)
    assert not calls(["gh", "workflow", "run"])


def staged_rollback(name):
    path = checkout(name, 'version_file = "VERSION"')
    (path / "VERSION").write_text("1.9.9\n")
    git(path, "add", "VERSION")
    base = commit(path, "Track a version")
    sync(path)
    executable(path / ".git/hooks/post-index-change", r'''
if [ "$(git rev-parse HEAD)" != "$BASE" ] && [ "$(cat VERSION)" = "1.9.9" ]; then
    "$TEST_WORLD/pause" rollback
fi
''')
    ENV.update(RED=name, BASE=base)
    plan_id = cli("plan", name)["id"]
    interrupt(plan_id, "rollback", "rollback")
    head = git(path, "rev-parse", "HEAD")
    assert git(path, "write-tree") == git(path, "rev-parse", base + "^{tree}")
    assert git(path, "rev-parse", "HEAD^") == base and not tagged(path)
    del ENV["RED"]
    return path, plan_id, head, base


def rollback_restart():
    programs()
    pause_points()
    path, plan_id, head, base = staged_rollback("tool")
    executable(path / ".git/hooks/reference-transaction", r'''
if [ "$1" = committed ]; then
    while read -r old new ref; do
        if [ "$ref" = refs/heads/main ] && [ "$new" = "$BASE" ]; then
            "$TEST_WORLD/pause" rolled_back
        fi
    done
fi
''')
    interrupt(plan_id, "rolled_back", "rollback")
    assert git(path, "rev-parse", "HEAD") == base and git(path, "status", "--porcelain") == ""
    assert cli("run", plan_id)["ok"]
    assert git(remote(path), "rev-parse", "HEAD") == head
    assert (HOME / "steps").read_text().count("gate tool " + head) == 2

    path, plan_id, head, base = staged_rollback("edited")
    (path / "VERSION").write_text("work in progress\n")
    row = cli("run", plan_id, code=1)["repositories"][0]
    assert row["state"] == "void" and "dirty" in row["reason"], row
    assert git(path, "rev-parse", "HEAD") == head and not tagged(path)
    assert git(path, "write-tree") == git(path, "rev-parse", base + "^{tree}")
    assert (path / "VERSION").read_text() == "work in progress\n"
    assert (HOME / "steps").read_text().count("gate edited") == 1


def tap_update():
    programs()
    (HOME / "installed").mkdir()
    (HOME / "installed/tool").write_text("1.9.9")
    path, row, plan_id = trial("tool", "stale")
    assert tagged(path) and "brew update" in row["reason"], row
    assert (HOME / "installed/tool").read_text() == "1.9.9"
    assert "brew upgrade" not in (HOME / "steps").read_text()
    del ENV["MODE"]
    assert cli("run", plan_id)["ok"]
    steps = (HOME / "steps").read_text()
    assert "brew update\nbrew upgrade tool\n" in steps and steps.count("brew upgrade") == 1
    assert len(calls(["gh", "workflow", "run"])) == 1
    assert (HOME / "installed/tool").read_text() == "1.9.10"


def tap_lag():
    programs()
    (HOME / "installed").mkdir()
    steps = lambda: (HOME / "steps").read_text()
    # An installed tool, whose upgrade to nothing new succeeds, and a new one.
    for lag, name in ((2, "known"), (5, "fresh")):
        if name == "known":
            (HOME / "installed/known").write_text("1.9.9")
        (HOME / "refreshed").unlink(missing_ok=True)
        path, row, plan_id = trial(name, "success", BREW_LAG=str(lag), RELEASE_BREW_LIMIT="0")
        assert tagged(path) and "Homebrew does not offer 1.9.10 yet" in row["reason"], row
        assert plan_id in row["reason"] and "--version" not in row["reason"], row
        assert f"brew upgrade {name}" not in steps() and f"brew install {name}" not in steps()
        del ENV["RELEASE_BREW_LIMIT"]
        assert cli("run", plan_id)["ok"] and (HOME / "installed" / name).read_text() == "1.9.10"
        assert steps().count("brew update") == lag + 1, steps()
    assert len(calls(["gh", "workflow", "run"])) == 2


def replan():
    programs()
    checkout("editor", 'needs = ["parser"]')
    parser = checkout("parser", 'after = "scoop"')
    ENV["RED"] = "editor"
    original = cli("plan", "editor", "parser")
    first = cli("run", original["id"], code=1)
    assert [r["state"] for r in first["repositories"]] == ["done", "failed"]
    old = git(remote(parser), "rev-parse", "v1.9.10")
    del ENV["RED"]
    next_plan = cli("plan", "editor", "parser")
    assert next_plan["order"] == ["editor"], next_plan
    [prereq, consumer] = next_plan["repositories"]
    assert "after" not in prereq
    assert prereq["from"] == prereq["to"] == "1.9.10" and "published" in prereq["reason"]
    assert not consumer["reason"]
    assert cli("plan", "parser@1.9.10", "editor")["order"] == ["editor"]
    assert not cli("plan", "editor", "parser@2.0.0")["order"]
    ENV["MODE"] = "draft"
    draft = cli("plan", "editor", "parser")
    assert not draft["order"] and "no public release" in str(draft), draft
    hidden = cli("run", next_plan["id"], code=1)["repositories"]
    assert [r["state"] for r in hidden] == ["failed", "blocked"], hidden
    assert "no longer public" in hidden[0]["reason"] and "parser" in hidden[1]["reason"]
    assert (HOME / "steps").read_text().count("gate editor") == 1
    assert len(calls(["gh", "workflow", "run"])) == 1
    ENV["MODE"] = "wrongformula"
    assert not cli("plan", "editor", "parser")["order"]
    blocked = cli("run", next_plan["id"], code=1)
    assert [r["state"] for r in blocked["repositories"]] == ["failed", "blocked"]
    assert len(calls(["gh", "workflow", "run"])) == 1
    del ENV["MODE"]
    (HOME / "installed/parser").unlink()
    (BIN / "parser").unlink()
    result = cli("run", next_plan["id"])
    assert all(r["state"] == "done" for r in result["repositories"]), result
    assert git(remote(parser), "rev-parse", "v1.9.10") == old
    assert len(calls(["gh", "workflow", "run"])) == 2
    steps = (HOME / "steps").read_text()
    assert steps.count("gate parser") == 1 and steps.count("brew install parser") == 2
    assert steps.count("scoop parser") == 1
    assert steps.rindex("brew --prefix parser") < steps.rindex("gate editor")


def dead_base():
    programs()
    checkout("editor", 'needs = ["parser"]')
    saved = cli("plan", "editor")
    (HOME / "editor.prior").unlink()
    [row] = cli("run", saved["id"], code=1)["repositories"]
    assert "no public release" in row["reason"] and not (HOME / "steps").exists(), row
    (HOME / "editor.prior").write_text("v1.9.9")
    path = checkout("parser")
    git(path, "tag", "v1.9.10")
    sync(path)
    publication("parser", tap_tag="v1.9.10")
    result = cli("plan", "editor", "parser")
    assert not result["order"] and "parser" in result["repositories"][1]["reason"], result
    commit(path, "Later work")
    sync(path)
    plan = cli("plan", "parser")
    assert not plan["order"] and "public" in plan["repositories"][0]["reason"], plan
    assert tagged(path) and not calls(["gh", "workflow", "run"])


def publication(name, **fields):
    (HOME / (name + ".json")).write_text(json.dumps(dict(runs=[], **fields)))


def missing_tag(spec, tag):
    plan = cli("plan", spec)
    [row] = plan["repositories"]
    assert not plan["order"] and not row["to"] and not row["commits"], plan
    why = row["reason"]
    assert "public" in why and tag in why and "origin" in why and "tag" in why, why
    return why


def formula_ahead():
    programs()
    path = checkout("parser")
    publication("parser", formula='version "1.10.0"\n')
    for spec in ("parser", "parser@1.9.9", "parser@1.9.11", "parser@1.10.0", "parser@2.0.0"):
        why = missing_tag(spec, "v1.10.0")
        assert "find" in why and "commit" in why, why
    ENV["MODE"] = "draft"
    head = git(path, "rev-parse", "HEAD")
    publication("parser", formula='version "1.10.0"\n', tag="v1.10.0", body="Draft",
                source=f"Source https://github.com/tools/parser/commit/{head}\n")
    assert head not in missing_tag("parser", "v1.10.0")
    assert not calls(["gh", "release", "download"])
    assert git(remote(path), "tag", "--list") == "v1.9.9"
    assert not (HOME / "steps").exists()


def release_ahead():
    programs()
    path = checkout("tool", tag="v0.1.263", titles=("Already out", "Still new"))
    head = git(path, "rev-parse", "HEAD^")
    tag = "v0.1.264"
    publication("tool", tag=tag, formula='version "0.1.263"\n', body="Released",
                source=f"Source https://github.com/tools/tool/commit/{head}\n")
    why = missing_tag("tool", tag)
    assert f"git push origin {head}:refs/tags/{tag}" in why, why
    assert git(remote(path), "tag", "--list") == "v0.1.263"
    publication("tool", tag=tag, body="Released",
                source=f"Source https://github.com/tools/other/commit/{head}\n")
    why = missing_tag("tool@0.1.264", tag)
    assert "find" in why and head not in why, why
    git(remote(path), "update-ref", "refs/tags/" + tag, head)
    [row] = cli("plan", "tool")["repositories"]
    assert (row["from"], row["to"], row["notes"]) == ("0.1.264", "0.1.265", "Still new"), row


def source_ahead():
    programs()
    path = checkout("own", 'publish = "self"', tag="")
    publication("own", self="v2.0.0", body="Signed archive")
    why = missing_tag("own", "v2.0.0")
    assert "find" in why and "commit" in why, why
    git(remote(path), "update-ref", "refs/tags/v2.0.0", git(path, "rev-parse", "HEAD^"))
    assert cli("plan", "own")["repositories"][0]["to"] == "2.0.1"


def unreadable_tap():
    programs()
    checkout("new", tag="")
    assert cli("plan", "new")["repositories"][0]["to"] == "0.0.1"
    for fault in ("refs", "formula", "malformed", "empty", "no_reply"):
        publication("new", unreadable=fault)
        plan = cli("plan", "new")
        assert not plan["order"] and "public" in plan["repositories"][0]["reason"], (fault, plan)
        assert "private output" not in str(plan)
    publication("new", formula='version "1.0.0"\nversion "2.0.0"\n')
    assert not cli("plan", "new")["order"]


def stamped_tool():
    path = checkout("tool", 'version_file = "VERSION"')
    (path / "VERSION").write_text("1.9.9\n")
    git(path, "add", "VERSION")
    before = commit(path, "Track the version")
    sync(path)
    return path, before


def before_version():
    programs()
    path, before = stamped_tool()
    saved = cli("plan", "tool")
    publication("tool", formula='version "1.9.10"\n')
    [row] = cli("run", saved["id"], code=1)["repositories"]
    assert "v1.9.10" in row["reason"] and "public" in row["reason"], row
    assert git(path, "rev-parse", "HEAD") == before and (path / "VERSION").read_text() == "1.9.9\n"
    assert not (HOME / "steps").exists() and not tagged(path)


def published_during(point):
    programs()
    pause_points()
    path, before = stamped_tool()
    saved = cli("plan", "tool")
    proc = start(saved["id"], point)
    try:
        await_pause(proc)
        stamp = git(path, "rev-parse", "HEAD")
        assert stamp != before and (path / "VERSION").read_text() == "1.9.10\n"
        publication("tool", tag="v1.10.0", body="Published elsewhere")
    finally:
        (HOME / "go").touch()
        out, err = proc.communicate(timeout=30)
    [row] = json.loads(out)["repositories"]
    assert proc.returncode == 1 and "v1.10.0" in row["reason"] and "public" in row["reason"], (row, err)
    assert ("build tool" in (HOME / "steps").read_text()) == (point == "build")
    assert not tagged(path) and not calls(["gh", "workflow", "run"])
    assert git(path, "rev-parse", "HEAD") == before, row
    assert git(path, "status", "--porcelain") == "" and (path / "VERSION").read_text() == "1.9.9\n"
    missing_tag("tool", "v1.10.0")
    publication("tool")
    assert cli("run", saved["id"])["ok"]
    assert git(remote(path), "rev-parse", "HEAD") == stamp
    assert (HOME / "steps").read_text().count("gate tool") == 1


def before_build():
    published_during("gate")


def before_push():
    published_during("build")


def newer_after_tag():
    programs()
    pause_points()
    for name, config in [("shared", ""), ("own", 'publish = "self"')]:
        path = checkout(name, config)
        push_points(path)
        plan_id = cli("plan", name)["id"]
        interrupt(plan_id, "tagged", "tag")
        oid = git(remote(path), "rev-parse", "v1.9.10")
        publication(name, tag="v1.10.0", body="A later release")
        [row] = cli("run", plan_id, code=1)["repositories"]
        assert "v1.10.0" in row["reason"] and "public" in row["reason"], row
        assert git(remote(path), "rev-parse", "v1.9.10") == oid
        assert (HOME / "steps").read_text().count("build " + name) == 1
    assert not calls(["gh", "workflow", "run"]) and not calls(["gh", "release", "create"])


def tap_tag_ahead():
    programs()
    checkout("tool")
    publication("tool", tap_tag="v1.10.0")
    for spec in ("tool", "tool@1.10.0", "tool@2.0.0"):
        plan = cli("plan", spec)
        [row] = plan["repositories"]
        why = row["reason"]
        assert not plan["order"] and not row["to"] and not row["commits"], plan
        assert "tool-v1.10.0" in why and "origin" in why, why
        assert "is public" not in why and "git push" not in why, why
    assert calls(["gh", "api", "repos/tools/homebrew-tap/git/matching-refs/tags/tool-v"])
    assert not any("/releases?" in c[2] for c in calls(["gh", "api"]))
    assert not calls(["gh", "release", "download"])


def resume_tap_tag():
    programs()
    pause_points()
    for name, config in [("shared", ""), ("own", 'publish = "self"')]:
        path = checkout(name, config)
        push_points(path)
        plan_id = cli("plan", name)["id"]
        interrupt(plan_id, "tagged", "tag")
        oid = git(remote(path), "rev-parse", "v1.9.10")
        publication(name, tap_tag="v1.10.0")
        [row] = cli("run", plan_id, code=1)["repositories"]
        assert name + "-v1.10.0" in row["reason"] and "is public" not in row["reason"], row
        publication(name, tap_tag="v1.9.10")
        assert cli("run", plan_id)["ok"]
        assert git(remote(path), "rev-parse", "v1.9.10") == oid
    assert len(calls(["gh", "workflow", "run"])) == len(calls(["gh", "release", "create"])) == 1


def dirty_stamp():
    programs()
    path, before = stamped_tool()
    ENV["DIRTY_BUILD"] = "tool"
    saved = cli("plan", "tool")
    [row] = cli("run", saved["id"], code=1)["repositories"]
    stamp = git(path, "rev-parse", "HEAD")
    assert stamp != before and git(path, "rev-parse", "HEAD^") == before
    assert stamp in row["reason"] and "dirty" in row["reason"] and "git status" in row["reason"], row
    assert (path / "changed").read_text() == "change\n" and not tagged(path)


def nights():
    return [json.loads(row["night"]) for row in cli("db", "export")["tables"]["nights"]]


def settled(name, config=""):
    path = checkout(name, config, titles=())
    publication(name, formula='version "1.9.9"\n')
    return path


def nightly_quiet():
    programs()
    settled("still")
    settled("reader", 'needs = ["still"]')
    (ROOT / "notes").mkdir()
    (ROOT / "list.txt").write_text("a file is no checkout")
    view = ROOT / "view"
    view.mkdir()
    (view / ".git").symlink_to(ROOT / "still/.git")
    untracked = checkout("untracked", titles=())
    git(untracked, "rm", "-q", "--cached", "sendoff.toml")
    git(untracked, "commit", "-qm", "Leave")
    preview = cli("nightly", "run", "--dry-run")
    assert sorted(preview["tools"]) == ["reader", "still"], preview
    assert preview["would_release"] == {} == preview["not_released"], preview
    assert preview["ok"] and not preview["changed"] and not nights()
    result = cli("nightly", "run")
    assert result["ok"] and not result["changed"], result
    assert result["released"] == {} == result["not_released"], result
    assert "irreversible" not in result and "undo" not in result, result
    assert not (HOME / "steps").exists() and not calls(["gh", "workflow", "run"])
    assert cli("db", "export")["tables"]["plans"] == []
    status = cli("nightly", "status")
    assert not status["on"] and status["last"]["ok"] and status["last"]["ended"], status


def nightly_release():
    programs()
    checkout("still")
    assert cli("run", cli("plan", "still")["id"])["ok"]
    before = (cli("db", "export"), (HOME / "steps").read_text())
    parser = checkout("parser")
    editor = checkout("editor", 'needs = ["parser", "still"]')
    dirty = checkout("dirty")
    (dirty / "untracked").write_text("work")
    leaning = checkout("leaning", 'needs = ["dirty"]')
    preview = cli("nightly", "run", "--dry-run")
    assert preview["would_release"] == {"parser": "1.9.10", "editor": "1.9.10"}, preview
    assert set(preview["not_released"]) == {"dirty", "leaning"}, preview
    assert (cli("db", "export"), (HOME / "steps").read_text()) == before
    # A plan nobody confirmed stays as it is.
    waiting = cli("plan", "parser@3.0.0")["id"]
    result = cli("nightly", "run")
    assert result["ok"] and result["changed"] and result["undo"] is None, result
    assert result["released"] == preview["would_release"], result
    assert result["not_released"] == preview["not_released"], result
    assert "dirty checkout" in result["not_released"]["dirty"], result
    assert "dirty" in result["not_released"]["leaning"], result
    assert tagged(parser) and tagged(editor) and not tagged(dirty) and not tagged(leaning)
    assert cli("status", waiting)["repositories"][0]["state"] == "planned"
    # The unchanged prerequisite comes along, to have its installation checked.
    assert "still" in [row["repo"] for row in cli("status")["repositories"]]
    steps = (HOME / "steps").read_text()
    assert steps.index("brew --prefix parser") < steps.index("gate editor"), steps
    assert cli("nightly", "status")["last"]["released"] == result["released"]
    words = cli("nightly", "status", words=True)
    assert "parser: 1.9.10" in words and "dirty: dirty checkout" in words, words
    (dirty / "untracked").unlink()
    second = cli("nightly", "run")
    assert second["released"] == {"dirty": "1.9.10", "leaning": "1.9.10"}, second
    assert second["not_released"] == {} and len(nights()) == 2, second


def nightly_red():
    programs()
    parser = checkout("parser")
    editor = checkout("editor", 'needs = ["parser"]')
    other = checkout("other")
    ENV["RED"] = "parser"
    result = cli("nightly", "run", code=1)
    assert result["released"] == {"other": "1.9.10"} and tagged(other), result
    stopped = result["not_released"]
    assert "gate failed" in stopped["parser"] and "parser" in stopped["editor"], stopped
    [first] = [p["id"] for p in cli("db", "export")["tables"]["plans"]]
    assert first in stopped["parser"], stopped
    # The same commit gets one gate a night, and its dependent still waits.
    gates = lambda: (HOME / "steps").read_text().count("gate parser")
    assert gates() == 1
    assert cli("nightly", "run", "--dry-run")["continues"] == [first]
    again = cli("nightly", "run", code=1)
    assert gates() == 2 and again["released"] == {}, again
    assert set(again["not_released"]) == {"parser", "editor"}, again
    assert not tagged(parser) and not tagged(editor)
    # A fix voids the old attempt, and the same night releases both.
    commit(parser, "Fix the gate")
    sync(parser)
    del ENV["RED"]
    fixed = cli("nightly", "run")
    assert fixed["released"] == {"parser": "1.9.10", "editor": "1.9.10"}, fixed
    assert fixed["not_released"] == {} and gates() == 3, fixed


def nightly_retired():
    # A failed workflow gives its tag back, so its plan cannot go on. The
    # dependent it blocked must not wait in that plan forever.
    programs()
    checkout("parser")
    checkout("editor", 'needs = ["parser"]')
    ENV["FAIL_TAP"] = "parser"
    result = cli("nightly", "run", code=1)
    assert result["released"] == {} and "parser" in result["not_released"], result
    del ENV["FAIL_TAP"]
    (HOME / "parser.json").unlink()
    assert cli("nightly", "run", "--dry-run")["continues"] == []
    result = cli("nightly", "run")
    assert result["released"] == {"parser": "1.9.10", "editor": "1.9.10"}, result


def nightly_continue():
    programs()
    pause_points()
    tool = checkout("tool", 'after = "notify"')
    push_points(tool)
    checkout("other")
    begun = cli("plan", "tool")["id"]
    interrupt(begun, "tagged", "tag")
    preview = cli("nightly", "run", "--dry-run")
    assert preview["continues"] == [begun], preview
    assert preview["would_release"] == {"tool": "1.9.10", "other": "1.9.10"}, preview
    ENV["TEST_AFTER"] = "fail"
    result = cli("nightly", "run", code=1)
    assert result["released"] == {"tool": "1.9.10", "other": "1.9.10"}, result
    assert "after notify" in result["owed"]["tool"] and not result["not_released"], result
    assert (HOME / "steps").read_text().count("build tool") == 1
    assert cli("status", begun)["repositories"][0]["state"] == "done"
    # The owed step alone is taken up again.
    del ENV["TEST_AFTER"]
    result = cli("nightly", "run")
    assert result["released"] == {"tool": "1.9.10"} and "owed" not in result, result
    assert cli("nightly", "run")["released"] == {}
    assert len(calls(["gh", "workflow", "run"])) == 2


def nightly_busy():
    programs()
    pause_points()
    checkout("tool")
    checkout("other")
    holder = cli("plan", "tool")["id"]
    proc = start(holder, "gate")
    try:
        await_pause(proc)
        fault = cli("nightly", "run", code=1)["faults"][0]
        assert fault["code"] == "busy" and holder in fault["message"], fault
        last = cli("nightly", "status")["last"]
        assert holder in last["fault"] and last["ended"] and not last["ok"], last
        assert "gate other" not in (HOME / "steps").read_text()
        # A night in another store that refuses every tool holds none of them.
        dirt = [ROOT / name / "untracked" for name in ("tool", "other")]
        for file in dirt:
            file.touch()
        refused = cli("--db", str(HOME / "second.db"), "nightly", "run")
        assert set(refused["not_released"]) == {"tool", "other"}, refused
        for file in dirt:
            file.unlink()
    finally:
        (HOME / "go").touch()
        out, err = proc.communicate(timeout=30)
    assert proc.returncode == 0, (out, err)
    assert cli("nightly", "run")["released"] == {"other": "1.9.10"}


def nightly_killed():
    programs()
    pause_points()
    checkout("tool")
    ENV["STOP_AT"] = "gate"
    proc = subprocess.Popen([EXE, "nightly", "run"], cwd=HOME, env=ENV, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        await_pause(proc)
        last = cli("nightly", "status")["last"]
        assert last["ended"] is None and "next night" in last["fault"], last
        assert ": gate (plan" in last["not_released"]["tool"], last
        proc.kill()
    finally:
        (HOME / "go").touch()
        proc.communicate(timeout=30)
        del ENV["STOP_AT"]
    await_resume(HOME)
    [plan_id] = [p["id"] for p in cli("db", "export")["tables"]["plans"]]
    assert cli("nightly", "run", "--dry-run")["continues"] == [plan_id]
    assert cli("nightly", "run")["released"] == {"tool": "1.9.10"}
    assert len(cli("db", "export")["tables"]["plans"]) == 1


def nightly_agent():
    import plistlib
    programs()
    checkout("tool")
    (BIN / "sendoff").symlink_to(EXE)
    ENV.update(SHELL="/bin/sh", GH_TOKEN="private-token", GH_CONFIG_DIR="this-shell")
    profile = HOME / ".profile"
    login = f'export PATH="{BIN}" LANG=C XDG_DATA_HOME="{HOME}/d&d" GH_TOKEN=private-token\n'
    path = HOME / "Library/LaunchAgents/com.github.sunfmin.sendoff.nightly.plist"
    loaded = HOME / "loaded.plist"
    # A tool or a sign-in that only this shell has is missing at night.
    profile.write_text("export PATH=/usr/bin:/bin\n")
    assert "missing" in cli("nightly", "on", code=1)["error"]
    profile.write_text(login)
    assert "gh auth login" in cli("nightly", "on", code=1)["error"]
    (HOME / "signed-in").touch()
    assert cli("nightly", "on", "--at", "24:00", code=2)["faults"][0]["fix"]
    assert not cli("nightly", "off")["changed"]
    dry = cli("nightly", "on", "--dry-run")
    assert dry["changed"] and not path.exists() and not loaded.exists(), dry
    on = cli("nightly", "on")
    assert on["changed"] and on["at"] == "02:00" and on["undo"] == ["sendoff nightly off"], on
    assert path.read_text() == dry["agent"] and loaded.exists()
    agent = plistlib.loads(path.read_bytes())
    assert agent["StartCalendarInterval"] == dict(Hour=2, Minute=0), agent
    assert agent["EnvironmentVariables"] == dict(PATH=str(BIN), LANG="C",
                                                 XDG_DATA_HOME=f"{HOME}/d&d"), agent
    assert agent["ProgramArguments"] == [str(EXE), "--db", ENV["SENDOFF_DB"], "nightly", "run"], agent
    # However it was called, the agent starts from no directory or PATH of ours.
    for name, here in (("sendoff", HOME), ("./sendoff", BIN)):
        ran = subprocess.run([name, "--json", "--db", "near.db", "nightly", "on", "--dry-run",
                              "--root", os.path.relpath(ROOT, here)], cwd=here, env=ENV,
                             capture_output=True, text=True, timeout=60)
        words = plistlib.loads(json.loads(ran.stdout)["agent"].encode())["ProgramArguments"]
        assert Path(words[0]).is_absolute() and Path(words[0]).parent.samefile(BIN), words
        assert Path(words[0]).name == "sendoff" and Path(words[2]).is_absolute(), words
        assert Path(words[2]).parent.samefile(here) and words[5] == "--root", words
        assert Path(words[6]).is_absolute() and Path(words[6]).samefile(ROOT), words
    assert "private-token" not in path.read_text() + str(on) + str(dry)
    assert not cli("nightly", "on")["changed"]
    actions = lambda: [line.split()[0] for line in (HOME / "launchctl").read_text().splitlines()
                       if not line.startswith("print")]
    assert actions() == ["bootstrap"]
    status = cli("nightly", "status")
    assert status["on"] and status["next"].endswith(" 02:00") and status["last"] is None, status
    # Another hour replaces the agent, but never under a running release.
    (HOME / "going").touch()
    for verb in (("on", "--at", "03:30"), ("off",)):
        assert cli("nightly", *verb, code=1)["faults"][0]["code"] == "busy"
    assert path.read_text() == dry["agent"] and actions() == ["bootstrap"]
    (HOME / "going").unlink()
    moved = cli("nightly", "on", "--at", "03:30")
    assert moved["undo"] == ["sendoff nightly on --at 02:00"], moved
    assert cli("nightly", "status")["next"].endswith(" 03:30")
    # What the agent starts works with its own environment and no shell's.
    agent = plistlib.loads(loaded.read_bytes())
    bare = {key: value for key, value in ENV.items()
            if key.startswith(("TEST_", "GIT_", "RELEASE_"))}
    ran = subprocess.run(agent["ProgramArguments"] + ["--dry-run", "--json"], cwd="/",
                         env=dict(bare, HOME=str(HOME), **agent["EnvironmentVariables"]),
                         capture_output=True, text=True, timeout=60)
    assert json.loads(ran.stdout)["would_release"] == {"tool": "1.9.10"}, ran
    assert Path(agent["StandardOutPath"]).parent.is_dir()
    going = path.read_text(), loaded.read_text()
    assert cli("nightly", "off", "--dry-run")["changed"]
    assert (path.read_text(), loaded.read_text()) == going
    off = cli("nightly", "off")
    assert off["changed"] and off["undo"] == ["sendoff nightly on --at 03:30"], off
    assert not path.exists() and not loaded.exists()
    off = cli("nightly", "off")
    assert not off["changed"] and "undo" not in off, off
    assert not cli("nightly", "status")["on"]
    # Either half left alone is not on, and off clears it.
    for half in (loaded, path):
        cli("nightly", "on")
        half.unlink()
        assert not cli("nightly", "status")["on"]
        assert cli("nightly", "off")["changed"]
        assert not path.exists() and not loaded.exists()


if __name__ == "__main__":
    globals()[sys.argv[3]]()
