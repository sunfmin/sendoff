"""Run one case of the real executable against isolated local programs."""
import json
import os
from pathlib import Path
import subprocess
import sys

EXE, HOME = map(Path, sys.argv[1:3])
BIN = HOME / "bin"
BIN.mkdir()
ENV = dict(HOME=str(HOME), PATH=str(BIN), XDG_DATA_HOME=str(HOME / "data"),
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
    for name in ("git", "sh", "cat", "tar", "shasum", "mkdir", "chmod", "python3"):
        (BIN / name).symlink_to(shutil.which(name))
    for tool in TOOLS.iterdir():
        if tool.is_file():
            (BIN / tool.name).symlink_to(tool)
    assert ENV["GIT_ALLOW_PROTOCOL"] == "file"


def executable(path, body):
    path.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
    path.chmod(0o755)


def project(name, config=""):
    path = ROOT / name
    (path / "packaging").mkdir(parents=True)
    (path / "sendoff.toml").write_text(config)
    executable(path / "gate.sh", 'echo gate >> "$HOME/steps"')
    executable(path / "packaging/release.sh", r'''
name=${PWD##*/}
echo "$1 $name $2" >> "$HOME/steps"
test "$1" = build
test "$CARGO_NET_OFFLINE" = true
test "${BROKEN:-}" != build || { echo private-diagnostic >&2; exit 1; }
version=${2#v}
mkdir -p "$3"
echo '#!/bin/sh' > "$3/$name"
echo "echo $name ${REPORTED:-$version}" >> "$3/$name"
chmod +x "$3/$name"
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
    path = project("example", 'needs = ["reader"]\narchs = "arm64"\n')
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
    (path / "sendoff.toml").write_text("release = true")
    assert "sendoff.toml" in cli("check", cwd=path, code=1)["error"]
    (path / "sendoff.toml").unlink()
    assert "sendoff.toml" in cli("check", cwd=path, code=1)["error"]
    assert not (HOME / "data").exists() and not (HOME / "calls").exists()


if __name__ == "__main__":
    globals()[sys.argv[3]]()
