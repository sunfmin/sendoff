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


if __name__ == "__main__":
    globals()[sys.argv[3]]()
