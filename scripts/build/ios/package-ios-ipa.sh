#!/bin/bash
# Package the iOS build of Zero Hour into an UNSIGNED, asset-less .ipa.
#
# Unlike package-ios-zh.sh (which needs an Apple Developer account and bundles
# the 2.7 GB of game data), this produces a sideloadable IPA suitable for CI:
#   - no provisioning: the shell app is built with code signing disabled and the
#     final bundle is only ad-hoc signed. AltStore / SideStore / Sideloadly /
#     a paid account re-sign it at install time with the user's own identity.
#   - no game assets: the user copies their own Zero Hour files into the app's
#     Documents folder with the Files app (UIFileSharingEnabled is on).
#   - fonts + dxvk.conf + default Options.ini + Window layouts ship in <bundle>/GameSupport;
#     the SwiftUI launcher copies them into the chosen game folder.
#
# Usage: ./scripts/build/ios/package-ios-ipa.sh
# Env:   GX_BUNDLE_ID (default com.generalszh.ios), GX_VERSION (default 1.04),
#        GX_BUILD_NUMBER (default 1), GX_MOLTENVK, GX_FONTS
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
BUILD_DIR="${PROJECT_ROOT}/build/ios-vulkan"
IOS_DIR="${PROJECT_ROOT}/ios"
DERIVED="${IOS_DIR}/build"
OUT_DIR="${PROJECT_ROOT}/build/ios-ipa"
APP_NAME="GeneralsXZH"
BUNDLE_ID="${GX_BUNDLE_ID:-com.generalszh.ios}"
VERSION="${GX_VERSION:-1.04}"
BUILD_NUMBER="${GX_BUILD_NUMBER:-1}"

GAME_BIN="${BUILD_DIR}/GeneralsMD/GeneralsXZH.app/GeneralsXZH"
DXVK_BUILD="${BUILD_DIR}/_deps/dxvk-build-macos"

if [[ ! -f "${GAME_BIN}" ]]; then
    # Some generator/CMake combos emit the binary directly rather than in a .app
    ALT_BIN="$(find "${BUILD_DIR}/GeneralsMD" -maxdepth 3 -type f -name GeneralsXZH -perm -u+x 2>/dev/null | head -1 || true)"
    if [[ -n "${ALT_BIN}" ]]; then
        GAME_BIN="${ALT_BIN}"
    else
        echo "ERROR: engine binary not found under ${BUILD_DIR}/GeneralsMD — build the ios-vulkan preset first."
        exit 1
    fi
fi
echo "==> Engine binary: ${GAME_BIN}"

echo "==> Generating Xcode project (xcodegen)"
(cd "${IOS_DIR}" && xcodegen generate --quiet)

echo "==> Building shell app (unsigned)"
xcodebuild -project "${IOS_DIR}/${APP_NAME}.xcodeproj" \
    -scheme "${APP_NAME}" -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "${DERIVED}" \
    PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID}" \
    DEVELOPMENT_TEAM="" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    build | tail -5

SHELL_APP="${DERIVED}/Build/Products/Release-iphoneos/${APP_NAME}.app"
[[ -d "${SHELL_APP}" ]] || { echo "ERROR: shell app not produced at ${SHELL_APP}"; exit 1; }

echo "==> Assembling app"
rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}/Payload"
APP="${OUT_DIR}/Payload/${APP_NAME}.app"
cp -R "${SHELL_APP}" "${APP}"
cp "${GAME_BIN}" "${APP}/${APP_NAME}"
chmod +x "${APP}/${APP_NAME}"

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP}/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "${APP}/Info.plist"
# "Send log to PC" (Tools) connects to a PC on the local network; iOS asks once with this text.
/usr/libexec/PlistBuddy -c "Delete :NSLocalNetworkUsageDescription" "${APP}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :NSLocalNetworkUsageDescription string 'Sends the game log to your PC when Send log to PC is turned on in Tools.'" "${APP}/Info.plist"

