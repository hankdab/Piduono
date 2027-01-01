#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
builddir=$(mktemp -d "${TMPDIR:-/tmp}/DuoTests.XXXXXXXX")
trap 'rm -rf "$builddir"' EXIT
export CLANG_MODULE_CACHE_PATH="$builddir/cache"
swiftc -O App/Music.swift Tests/ScoreChecks.swift -o "$builddir/score"
"$builddir/score"
swiftc -O App/Audio.swift App/Music.swift App/Take.swift Tests/TakeChecks.swift -o "$builddir/take"
"$builddir/take"
swiftc -O -D DUO_AUDIO_CHECKS App/Audio.swift Tests/AudioChecks.swift -o "$builddir/audio"
"$builddir/audio"
swiftc -O App/Transcriber.swift Tests/PitchChecks.swift -o "$builddir/pitch"
"$builddir/pitch"
