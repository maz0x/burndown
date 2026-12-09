#!/bin/bash
# The engine's parsed-log cache, end to end (Sources/UsageEngine.swift): the real engine reads a
# made-up set of Claude logs and is held, record by record, against a plain build of the same
# records written in the test. The cache keeps each line packed small, and a line that came back
# with the wrong count, model, project or chat would be a wrong number on screen.
#
# The engine reads the logs under the home folder, so the test gets a home folder of its own:
# CFFIXED_USER_HOME points the process at an empty temporary one, and CUB_SANDBOX keeps the
# engine from writing anything that is not test data. The real home folder is never opened.
set -euo pipefail
cd "$(dirname "$0")"
WORK="$(mktemp -d)"
OUT="$WORK/EngineTests"
TEST_HOME="$WORK/home"
mkdir -p "$TEST_HOME"
echo "→ Building engine test binary (UsageEngine and the files it reads through)"
swiftc -O -o "$OUT" Sources/UsageEngine.swift Sources/Aggregation.swift Sources/Pricing.swift \
    Sources/PrivateFile.swift Sources/SessionTitles.swift Sources/MergeStamp.swift Sources/ScanCache.swift \
    Sources/Parsing.swift Sources/UsageParse.swift Sources/LogIndex.swift \
    Sources/LiveContract.swift Sources/FetchSchedule.swift Sources/APIAccount.swift Tests/engine/main.swift
echo "→ Running"
CFFIXED_USER_HOME="$TEST_HOME" CUB_SANDBOX=1 CUB_ENGINE_TEST_HOME="$TEST_HOME" "$OUT"
