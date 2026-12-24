"""Run every offline Shear-Force check from the repository root.

    python tools/check.py

Steps (evidence label in brackets):
  1. tool versions                                   [STATIC]
  2. rojo build -> tmp/build/ShearForce.rbxl          [STATIC]
  3. rojo sourcemap + expected script wiring          [STATIC]
  4. stylua --check src tests                         [STATIC]
  5. selene src tests                                 [STATIC]
  6. luau-lsp analyze (strict, Roblox definitions)    [STATIC]
  7. python tools/run_tests.py                        [SCRIPT-RUNTIME, offline Luau CLI]
  8. whitespace: git diff --check + new-file scan     [STATIC]

Exits 1 if any step fails. Nothing here opens Roblox Studio or starts a playtest.
"""

import json
import os
import re
import shutil
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TMP = os.path.join(REPO, "tmp")
BUILD = os.path.join(TMP, "build", "ShearForce.rbxl")
SOURCEMAP = os.path.join(TMP, "sourcemap.json")
DEFINITIONS = os.path.join(REPO, "tools", "luau", "globalTypes.None.d.luau")

EXPECTED_WIRING = {
    # path in the DataModel -> class
    "ReplicatedStorage/ShearForce": "Folder",
    "ReplicatedStorage/ShearForce/Tuning": "ModuleScript",
    "ReplicatedStorage/ShearForce/World": "ModuleScript",
    "ReplicatedStorage/ShearForce/Locomotion": "ModuleScript",
    "ReplicatedStorage/ShearForce/Footing": "ModuleScript",
    "ReplicatedStorage/ShearForce/Controller": "ModuleScript",
    "ReplicatedStorage/ShearForce/FixedStep": "ModuleScript",
    "ReplicatedStorage/ShearForce/Posture": "ModuleScript",
    "ReplicatedStorage/ShearForce/ArmChain": "ModuleScript",
    "ReplicatedStorage/ShearForce/ArmBalance": "ModuleScript",
    "ReplicatedStorage/ShearForce/Legs": "ModuleScript",
    "ReplicatedStorage/ShearForce/TorsoBody": "ModuleScript",
    "ReplicatedStorage/ShearForce/Pickups": "ModuleScript",
    "ReplicatedStorage/ShearForce/PickupAssets": "ModuleScript",
    "ReplicatedStorage/ShearForce/ItemFlight": "ModuleScript",
    "ReplicatedStorage/ShearForce/Swing": "ModuleScript",
    "ReplicatedStorage/ShearForce/Damage": "ModuleScript",
    "ReplicatedStorage/ShearForce/PlayerInjury": "ModuleScript",
    "ReplicatedStorage/ShearForce/Strike": "ModuleScript",
    "ReplicatedStorage/ShearForce/PracticeTarget": "ModuleScript",
    "ReplicatedStorage/ShearForce/DuelNet": "ModuleScript",
    "ReplicatedStorage/ShearForce/DuelSession": "ModuleScript",
    "ReplicatedStorage/ShearForce/Prediction": "ModuleScript",
    "ReplicatedStorage/ShearForce/PoseBuffer": "ModuleScript",
    "ServerScriptService/ShearForce/Arena": "Script",
    "ServerScriptService/ShearForce/DuelServer": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/Main": "LocalScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/Input": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/CameraRig": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/RobotView": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/Ragdoll": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/DebugView": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/PickupView": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/ThrowView": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/TargetView": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/StrikeView": "ModuleScript",
    "StarterPlayer/StarterPlayerScripts/ShearForceClient/Duel": "ModuleScript",
}

results = []

# Tool output can contain box-drawing characters; never let the Windows console encoding abort a run.
sys.stdout.reconfigure(encoding="utf-8", errors="replace")


def tool(name):
    """Resolve a rokit-managed tool, preferring the rokit shim (pinned by rokit.toml) over other PATH entries."""
    home = os.path.expanduser("~")
    for candidate in (name + ".exe", name):
        shim = os.path.join(home, ".rokit", "bin", candidate)
        if os.path.exists(shim):
            return shim
    found = shutil.which(name)
    if not found:
        sys.exit("%s not found; run `rokit install` in the repository root" % name)
    return found


def run(args, **kwargs):
    proc = subprocess.run(args, cwd=REPO, capture_output=True, text=True, encoding="utf-8", errors="replace", **kwargs)
    return proc.returncode, (proc.stdout + proc.stderr).strip()


def record(step, label, ok, detail):
    results.append((step, label, ok))
    print("[%s] %-44s %s" % (label, step, "PASS" if ok else "FAIL"))
    if detail:
        for line in detail.splitlines():
            print("    " + line)


def step_versions():
    lines = []
    ok = True
    for name, args in (
        ("rojo", ["--version"]),
        ("stylua", ["--version"]),
        ("selene", ["--version"]),
        ("luau-lsp", ["--version"]),
    ):
        code, out = run([tool(name)] + args)
        ok = ok and code == 0
        lines.append("%s: %s" % (name, out.splitlines()[0] if out else "?"))
    # The Luau CLI has no version flag; the rokit shim resolves the version rokit.toml pins.
    lines.append("luau: %s (pinned in rokit.toml: %s)" % (tool("luau"), pinned("luau")))
    record("tool versions", "STATIC", ok, "\n".join(lines))