mkdir -p "${APP}/Frameworks"
for lib in \
    "${DXVK_BUILD}/src/d3d8/libdxvk_d3d8.0.dylib" \
    "${DXVK_BUILD}/src/d3d9/libdxvk_d3d9.0.dylib" \
    "${BUILD_DIR}/_deps/sdl3-build/libSDL3.0.dylib" \
    "${BUILD_DIR}/_deps/sdl3_image-build/libSDL3_image.0.dylib" \
    "${BUILD_DIR}/libgamespy.dylib"; do
    if [[ -f "${lib}" ]]; then
        cp "${lib}" "${APP}/Frameworks/"
        echo "    embedded $(basename "${lib}")"
    else
        case "$(basename "${lib}")" in
            libgamespy.dylib) echo "    (skip, optional: libgamespy.dylib)" ;;
            *) echo "ERROR: required dylib not built: ${lib}"; exit 1 ;;
        esac
    fi
done
# openal-soft: version suffix varies; embed under its install name (libopenal.1.dylib)
OPENAL_LIB="$(ls "${BUILD_DIR}"/_deps/openal_soft-build/libopenal.1.*.dylib 2>/dev/null | head -1 || true)"
if [[ -n "${OPENAL_LIB}" ]]; then
    cp "${OPENAL_LIB}" "${APP}/Frameworks/libopenal.1.dylib"
    echo "    embedded libopenal.1.dylib"
else
    echo "ERROR: openal-soft dylib not built under ${BUILD_DIR}/_deps/openal_soft-build"; exit 1
fi

MVK_FRAMEWORK="${GX_MOLTENVK:-${HOME}/GeneralsX/MoltenVK/MoltenVK/MoltenVK/dynamic/MoltenVK.xcframework/ios-arm64/MoltenVK.framework}"
[[ -d "${MVK_FRAMEWORK}" ]] || { echo "ERROR: MoltenVK.framework not found at ${MVK_FRAMEWORK} (run fetch-moltenvk.sh)"; exit 1; }
cp -R "${MVK_FRAMEWORK}" "${APP}/Frameworks/"
echo "    embedded MoltenVK.framework"

# GeneralsX @feature iOS launcher 07/12/2026 (Ahmed Hasanen) The SwiftUI launcher's localization
# bundle (string catalog + launcher-<language>.json), built by CMake with the engine.
GXL_BUNDLE="${BUILD_DIR}/gxlauncher/out/Products/Release-iphoneos/GXLauncher_GXLauncher.bundle"
[[ -d "${GXL_BUNDLE}" ]] || { echo "ERROR: launcher resource bundle not built at ${GXL_BUNDLE}"; exit 1; }
cp -R "${GXL_BUNDLE}" "${APP}/"
echo "    embedded GXLauncher_GXLauncher.bundle"

