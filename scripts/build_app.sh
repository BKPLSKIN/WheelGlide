#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./scripts/build_app.sh [options]

Options:
  --universal     Build a Universal macOS binary (arm64 + x86_64 via lipo)
  --help, -h      Show this help message and exit

Environment Variables:
  WHEELGLIDE_VERSION       CFBundleShortVersionString (default: 1.1.0; alias: APP_VERSION)
  WHEELGLIDE_BUILD_NUMBER  CFBundleVersion (default: 2; alias: BUILD_NUMBER)
  WHEELGLIDE_BUNDLE_ID     CFBundleIdentifier (default: io.github.wheelglide.app; alias: BUNDLE_ID)
  WHEELGLIDE_DISPLAY_NAME  Custom display name override (default: WheelGlide; alias: APP_DISPLAY_NAME)
  WHEELGLIDE_SCRATCH_PATH  SwiftPM scratch build directory (default: <repo>/.build; alias: SCRATCH_PATH)
  WHEELGLIDE_DIST_DIR      Output directory for packaged .app (default: <repo>/dist; alias: DIST_DIR)
  SIGN_MODE                Signing mode: adhoc | development | distribution (default: adhoc)
  SIGN_IDENTITY            Explicit signing identity override for development/distribution
  MIN_MACOS_VERSION        LSMinimumSystemVersion (default: 14.0)
EOF
}

BUILD_UNIVERSAL=0
for arg in "$@"; do
    case "${arg}" in
        --universal)
            BUILD_UNIVERSAL=1
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option '${arg}'. Run with --help for usage." >&2
            exit 64
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
SCRATCH_PATH="${WHEELGLIDE_SCRATCH_PATH:-${SCRATCH_PATH:-${PROJECT_ROOT}/.build}}"
DIST_DIR="${WHEELGLIDE_DIST_DIR:-${DIST_DIR:-${PROJECT_ROOT}/dist}}"

EXECUTABLE_NAME="WheelGlide"
APP_NAME="${WHEELGLIDE_APP_NAME:-${APP_NAME:-WheelGlide}}"
BUNDLE_ID="${WHEELGLIDE_BUNDLE_ID:-${BUNDLE_ID:-io.github.wheelglide.app}}"
RAW_APP_VERSION="${WHEELGLIDE_VERSION:-${APP_VERSION:-1.1.0}}"
APP_VERSION="${RAW_APP_VERSION#v}"
BUILD_NUMBER="${WHEELGLIDE_BUILD_NUMBER:-${BUILD_NUMBER:-2}}"
CUSTOM_DISPLAY_NAME="${WHEELGLIDE_DISPLAY_NAME:-${APP_DISPLAY_NAME:-}}"
EFFECTIVE_DISPLAY_NAME="${CUSTOM_DISPLAY_NAME:-WheelGlide}"
MIN_MACOS_VERSION="${WHEELGLIDE_MIN_MACOS_VERSION:-${MIN_MACOS_VERSION:-14.0}}"
SIGN_MODE="${WHEELGLIDE_SIGN_MODE:-${SIGN_MODE:-adhoc}}"
SIGN_IDENTITY="${WHEELGLIDE_SIGN_IDENTITY:-${SIGN_IDENTITY:-}}"

case "${SIGN_MODE}" in
    adhoc|development|distribution)
        ;;
    *)
        echo "ERROR: Invalid SIGN_MODE='${SIGN_MODE}'. Expected one of: adhoc, development, distribution." >&2
        exit 64
        ;;
esac

mkdir -p "${SCRATCH_PATH}" "${DIST_DIR}"
SCRATCH_PATH_REAL="$(cd "${SCRATCH_PATH}" && pwd -P)"
DIST_DIR_REAL="$(cd "${DIST_DIR}" && pwd -P)"

APP_BUNDLE="${DIST_DIR_REAL}/${APP_NAME}.app"
STAGING_BUNDLE="${DIST_DIR_REAL}/.${APP_NAME}.app.staging.$$"
BACKUP_BUNDLE="${DIST_DIR_REAL}/.${APP_NAME}.app.backup.$$"
CONTENTS_DIR="${STAGING_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
STATUSBAR_RESOURCES_DIR="${RESOURCES_DIR}/StatusBar"
SOURCE_RESOURCES_DIR="${PROJECT_ROOT}/Resources"

