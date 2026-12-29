"""Run the Shear-Force offline tests with the pinned Luau CLI.

    python tools/run_tests.py [--luau PATH] [--only NAME[,NAME...]]

Builds tmp/tests/bundle.luau from:
  - tests/support/Vector3.luau   (Vector3 stand-in)
  - tests/support/framework.luau (exposed to specs as the global T)
  - every src/shared/**/*.luau   (loaded behind a fake `script` tree so `require(script.Parent.X)` works)
  - tests/support/drive.luau     (scenario driver, exposed to specs as the global Drive)
  - tests/spec/*.spec.luau       (each spec sees `Shared`, the root of that tree)
then runs it and exits 1 on any FAIL line or a Luau error.

Evidence label: SCRIPT-RUNTIME (offline). The shared movement modules run unmodified in the Luau CLI against
analytic box collision. This is not Roblox engine or Studio evidence.
"""

import json
import os
import re
import shutil
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHARED = os.path.join(REPO, "src", "shared")
SPECS = os.path.join(REPO, "tests", "spec")
SUPPORT = os.path.join(REPO, "tests", "support")
OUT_DIR = os.environ.get("SHEAR_TEST_OUT") or os.path.join(REPO, "tmp", "tests")


def find_luau():
    if "--luau" in sys.argv:
        return sys.argv[sys.argv.index("--luau") + 1]
    # Prefer the rokit shim: it resolves the version pinned in rokit.toml. A bare `luau` on PATH may be an
    # unpinned build that happens to come first.
    home = os.path.expanduser("~")
    for name in ("luau.exe", "luau"):
        shim = os.path.join(home, ".rokit", "bin", name)
        if os.path.exists(shim):
            return shim
    found = shutil.which("luau")
    if not found:
        sys.exit("luau not found; run `rokit install` in the repository root or pass --luau PATH")
    return found


def long_string(text):
    level = 0
    while ("]" + "=" * level + "]") in text:
        level += 1
    eq = "=" * level
    return "[" + eq + "[\n" + text + "]" + eq + "]"


def chunk(rel_path, text):
    return "assert(loadstring(%s, %s))" % (long_string(text), json.dumps("=" + rel_path))


def read(path):
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def module_name(filename):
    base = filename[: -len(".luau")]
    for suffix in (".server", ".client"):
        if base.endswith(suffix):
            return None
    return base


def shared_modules():
    """(path segments, repo-relative path) for every ModuleScript under src/shared."""
    out = []
    for root, _dirs, files in os.walk(SHARED):
        for name in sorted(files):
            if not name.endswith(".luau"):
                continue
            mod = module_name(name)
            if mod is None:
                continue
            rel_dir = os.path.relpath(root, SHARED)
            segments = [] if rel_dir == "." else rel_dir.replace("\\", "/").split("/")
            rel = os.path.relpath(os.path.join(root, name), REPO).replace("\\", "/")
            out.append((segments + [mod], rel))
    return sorted(out)


def selected_specs():
    names = sorted(f[: -len(".spec.luau")] for f in os.listdir(SPECS) if f.endswith(".spec.luau"))
    if not names:
        sys.exit("no specs found in tests/spec")
    if "--only" in sys.argv:
        i = sys.argv.index("--only") + 1
        wanted = [n for n in (sys.argv[i].split(",") if i < len(sys.argv) else []) if n]
        unknown = sorted(set(wanted) - set(names))
        if not wanted or unknown:
            sys.exit("--only: unknown or missing spec name(s): " + ", ".join(unknown))
        names = [n for n in names if n in wanted]
    return names


