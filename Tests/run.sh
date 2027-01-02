#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
builddir=$(mktemp -d "${TMPDIR:-/tmp}/DuoTests.XXXXXXXX")
trap 'rm -rf "$builddir"' EXIT
export CLANG_MODULE_CACHE_PATH="$builddir/cache"
transcription=(App/Transcriber.swift App/MelodyTracker.swift App/MelodyTempo.swift App/PitchNetwork.swift App/MelodyPath.swift App/VocalSeparator.swift)
swiftc -O App/Music.swift Tests/ScoreChecks.swift -o "$builddir/score"
"$builddir/score"
swiftc -O App/Audio.swift App/Music.swift App/Take.swift Tests/TakeChecks.swift -o "$builddir/take"
"$builddir/take"
swiftc -O -D DUO_AUDIO_CHECKS App/Audio.swift Tests/AudioChecks.swift -o "$builddir/audio"
"$builddir/audio"
swiftc -O "${transcription[@]}" Tests/PitchChecks.swift -o "$builddir/pitch"
"$builddir/pitch"

swiftc -O App/Music.swift Tests/LongScoreChecks.swift -o "$builddir/longscore"
"$builddir/longscore"
swiftc -O App/Music.swift "${transcription[@]}" App/MelodyEdit.swift App/PracticeArrangement.swift Tests/MelodyEditChecks.swift -o "$builddir/edit"
"$builddir/edit"

swiftc -O "${transcription[@]}" Tests/MelodyPathChecks.swift -o "$builddir/path"
"$builddir/path"
xcrun coremlcompiler compile App/ThirdParty/NMP.mlpackage "$builddir"
/bin/sh Scripts/assemble-stems.sh "$builddir"
xcrun coremlcompiler compile "$builddir/Stems.mlmodel" "$builddir"
swiftc -O "${transcription[@]}" Tests/VocalChecks.swift -o "$builddir/vocal"
"$builddir/vocal"
# Decode only the bundled synthetic exercise. Missing FFmpeg does not prevent
# the Swift-only checks above from running. A decoding or analysis error fails.
if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -nostdin -v error -i "App/伴奏练习.mp3" -c:a pcm_s16le "$builddir/exercise.wav"
  swiftc -O App/Music.swift "${transcription[@]}" \
    App/MelodyEdit.swift App/PracticeArrangement.swift Tests/MixedAudioChecks.swift -o "$builddir/mix"
  "$builddir/mix" "$builddir/exercise.wav"
else
  echo "SKIP synthetic mixed MP3 regression (optional ffmpeg not found)"
fi