cleanup_staging() {
    rm -rf "${STAGING_BUNDLE}"
}
trap cleanup_staging EXIT

cd "${PROJECT_ROOT}"

# Build privacy-hardened Swift/Clang path remapping flags so host paths never leak into Mach-O.
# Swift's -file-prefix-map applies the first matching prefix, so list the most specific paths
# (scratch -> project root -> home) first.
BUILD_FLAGS=(
    -Xswiftc -warnings-as-errors
    -Xswiftc -gnone
    -Xcc -g0
)

if [[ "${SCRATCH_PATH_REAL}" != "${SCRATCH_PATH}" ]]; then
    BUILD_FLAGS+=(
        -Xswiftc -file-prefix-map -Xswiftc "${SCRATCH_PATH_REAL}=/build"
        -Xcc "-ffile-prefix-map=${SCRATCH_PATH_REAL}=/build"
    )
fi

BUILD_FLAGS+=(
    -Xswiftc -file-prefix-map -Xswiftc "${SCRATCH_PATH}=/build"
    -Xswiftc -file-prefix-map -Xswiftc "${PROJECT_ROOT}=/src"
    -Xcc "-ffile-prefix-map=${SCRATCH_PATH}=/build"
    -Xcc "-ffile-prefix-map=${PROJECT_ROOT}=/src"
)

if [[ -n "${HOME:-}" ]]; then
    HOME_REAL="$(cd "${HOME}" 2>/dev/null && pwd -P || printf '%s' "${HOME}")"
    if [[ "${HOME_REAL}" != "${HOME}" ]]; then
        BUILD_FLAGS+=(
            -Xswiftc -file-prefix-map -Xswiftc "${HOME_REAL}=~"
            -Xcc "-ffile-prefix-map=${HOME_REAL}=~"
        )
    fi
    BUILD_FLAGS+=(
        -Xswiftc -file-prefix-map -Xswiftc "${HOME}=~"
        -Xcc "-ffile-prefix-map=${HOME}=~"
    )
fi

rm -rf "${STAGING_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${STATUSBAR_RESOURCES_DIR}"

if [[ "${BUILD_UNIVERSAL}" -eq 1 ]]; then
    echo "==> [1/5] Building Universal Release binary (arm64 + x86_64, Swift 6 strict concurrency)..."
    ARM64_SCRATCH="${SCRATCH_PATH_REAL}/arm64"
    X86_64_SCRATCH="${SCRATCH_PATH_REAL}/x86_64"
    mkdir -p "${ARM64_SCRATCH}" "${X86_64_SCRATCH}"

    swift build \
        -c release \
        --arch arm64 \
        --scratch-path "${ARM64_SCRATCH}" \
        -Xswiftc -file-prefix-map -Xswiftc "${ARM64_SCRATCH}=/build/arm64" \
        -Xcc "-ffile-prefix-map=${ARM64_SCRATCH}=/build/arm64" \
        "${BUILD_FLAGS[@]}"
    ARM64_BIN_DIR="$(swift build -c release --arch arm64 --scratch-path "${ARM64_SCRATCH}" --show-bin-path)"
    ARM64_EXEC="${ARM64_BIN_DIR}/${EXECUTABLE_NAME}"

    swift build \
        -c release \
        --arch x86_64 \
        --scratch-path "${X86_64_SCRATCH}" \
        -Xswiftc -file-prefix-map -Xswiftc "${X86_64_SCRATCH}=/build/x86_64" \
        -Xcc "-ffile-prefix-map=${X86_64_SCRATCH}=/build/x86_64" \
        "${BUILD_FLAGS[@]}"
    X86_64_BIN_DIR="$(swift build -c release --arch x86_64 --scratch-path "${X86_64_SCRATCH}" --show-bin-path)"
    X86_64_EXEC="${X86_64_BIN_DIR}/${EXECUTABLE_NAME}"

    if [[ ! -f "${ARM64_EXEC}" || ! -f "${X86_64_EXEC}" ]]; then
        echo "ERROR: Expected architecture binaries not found (${ARM64_EXEC}, ${X86_64_EXEC})." >&2
        exit 1
    fi

    lipo -create -output "${MACOS_DIR}/${EXECUTABLE_NAME}" "${ARM64_EXEC}" "${X86_64_EXEC}"
    ARCHS="$(lipo -archs "${MACOS_DIR}/${EXECUTABLE_NAME}")"
    echo "    Universal architectures: ${ARCHS}"
