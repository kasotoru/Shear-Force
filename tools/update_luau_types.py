"""Download the Roblox type definitions luau-lsp uses for `tools/check.py`.

    python tools/update_luau_types.py

Writes tools/luau/globalTypes.None.d.luau (committed, so checks work offline and stay reproducible).
Rerun when Roblox adds APIs the sources need.
"""

import os
import sys
import urllib.request

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
URL = "https://luau-lsp.pages.dev/type-definitions/globalTypes.None.d.luau"
TARGET = os.path.join(REPO, "tools", "luau", "globalTypes.None.d.luau")


def main():
    os.makedirs(os.path.dirname(TARGET), exist_ok=True)
    request = urllib.request.Request(URL, headers={"User-Agent": "shear-force-tooling"})
    with urllib.request.urlopen(request, timeout=60) as response:
        data = response.read()
    if len(data) < 100_000:
        sys.exit("downloaded definitions are unexpectedly small (%d bytes)" % len(data))
    temporary = TARGET + ".download"
    with open(temporary, "wb") as fh:
        fh.write(data)
    os.replace(temporary, TARGET)
    print("updated %s from %s (%d bytes)" % (os.path.relpath(TARGET, REPO), URL, len(data)))


if __name__ == "__main__":
    main()
