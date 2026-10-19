#!/bin/sh
set -eu
testDir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sourceDir=$(CDPATH= cd -- "$testDir/../PlayFairytale" && pwd)
taskTmp=$(mktemp -d "${TMPDIR:-/tmp}/lis-transport.XXXXXX")
trap 'rm -rf "$taskTmp"' EXIT HUP INT TERM
python3 - "$sourceDir" "$taskTmp" <<'PY'
from pathlib import Path
import sys
source_dir, build_dir = map(Path, sys.argv[1:])
source = (source_dir / 'StoryBackgroundTransport.swift').read_text()
# Only the UIApplication integration boundary is unavailable on macOS.
source = source.replace('import UIKit\n', '').split('\nfinal class StoryAppDelegate:')[0]
(build_dir / 'StoryBackgroundTransport.swift').write_text(source)
PY
swiftc -swift-version 5 -module-cache-path "$taskTmp/module-cache" \
    "$taskTmp/StoryBackgroundTransport.swift" "$testDir/StoryTransportChecks.swift" \
    -o "$taskTmp/story-transport-checks"
"$taskTmp/story-transport-checks"
