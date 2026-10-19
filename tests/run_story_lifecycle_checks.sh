#!/bin/sh
set -eu

testDir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sourceDir=$(CDPATH= cd -- "$testDir/../PlayFairytale" && pwd)
taskTmp=$(mktemp -d "${TMPDIR:-/tmp}/lis-lifecycle.XXXXXX")
trap 'rm -rf "$taskTmp"' EXIT HUP INT TERM

# Compile production code verbatim except for unavailable UI imports. The test
# file supplies only platform and network doubles, never replacement store logic.
python3 - "$sourceDir" "$taskTmp" <<'PY'
from pathlib import Path
import sys

source_dir, build_dir = map(Path, sys.argv[1:])
for name in ("StoryModels.swift", "StoryGeneration.swift"):
    source = (source_dir / name).read_text()
    lines = [line for line in source.splitlines() if line not in ("import SwiftUI", "import UIKit")]
    (build_dir / name).write_text("\n".join(lines) + "\n")
PY

swiftc -swift-version 5 -module-cache-path "$taskTmp/module-cache" \
    "$taskTmp/StoryModels.swift" "$taskTmp/StoryGeneration.swift" \
    "$testDir/StoryLifecycleChecks.swift" -o "$taskTmp/story-lifecycle-checks"
"$taskTmp/story-lifecycle-checks"
