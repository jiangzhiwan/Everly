#!/bin/sh
# R14 offline feasibility fixture on the Mac host.
set -eu
cd "$(dirname "$0")/.."
voice_fixture_dir=$(mktemp -d)
trap 'rm -rf "$voice_fixture_dir"' EXIT
/usr/bin/say -v Samantha --file-format=WAVE --data-format=LEI16@16000 \
  -o "$voice_fixture_dir/first.wav" 'Meet me in the park at noon.'
/usr/bin/say -v Samantha --file-format=WAVE --data-format=LEI16@16000 \
  -o "$voice_fixture_dir/second.wav" 'Actually, could we meet tomorrow?'
xcrun --sdk macosx swift Tools/VoiceFeasibilityCheck.swift \
  "$voice_fixture_dir/first.wav" "$voice_fixture_dir/second.wav"