PRELUDE = r"""
local baseEnv = getfenv(1)
local Vector3 = (%(vector)s)()
local T = (%(framework)s)()

-- Fake instance tree: folders index children by name, modules carry a loader.
local function newNode(name, parent)
	local node = { Name = name, Parent = parent, __children = {} }
	return setmetatable(node, {
		__index = function(self, key)
			local child = rawget(self, "__children")[key]
			if child == nil then
				error("no child " .. tostring(key) .. " under " .. tostring(rawget(self, "Name")), 2)
			end
			return child
		end,
	})
end

local Shared = newNode("ShearForce", nil)
local cache = {}

local function fakeRequire(node)
	if type(node) ~= "table" or rawget(node, "__loader") == nil then
		error("require: not a module node", 2)
	end
	local cached = cache[node]
	if cached ~= nil then
		return cached
	end
	local fn = rawget(node, "__loader")
	local env = setmetatable({ script = node, require = fakeRequire, Vector3 = Vector3 }, { __index = baseEnv })
	setfenv(fn, env)
	local result = fn()
	cache[node] = result
	return result
end

local function addModule(segments, loader)
	local parent = Shared
	for i = 1, #segments - 1 do
		local children = rawget(parent, "__children")
		local folder = children[segments[i]]
		if folder == nil then
			folder = newNode(segments[i], parent)
			children[segments[i]] = folder
		end
		parent = folder
	end
	local node = newNode(segments[#segments], parent)
	rawset(node, "__loader", loader)
	rawget(parent, "__children")[segments[#segments]] = node
end
"""

DRIVE = r"""
local Drive = (function()
	local fn = %(chunk)s
	setfenv(fn, setmetatable({ Shared = Shared, require = fakeRequire, Vector3 = Vector3, T = T }, { __index = baseEnv }))
	return fn()
end)()
"""

SPEC_RUN = r"""
do
	local fn = %(chunk)s
	setfenv(fn, setmetatable({ Shared = Shared, require = fakeRequire, Vector3 = Vector3, T = T, Drive = Drive }, { __index = baseEnv }))
	local ok, err = pcall(fn)
	if not ok then
		T.results.failed += 1
		print("FAIL spec %(name)s (load) :: " .. tostring(err))
	end
end
"""

SUMMARY = r"""
print(string.format("SUMMARY passed=%d failed=%d", T.results.passed, T.results.failed))
"""


def build_bundle(specs):
    parts = [
        PRELUDE
        % {
            "vector": chunk("tests/support/Vector3.luau", read(os.path.join(SUPPORT, "Vector3.luau"))),
            "framework": chunk("tests/support/framework.luau", read(os.path.join(SUPPORT, "framework.luau"))),
        }
    ]
    for segments, rel in shared_modules():
        parts.append("addModule(%s, %s)\n" % ("{" + ", ".join(json.dumps(s) for s in segments) + "}", chunk(rel, read(os.path.join(REPO, rel)))))
    parts.append(DRIVE % {"chunk": chunk("tests/support/drive.luau", read(os.path.join(SUPPORT, "drive.luau")))})
    for name in specs:
        rel = "tests/spec/%s.spec.luau" % name
        parts.append(SPEC_RUN % {"chunk": chunk(rel, read(os.path.join(REPO, rel))), "name": name})
    parts.append(SUMMARY)
    return "\n".join(parts)


def main():
    specs = selected_specs()
    os.makedirs(OUT_DIR, exist_ok=True)
    bundle_path = os.path.join(OUT_DIR, "bundle.luau")
    with open(bundle_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(build_bundle(specs))
    luau = find_luau()
    print("luau: %s" % luau)
    print("specs: %s" % ", ".join(specs))
    proc = subprocess.run([luau, bundle_path], cwd=REPO, capture_output=True, text=True, encoding="utf-8", errors="replace")
    output = proc.stdout + proc.stderr
    sys.stdout.write(output)
    summary = re.search(r"SUMMARY passed=(\d+) failed=(\d+)", output)
    if proc.returncode != 0 or summary is None:
        print("RESULT: Luau exited %d without a complete summary" % proc.returncode)
        return 1
    passed, failed = int(summary.group(1)), int(summary.group(2))
    if failed or not passed:
        print("RESULT: FAIL (%d passed, %d failed)" % (passed, failed))
        return 1
    print("RESULT: PASS (%d passed, 0 failed)" % passed)
    return 0


if __name__ == "__main__":
    sys.exit(main())
