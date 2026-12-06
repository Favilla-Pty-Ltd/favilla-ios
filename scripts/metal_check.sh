#!/bin/bash
# Compile the vault search's Metal kernel with Apple's compiler, so a shader error fails the build instead of
# reaching a phone (6 Dec 2026: "half" is a type in Metal; the kernel used it as a name and no build noticed).
# The kernel lives in a Swift string (App/Bitcoin/VaultSearch.swift, `static let source`); this takes it out.
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/favilla-sieve.metal"
python3 scripts/metal_source.py "$OUT"
if ! xcrun -sdk iphoneos metal --version >/dev/null 2>&1; then
  # Newer Xcodes ship the Metal compiler as a separate component.
  xcodebuild -downloadComponent MetalToolchain >/dev/null 2>&1 || true
fi
if ! xcrun -sdk iphoneos metal --version >/dev/null 2>&1; then
  echo "::warning::The Metal compiler is not on this machine: the vault kernel was NOT compiled here."
  exit 0
fi
xcrun -sdk iphoneos metal -Werror -c "$OUT" -o "${OUT%.metal}.air"
echo "The vault kernel compiles (xcrun -sdk iphoneos metal)."