# GameSupport/: what the engine expects in the game folder but is not part of the game (fonts incl.
# the Noto fallback faces for the language packs, dxvk.conf, DefaultOptions.ini, this port's Window
# layouts). The launcher copies them into the game folder the player chose; game data built into
# the app reads fonts/dxvk.conf from here (GENERALSX_BUNDLED_FONTS_DIR, DXVK_CONFIG_FILE).
echo "==> Bundling GameSupport"
FONTS_SRC="${GX_FONTS:-${HOME}/GeneralsX/ios-staging/fonts}"
[[ -f "${FONTS_SRC}/arial.ttf" ]] || { echo "ERROR: fonts not staged at ${FONTS_SRC} (run stage-fonts.sh)"; exit 1; }
WND_SRC="${PROJECT_ROOT}/android/app/src/main/assets/gamedata/Window"
SUPPORT="${APP}/GameSupport"
mkdir -p "${SUPPORT}/fonts" "${SUPPORT}/Window"
cp "${FONTS_SRC}"/*.ttf "${SUPPORT}/fonts/"
cp "${FONTS_SRC}"/*.otf "${SUPPORT}/fonts/" 2>/dev/null || true
for f in fallback-arabic.ttf fallback-cjk.otf fallback-latin.ttf; do
    [[ -s "${SUPPORT}/fonts/${f}" ]] || { echo "ERROR: language fallback font ${f} not staged (run stage-fonts.sh)"; exit 1; }
done
cp "${IOS_DIR}/config/dxvk.conf" "${SUPPORT}/dxvk.conf"
cp "${IOS_DIR}/config/Options.ini" "${SUPPORT}/DefaultOptions.ini"
cp "${WND_SRC}"/*.wnd "${SUPPORT}/Window/"
echo "    bundled $(du -sh "${SUPPORT}" | cut -f1) of support files"

# Built-in language packs (community translations of the game text), chosen in the launcher:
# <bundle>/Languages/<language>/generals.str, handed to the engine by absolute path.
echo "==> Bundling language packs"
LANG_BASE="${GX_LANG_PACK_BASE:-https://raw.githubusercontent.com/MYSOREZ/GeneralsZH-Android-Port/main/languages}"
LANG_INDEX="$(curl -fsSL --retry 3 "${LANG_BASE}/index.txt")"
LANG_COUNT=0
while read -r lang; do
    lang="${lang%%$'\r'}"
    [[ -z "${lang}" || "${lang}" == \#* ]] && continue
    [[ "${lang}" =~ ^[a-z_-]+$ ]] || continue
    mkdir -p "${APP}/Languages/${lang}"
    curl -fsSL --retry 3 -o "${APP}/Languages/${lang}/generals.str" "${LANG_BASE}/${lang}/generalszh.str"
    [[ -s "${APP}/Languages/${lang}/generals.str" ]] || { echo "ERROR: empty language pack ${lang}"; exit 1; }
    LANG_COUNT=$((LANG_COUNT + 1))
    echo "    ${lang}"
done <<< "${LANG_INDEX}"
[[ ${LANG_COUNT} -gt 0 ]] || { echo "ERROR: no language packs bundled"; exit 1; }

# GeneralsX @feature iOS 08/12/2026 GeneralsOnline game data: the community patch every online
# game is played with and the community maps, from the package GeneralsOnline publishes
# (cdn.playgenerals.online/manifest.json, as the Android launcher's "Online game data"). Bundled
# so the first launch is ready offline; the launcher downloads newer versions on its own
# (OnlineData.swift). Only GeneralsOnlineGameData/ and Maps/ are taken -- the rest is Windows-only.
# If the CDN cannot be reached, falls back to Community Patch 2 alone, pinned.
echo "==> Bundling GeneralsOnline game data"
ONLINE_OUT="${APP}/GameSupport/OnlineData"
ONLINE_TMP="$(mktemp -d)"
mkdir -p "${ONLINE_OUT}"
ONLINE_OK=0
if curl -fsSL --retry 3 --max-time 60 -o "${ONLINE_TMP}/manifest.json" https://cdn.playgenerals.online/manifest.json; then
    ONLINE_VERSION="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"].strip())' "${ONLINE_TMP}/manifest.json")"
    ONLINE_URL="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["download_url"].strip())' "${ONLINE_TMP}/manifest.json")"
    ONLINE_SHA="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["sha256"].strip().lower())' "${ONLINE_TMP}/manifest.json")"
    if [[ "${ONLINE_URL}" == https://* ]] && curl -fsSL --retry 3 --max-time 600 -o "${ONLINE_TMP}/go.zip" "${ONLINE_URL}" \
        && echo "${ONLINE_SHA}  ${ONLINE_TMP}/go.zip" | shasum -a 256 -c - >/dev/null; then
        unzip -q -o "${ONLINE_TMP}/go.zip" 'GeneralsOnlineGameData/*' 'Maps/*' -d "${ONLINE_OUT}"
        if [[ -f "${ONLINE_OUT}/GeneralsOnlineGameData/500_900_CommunityPatch_CoreINI.big" ]]; then
            printf '%s' "${ONLINE_VERSION}" > "${ONLINE_OUT}/VERSION"
            ONLINE_OK=1
            echo "    GeneralsOnline data ${ONLINE_VERSION}: $(find "${ONLINE_OUT}/Maps" -type f | wc -l | tr -d ' ') map files"
        fi
    fi
fi
if [[ ${ONLINE_OK} -eq 0 ]]; then
    echo "    WARNING: GeneralsOnline CDN unavailable; bundling Community Patch 2 only"
    rm -rf "${ONLINE_OUT}"; mkdir -p "${ONLINE_OUT}/GeneralsOnlineGameData"
    PATCH2_VERSION="${GX_PATCH2_VERSION:-1.0.1}"
    PATCH2_SHA256="${GX_PATCH2_SHA256:-6a02aca9aebe6602b3e4bb76bf6e2cf35086a33fec7c6f000d8e7a4048629775}"
    curl -fsSL --retry 3 -o "${ONLINE_TMP}/patch2.zip" \
        "https://github.com/TheSuperHackers/GeneralsGamePatch2/releases/download/${PATCH2_VERSION}/500_900_CommunityPatch_CoreINI.zip"
    unzip -q -o "${ONLINE_TMP}/patch2.zip" -d "${ONLINE_TMP}"
    echo "${PATCH2_SHA256}  ${ONLINE_TMP}/500_900_CommunityPatch_CoreINI.big" | shasum -a 256 -c -
    cp "${ONLINE_TMP}/500_900_CommunityPatch_CoreINI.big" "${ONLINE_OUT}/GeneralsOnlineGameData/"
    printf 'patch2-%s' "${PATCH2_VERSION}" > "${ONLINE_OUT}/VERSION"
fi
rm -rf "${ONLINE_TMP}"

# Empty built-in game data folder: put your Zero Hour files here (inside the IPA) before
# installing and the app uses them instead of the Files app copy (see SDL3Main.cpp).
mkdir -p "${APP}/GameData/Window"
cp "${IOS_DIR}/README-GameFiles.txt" "${APP}/GameData/PUT-GAME-DATA-HERE.txt"
# The port's Window layouts must sit in the game folder itself (the engine finds them there).
cp "${WND_SRC}"/*.wnd "${APP}/GameData/Window/"

ICON_SRC="${IOS_DIR}/Stub/Assets.xcassets/AppIcon.appiconset/icon.png"
if [[ -f "${ICON_SRC}" ]]; then
    sips -z 120 120 "${ICON_SRC}" --out "${APP}/AppIcon60x60@2x.png"  >/dev/null
    sips -z 152 152 "${ICON_SRC}" --out "${APP}/AppIcon76x76@2x.png"  >/dev/null
    sips -z 167 167 "${ICON_SRC}" --out "${APP}/AppIcon83.5x83.5@2x.png" >/dev/null
fi

install_name_tool -add_rpath "@executable_path/Frameworks" "${APP}/${APP_NAME}" 2>/dev/null || true

echo "==> Checking dylib references resolve inside the bundle"
MISSING=0
for bin in "${APP}/${APP_NAME}" "${APP}/Frameworks/"*.dylib; do
    while read -r dep; do
        case "${dep}" in
            /usr/lib/*|/System/*) ;;
            @rpath/MoltenVK.framework/*|@executable_path/Frameworks/MoltenVK.framework/*) ;;
            @rpath/*|@executable_path/Frameworks/*|@loader_path/*)
                name="$(basename "${dep}")"
                [[ -e "${APP}/Frameworks/${name}" ]] || { echo "    MISSING: $(basename "${bin}") -> ${dep}"; MISSING=1; } ;;
            *) echo "    WARNING: $(basename "${bin}") links absolute path ${dep}" ;;
        esac
    done < <(otool -L "${bin}" | tail -n +2 | awk '{print $1}' | grep -v "^$(basename "${bin}")" || true)
done
[[ "${MISSING}" == "0" ]] || { echo "ERROR: unresolved dylib references"; exit 1; }

echo "==> Ad-hoc signing (sideloaders re-sign with your identity)"
for f in "${APP}/Frameworks/"*.dylib; do codesign --force --sign - --timestamp=none "$f"; done
codesign --force --sign - --timestamp=none "${APP}/Frameworks/MoltenVK.framework"
codesign --force --sign - --timestamp=none "${APP}"

echo "==> Zipping IPA"
IPA="${OUT_DIR}/GeneralsZH-iOS-${VERSION}-${BUILD_NUMBER}.ipa"
(cd "${OUT_DIR}" && zip -qry "$(basename "${IPA}")" Payload)
ls -lh "${IPA}"
echo "==> Done: ${IPA}"