else
    echo "==> [1/5] Building native Release binary (Swift 6 strict concurrency)..."
    swift build \
        -c release \
        --scratch-path "${SCRATCH_PATH_REAL}" \
        "${BUILD_FLAGS[@]}"
    BIN_DIR="$(swift build -c release --scratch-path "${SCRATCH_PATH_REAL}" --show-bin-path)"
    EXECUTABLE_SRC="${BIN_DIR}/${EXECUTABLE_NAME}"

    if [[ ! -f "${EXECUTABLE_SRC}" ]]; then
        echo "ERROR: Compiled binary not found at ${EXECUTABLE_SRC}." >&2
        exit 1
    fi

    cp "${EXECUTABLE_SRC}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
fi

echo "==> [2/5] Stripping local debug path symbols & running Mach-O privacy gate..."
strip -x "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod 755 "${MACOS_DIR}/${EXECUTABLE_NAME}"

if LC_ALL=C grep -a -q "/Users/" "${MACOS_DIR}/${EXECUTABLE_NAME}"; then
    echo "ERROR: Private /Users/ path leaked into binary!" >&2
    exit 1
fi

echo "==> [3/5] Staging macOS app bundle resources, icons & bilingual localizations..."
if [[ ! -f "${SOURCE_RESOURCES_DIR}/AppIcon.icns" ]]; then
    echo "ERROR: Missing application icon ${SOURCE_RESOURCES_DIR}/AppIcon.icns" >&2
    exit 1
fi
cp "${SOURCE_RESOURCES_DIR}/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"

REQUIRED_STATUSBAR_ICONS=(
    "menubar_active.png"
    "menubar_active@2x.png"
    "menubar_paused.png"
    "menubar_paused@2x.png"
    "menubar_warning.png"
    "menubar_warning@2x.png"
)
for icon_file in "${REQUIRED_STATUSBAR_ICONS[@]}"; do
    if [[ ! -f "${SOURCE_RESOURCES_DIR}/StatusBar/${icon_file}" ]]; then
        echo "ERROR: Missing menu bar template icon ${SOURCE_RESOURCES_DIR}/StatusBar/${icon_file}" >&2
        exit 1
    fi
done
cp "${SOURCE_RESOURCES_DIR}/StatusBar/"*.png "${STATUSBAR_RESOURCES_DIR}/"

for lang_dir in "en.lproj" "zh-Hans.lproj"; do
    if [[ ! -d "${SOURCE_RESOURCES_DIR}/${lang_dir}" ]]; then
        echo "ERROR: Missing localization bundle ${SOURCE_RESOURCES_DIR}/${lang_dir}" >&2
        exit 1
    fi
    mkdir -p "${RESOURCES_DIR}/${lang_dir}"
    cp "${SOURCE_RESOURCES_DIR}/${lang_dir}/"*.strings "${RESOURCES_DIR}/${lang_dir}/"
    if [[ -n "${CUSTOM_DISPLAY_NAME}" ]]; then
        ESCAPED_DISPLAY_NAME="${CUSTOM_DISPLAY_NAME//\\/\\\\}"
        ESCAPED_DISPLAY_NAME="${ESCAPED_DISPLAY_NAME//\"/\\\"}"
        cat > "${RESOURCES_DIR}/${lang_dir}/InfoPlist.strings" <<STRINGS
"CFBundleDisplayName" = "${ESCAPED_DISPLAY_NAME}";
"CFBundleName" = "${ESCAPED_DISPLAY_NAME}";
STRINGS
    fi
    for strings_file in "${RESOURCES_DIR}/${lang_dir}/"*.strings; do
        plutil -lint "${strings_file}" >/dev/null
    done
done

cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>${EFFECTIVE_DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS_VERSION}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"
plutil -lint "${CONTENTS_DIR}/Info.plist" >/dev/null

if LC_ALL=C grep -rn -a -q "/Users/" "${STAGING_BUNDLE}"; then
    echo "ERROR: Private /Users/ path leaked into staged app bundle!" >&2
    exit 1
fi

echo "==> [4/5] Signing staged bundle (SIGN_MODE=${SIGN_MODE}, BUNDLE_ID=${BUNDLE_ID}, no --deep)..."
xattr -cr "${STAGING_BUNDLE}"