def pinned(name):
    with open(os.path.join(REPO, "rokit.toml"), encoding="utf-8") as fh:
        for line in fh:
            match = re.match(r'\s*%s\s*=\s*"([^"]+)"' % re.escape(name), line)
            if match:
                return match.group(1)
    return "?"


def step_build():
    os.makedirs(os.path.dirname(BUILD), exist_ok=True)
    code, out = run([tool("rojo"), "build", "default.project.json", "--output", BUILD])
    size = os.path.getsize(BUILD) if code == 0 and os.path.exists(BUILD) else 0
    record("rojo build", "STATIC", code == 0 and size > 0, "%s\n%s (%d bytes)" % (out, os.path.relpath(BUILD, REPO), size))


def flatten(node, prefix, out):
    path = prefix + "/" + node["name"] if prefix else node["name"]
    out[path] = node["className"]
    for child in node.get("children", []):
        flatten(child, path, out)


def step_sourcemap():
    code, out = run([tool("rojo"), "sourcemap", "default.project.json", "--include-non-scripts", "--output", SOURCEMAP])
    if code != 0:
        record("rojo sourcemap + wiring", "STATIC", False, out)
        return
    with open(SOURCEMAP, encoding="utf-8") as fh:
        tree = json.load(fh)
    paths = {}
    for child in tree.get("children", []):
        flatten(child, "", paths)
    problems = []
    for path, cls in EXPECTED_WIRING.items():
        if paths.get(path) != cls:
            problems.append("missing or wrong class: %s (want %s, got %s)" % (path, cls, paths.get(path)))
    scripts = sorted(p + " (" + c + ")" for p, c in paths.items() if c in ("Script", "LocalScript", "ModuleScript"))
    detail = "\n".join(problems) if problems else "scripts in the built tree:\n" + "\n".join("  " + s for s in scripts)
    record("rojo sourcemap + wiring", "STATIC", not problems, detail)


def step_stylua():
    code, out = run([tool("stylua"), "--check", "src", "tests"])
    record("stylua --check src tests", "STATIC", code == 0, out if code else "")


def step_selene():
    if not os.path.exists(os.path.join(REPO, "roblox.yml")):
        code, out = run([tool("selene"), "generate-roblox-std"])
        if code != 0:
            record("selene src tests", "STATIC", False, "could not generate roblox.yml:\n" + out)
            return
    code, out = run([tool("selene"), "--display-style", "Quiet", "src", "tests"])
    clean = code == 0 and re.search(r"^0 warnings$", out, re.M) is not None and re.search(r"^0 errors$", out, re.M) is not None
    record("selene src tests", "STATIC", clean, out)


def step_luau_lsp():
    files = []
    for root, _dirs, names in os.walk(os.path.join(REPO, "src")):
        for name in sorted(names):
            if name.endswith(".luau"):
                files.append(os.path.relpath(os.path.join(root, name), REPO))
    code, out = run(
        [
            tool("luau-lsp"),
            "analyze",
            "--platform",
            "roblox",
            "--definitions",
            DEFINITIONS,
            "--sourcemap",
            SOURCEMAP,
        ]
        + sorted(files)
    )
    # luau-lsp reports "<file>.luau [<datamodel path>](line,col): <Kind>: <message>".
    diagnostics = [line for line in out.splitlines() if re.search(r"\.luau \[.*\]\(\d+,\d+\)", line)]
    detail = "%d file(s) analysed\n%s" % (len(files), "\n".join(diagnostics) if diagnostics else "no diagnostics")
    record("luau-lsp analyze src (strict)", "STATIC", code == 0 and not diagnostics, detail)


def step_tests():
    code, out = run([sys.executable, os.path.join("tools", "run_tests.py")])
    summary = [line for line in out.splitlines() if line.startswith(("PASS", "FAIL", "RESULT"))]
    record("offline tests (tools/run_tests.py)", "SCRIPT-RUNTIME", code == 0, "\n".join(summary))


def step_whitespace():
    code, out = run(["git", "diff", "--check"])
    problems = [out] if code != 0 and out else []
    _code, untracked = run(["git", "ls-files", "--others", "--exclude-standard"])
    # Tracked files: judge the committed (index) line endings; core.autocrlf may give a CRLF working copy.
    _code, eol = run(["git", "ls-files", "--eol"])
    for line in eol.splitlines():
        parts = line.split(None, 3)
        if len(parts) == 4 and parts[0] == "i/crlf":
            problems.append("%s: CRLF line endings in the index" % parts[3])
    for rel in sorted(untracked.splitlines()):
        if not rel or rel.startswith("tools/luau/") or not os.path.isfile(os.path.join(REPO, rel)):
            continue
        with open(os.path.join(REPO, rel), "rb") as fh:
            data = fh.read()
        if b"\r\n" in data:
            problems.append("%s: CRLF line endings" % rel)
        for number, line in enumerate(data.split(b"\n"), 1):
            if line.rstrip(b" \t") != line:
                problems.append("%s:%d: trailing whitespace" % (rel, number))
        if data and not data.endswith(b"\n"):
            problems.append("%s: no final newline" % rel)
    record("git diff --check + file scan", "STATIC", not problems, "\n".join(problems[:40]))


def main():
    step_versions()
    step_build()
    step_sourcemap()
    step_stylua()
    step_selene()
    step_luau_lsp()
    step_tests()
    step_whitespace()
    failed = [r for r in results if not r[2]]
    print("CHECKS: %d passed, %d failed" % (len(results) - len(failed), len(failed)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
