#!/bin/bash
# The shared list of Claude's log files (Sources/LogIndex.swift): the bookkeeping, the tree walk
# against the FileManager enumerator it replaced, and the live index against a real temporary
# folder. Both scanners read their file list from it, so a file it misses is usage that never
# reaches the screen. Also the rule (Sources/MergeStamp.swift) that lets a refresh which found
# nothing new keep the record list it already built.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)/LogIndexTests"
echo "→ Building log-index test binary (LogIndex)"
swiftc -O -o "$OUT" Sources/LogIndex.swift Sources/MergeStamp.swift Tests/logindex/main.swift
echo "→ Running"
"$OUT"
