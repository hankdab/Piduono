#!/bin/sh
# Reconstruct the exact upstream Core ML file offline. The project and the
# standalone tests use this same script, including on a fresh checkout.
set -eu
model="${1:?Supply a build directory}/Stems.mlmodel"
source_dir=$(cd "$(dirname "$0")/.." && pwd)
expected=bc9f44d76266282df63c544b0bd5a6cad1e92a14d7655cfe5b3782c7f02046d9
tmp=$(mktemp "${TMPDIR:-/tmp}/Piduono-Stems.XXXXXXXX")
trap 'rm -f "$tmp"' EXIT
for part in 00 01 02 03; do
  cat "$source_dir/Models/Stems/$part.part" >> "$tmp"
done
digest=$(/usr/bin/shasum -a 256 "$tmp")
if [ "${digest%% *}" != "$expected" ]; then
  echo "error: Stems model checksum mismatch. Restore all four files in Models/Stems." >&2
  exit 1
fi
if [ ! -f "$model" ] || ! cmp -s "$tmp" "$model"; then
  mv -f "$tmp" "$model"
fi
