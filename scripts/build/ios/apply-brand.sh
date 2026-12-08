#!/usr/bin/env bash
# Rebrands the developer credits for a build (launcher About, the iOS launcher screen,
# the main menu credit line, the game-data helper and README) and prints the bundle id to use.
# Run on a CI checkout before configuring; the repository itself keeps the default brand.
#
# Usage: apply-brand.sh <brand>     brands: hmdev (default, no changes), casper
set -euo pipefail

BRAND="${1:-hmdev}"
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"

case "${BRAND}" in
    hmdev)
        echo "brand: hmdev (default credits)"
        exit 0
        ;;
    casper)
        NAME="Casper Store"
        TG="casperiq"
        SITE="casperiq.com"
        STORE="Casper Store"
        BUNDLE="com.casperiq.generalszh"
        ;;
    *)
        echo "ERROR: unknown brand '${BRAND}'" >&2
        exit 1
        ;;
esac

FILES=(
    "ios/Launcher/GXLauncher/Sources/GXLauncher/GXExtras.swift"
    "Core/Main/IOSLauncher.mm"
    "GeneralsMD/Code/GameEngine/Source/GameClient/GUI/GUICallbacks/Menus/MainMenu.cpp"
    "ios/README-GameFiles.txt"
    "scripts/build/ios/Add-GameData-To-IPA.ps1"
)

for f in "${FILES[@]}"; do
    p="${ROOT}/${f}"
    [[ -f "${p}" ]] || { echo "ERROR: ${f} not found" >&2; exit 1; }
    # Most specific strings first.
    sed -i.bak \
        -e "s#ipafire\.com — Fire Store#${SITE} — ${STORE}#g" \
        -e "s#ipafire\.com (Fire Store)#${SITE} (${STORE})#g" \
        -e "s#https://t\.me/hmdev#https://t.me/${TG}#g" \
        -e "s#t\.me/hmdev#t.me/${TG}#g" \
        -e "s#@hmdev#@${TG}#g" \
        -e "s#https://ipafire\.com#https://${SITE}#g" \
        -e "s#ipafire\.com#${SITE}#g" \
        -e "s#Ahmed Hasanen#${NAME}#g" \
        "${p}"
    rm -f "${p}.bak"
done

# Nothing of the default brand may be left in what ships.
if grep -n -E "hmdev|ipafire|Fire Store" "${FILES[@]/#/${ROOT}/}"; then
    echo "ERROR: default credits still present after rebranding" >&2
    exit 1
fi

echo "brand: ${BRAND} (${NAME}, t.me/${TG}, ${SITE})"
if [[ -n "${GITHUB_ENV:-}" ]]; then
    echo "GX_BUNDLE_ID=${BUNDLE}" >> "${GITHUB_ENV}"
fi