sign_nested_code_if_present() {
    local sign_args=("$@")
    local nested_dirs=(
        "${CONTENTS_DIR}/Frameworks"
        "${CONTENTS_DIR}/PlugIns"
        "${CONTENTS_DIR}/XPCServices"
        "${CONTENTS_DIR}/Helpers"
    )
    for dir in "${nested_dirs[@]}"; do
        if [[ -d "${dir}" ]]; then
            while IFS= read -r -d '' item; do
                codesign --force "${sign_args[@]}" "${item}"
            done < <(find "${dir}" -maxdepth 2 \( -name "*.dylib" -o -name "*.framework" -o -name "*.xpc" -o -name "*.app" \) -print0)
        fi
    done
}

find_signing_identity() {
    local pattern="$1"
    { security find-identity -v -p codesigning 2>/dev/null || true; } \
        | awk -F'"' -v pat="${pattern}" '$0 ~ pat { print $2; exit }'
}

case "${SIGN_MODE}" in
    adhoc)
        echo "    Using explicit ad-hoc signature (-)"
        sign_nested_code_if_present --sign -
        codesign --force --identifier "${BUNDLE_ID}" --sign - "${MACOS_DIR}/${EXECUTABLE_NAME}"
        codesign --force --identifier "${BUNDLE_ID}" --sign - "${STAGING_BUNDLE}"
        ;;
    development)
        RESOLVED_IDENTITY="${SIGN_IDENTITY:-}"
        if [[ -z "${RESOLVED_IDENTITY}" ]]; then
            RESOLVED_IDENTITY="$(find_signing_identity 'Apple Development:')"
        fi
        if [[ -z "${RESOLVED_IDENTITY}" ]]; then
            echo "ERROR: SIGN_MODE=development requested, but no 'Apple Development' certificate was found." >&2
            exit 1
        fi
        echo "    Using Apple Development certificate: ${RESOLVED_IDENTITY}"
        sign_nested_code_if_present --sign "${RESOLVED_IDENTITY}"
        codesign --force --sign "${RESOLVED_IDENTITY}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
        codesign --force --sign "${RESOLVED_IDENTITY}" "${STAGING_BUNDLE}"
        ;;
    distribution)
        RESOLVED_IDENTITY="${SIGN_IDENTITY:-}"
        if [[ -z "${RESOLVED_IDENTITY}" ]]; then
            RESOLVED_IDENTITY="$(find_signing_identity 'Developer ID Application:')"
        fi
        if [[ -z "${RESOLVED_IDENTITY}" ]]; then
            echo "ERROR: SIGN_MODE=distribution requested, but no 'Developer ID Application' certificate was found." >&2
            exit 1
        fi
        echo "    Using Developer ID Application certificate (Hardened Runtime + Timestamp): ${RESOLVED_IDENTITY}"
        sign_nested_code_if_present --options runtime --timestamp --sign "${RESOLVED_IDENTITY}"
        codesign --force --options runtime --timestamp --sign "${RESOLVED_IDENTITY}" "${MACOS_DIR}/${EXECUTABLE_NAME}"
        codesign --force --options runtime --timestamp --sign "${RESOLVED_IDENTITY}" "${STAGING_BUNDLE}"
        ;;
esac

echo "==> [5/5] Verifying code signature, re-checking binary privacy & atomically swapping bundle..."
codesign --verify --strict --verbose=2 "${STAGING_BUNDLE}"

if LC_ALL=C grep -a -q "/Users/" "${MACOS_DIR}/${EXECUTABLE_NAME}"; then
    echo "ERROR: Private /Users/ path leaked into signed binary!" >&2
    exit 1
fi

rm -rf "${BACKUP_BUNDLE}"
if [[ -d "${APP_BUNDLE}" ]]; then
    mv "${APP_BUNDLE}" "${BACKUP_BUNDLE}"
fi

if mv "${STAGING_BUNDLE}" "${APP_BUNDLE}"; then
    rm -rf "${BACKUP_BUNDLE}"
else
    if [[ -d "${BACKUP_BUNDLE}" ]]; then
        mv "${BACKUP_BUNDLE}" "${APP_BUNDLE}" || true
    fi
    echo "ERROR: Failed to swap staged bundle into ${APP_BUNDLE}" >&2
    exit 1
fi

echo "✅ Packaged successfully: ${APP_BUNDLE}"
