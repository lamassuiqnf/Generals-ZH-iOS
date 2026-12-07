#!/bin/sh
# GeneralsX @build iOS port 07/12/2026 (Ahmed Hasanen)
# Puts the GXLauncher static library and its resource bundle where the engine's link and
# package-ios-ipa.sh expect them (<out>/libGXLauncher.a, <out>/GXLauncher_GXLauncher.bundle).
# SwiftPM's native build system (Xcode 26) writes <scratch>/<triple>/release instead of the
# swiftbuild layout <scratch>/out/Products/Release-<sdk>.
# Usage: collect-gxlauncher.sh <scratch-path> <out-dir>
set -eu
SCRATCH="$1"
OUT="$2"
mkdir -p "${OUT}"
LIB="$(find "${SCRATCH}" -name libGXLauncher.a -path '*release*' ! -path "${OUT}/*" | head -1)"
if [ -n "${LIB}" ]; then
    cp -f "${LIB}" "${OUT}/libGXLauncher.a"
    BUNDLE="$(dirname "${LIB}")/GXLauncher_GXLauncher.bundle"
    if [ -d "${BUNDLE}" ]; then
        rm -rf "${OUT}/GXLauncher_GXLauncher.bundle"
        cp -R "${BUNDLE}" "${OUT}/"
    fi
fi
test -f "${OUT}/libGXLauncher.a" || { echo "ERROR: libGXLauncher.a not found under ${SCRATCH}" >&2; exit 1; }
test -d "${OUT}/GXLauncher_GXLauncher.bundle" || echo "WARNING: GXLauncher_GXLauncher.bundle not found next to libGXLauncher.a" >&2
echo "GXLauncher collected into ${OUT}"
