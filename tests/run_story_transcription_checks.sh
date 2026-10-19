#!/bin/sh
set -eu

testDir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sourceDir=$(CDPATH= cd -- "$testDir/../PlayFairytale" && pwd)
taskTmp=$(mktemp -d "${TMPDIR:-/tmp}/lis-transcription.XXXXXX")
trap 'rm -rf "$taskTmp"' EXIT HUP INT TERM

# Compile the real Foundation-only service without rewriting production logic.
# The test file supplies isolated credential and transport doubles.
swiftc -swift-version 5 -module-cache-path "$taskTmp/module-cache" \
    "$sourceDir/StoryTranscription.swift" "$testDir/StoryTranscriptionChecks.swift" \
    -o "$taskTmp/story-transcription-checks"
"$taskTmp/story-transcription-checks"
