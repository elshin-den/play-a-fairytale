#!/bin/sh
set -eu

testDir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sourceDir=$(CDPATH= cd -- "$testDir/../PlayFairytale" && pwd)
taskTmp=$(mktemp -d "${TMPDIR:-/tmp}/lis-responses.XXXXXX")
trap 'rm -rf "$taskTmp"' EXIT HUP INT TERM

# Compile production story data types and the whole StoryAI implementation.
# Exclude only the Keychain implementation, UIKit import and unrelated store;
# the test file substitutes credentials, image loading and HTTP boundaries.
python3 - "$sourceDir" "$taskTmp" <<'PY'
from pathlib import Path
import sys
source_dir, build_dir = map(Path, sys.argv[1:])
service = (source_dir / 'OpenAIService.swift').read_text()
(build_dir / 'OpenAIService.swift').write_text('import Foundation\n' + service[service.index('enum StoryAIError:'):])
models = (source_dir / 'StoryModels.swift').read_text()
models = models[:models.index('@MainActor\nfinal class StoryStore')]
models = '\n'.join(line for line in models.splitlines() if line not in ('import SwiftUI', 'import UIKit'))
(build_dir / 'StoryModels.swift').write_text(models + '\n')
PY

swiftc -swift-version 5 -module-cache-path "$taskTmp/module-cache" \
    "$taskTmp/StoryModels.swift" "$taskTmp/OpenAIService.swift" \
    "$testDir/StoryResponseChecks.swift" -o "$taskTmp/story-response-checks"
"$taskTmp/story-response-checks"
