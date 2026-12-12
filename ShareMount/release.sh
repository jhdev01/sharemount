#!/bin/bash
# Build a Developer ID–signed, notarized copy of ShareMount that you can give
# to other Macs. The result is build/release/ShareMount-<version>.zip.
#
# Usage:  ./release.sh              build, sign, notarize, staple, verify
#         ./release.sh --no-notarize   build and sign only (quick check)
#
# One-time setup (see "Signing for distribution" in README.md):
#   1. A "Developer ID Application" certificate in your login keychain.
#   2. Notarization credentials saved in your keychain under a profile name:
#        xcrun notarytool store-credentials ShareMount \
#          --apple-id you@example.com --team-id ABCDE12345
#      (it asks for an app-specific password from account.apple.com).
#
# Nothing secret lives in this repo: the certificate and the notarization
# password are read from your keychain. Override the defaults with:
#   SIGN_IDENTITY   default "Developer ID Application"
#   NOTARY_PROFILE  default "ShareMount"
#   DEVELOPMENT_TEAM  default: from Config/Signing.local.xcconfig or the cert
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="ShareMount"
DERIVED="build/DerivedData"
OUT="build/release"
LOCAL_SIGNING="Config/Signing.local.xcconfig"
SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}"
NOTARY_PROFILE="${NOTARY_PROFILE:-ShareMount}"
NOTARIZE=1
[ "${1:-}" = "--no-notarize" ] && NOTARIZE=0

command -v xcodegen >/dev/null || { echo "XcodeGen is missing. Run: brew install xcodegen"; exit 1; }
command -v xcodebuild >/dev/null || { echo "Xcode is missing. Install it from the App Store."; exit 1; }

# --- Find the Developer ID certificate and Team ID ------------------------------
CERT_LINE=$(security find-identity -v -p codesigning | grep "\"${SIGN_IDENTITY}" | head -n1 || true)
if [ -z "${CERT_LINE}" ]; then
    if security find-certificate -c "${SIGN_IDENTITY}" >/dev/null 2>&1; then
        echo "Your \"${SIGN_IDENTITY}\" certificate is in the keychain but macOS doesn't trust it."
        echo "Usually Apple's intermediate certificate is missing. Download and double-click:"
        echo "  https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer"
        exit 1
    fi
    echo "No \"${SIGN_IDENTITY}\" certificate in your keychain."
    echo "Create one in Xcode: Settings → Accounts → your team → Manage Certificates"
    echo "→ + → Developer ID Application. Then run this again."
    exit 1
fi
CERT_NAME=$(echo "${CERT_LINE}" | sed -E 's/.*"(.*)"/\1/')
TEAM="${DEVELOPMENT_TEAM:-}"
if [ -z "${TEAM}" ] && [ -f "${LOCAL_SIGNING}" ]; then
    TEAM=$(sed -nE 's/^ *DEVELOPMENT_TEAM *= *([A-Z0-9]{10}).*/\1/p' "${LOCAL_SIGNING}" | head -n1)
fi
if [ -z "${TEAM}" ]; then
    TEAM=$(echo "${CERT_NAME}" | sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p')
fi
[ -n "${TEAM}" ] || { echo "Couldn't work out your Team ID. Run: DEVELOPMENT_TEAM=ABCDE12345 ./release.sh"; exit 1; }
echo "Signing as: ${CERT_NAME}"

# --- Build ---------------------------------------------------------------------------
echo "Generating project..."
xcodegen generate --quiet

echo "Building Release..."
rm -rf "${DERIVED}/Build/Products/Release/${APP_NAME}.app"
xcodebuild -project "${APP_NAME}.xcodeproj" -scheme "${APP_NAME}" -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "${DERIVED}" -quiet \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="${CERT_NAME}" \
    DEVELOPMENT_TEAM="${TEAM}" \
    PROVISIONING_PROFILE_SPECIFIER= \
    ENABLE_HARDENED_RUNTIME=YES \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    OTHER_CODE_SIGN_FLAGS="--timestamp" \
    build

BUILT="${DERIVED}/Build/Products/Release/${APP_NAME}.app"
[ -d "${BUILT}" ] || { echo "Build finished but ${BUILT} is missing."; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "${BUILT}/Contents/Info.plist")
rm -rf "${OUT}"; mkdir -p "${OUT}"
APP="${OUT}/${APP_NAME}.app"
ditto "${BUILT}" "${APP}"
ZIP="${OUT}/${APP_NAME}-${VERSION}.zip"

echo "Checking the signature..."
codesign --verify --deep --strict --verbose=2 "${APP}"
codesign -dvv "${APP}" 2>&1 | grep -E "^(Authority|TeamIdentifier|Timestamp|Runtime Version)=|flags=" || true

# --- Notarize --------------------------------------------------------------------------
if [ "${NOTARIZE}" = 1 ]; then
    echo "Sending to Apple for notarization (usually a few minutes)..."
    ditto -c -k --keepParent "${APP}" "${OUT}/notarize.zip"
    if ! xcrun notarytool submit "${OUT}/notarize.zip" --keychain-profile "${NOTARY_PROFILE}" --wait; then
        echo "Notarization failed. For the reason, run:"
        echo "  xcrun notarytool log <submission id> --keychain-profile ${NOTARY_PROFILE}"
        exit 1
    fi
    rm -f "${OUT}/notarize.zip"
    xcrun stapler staple "${APP}"
    xcrun stapler validate "${APP}"
fi

# --- Gatekeeper check and package ----------------------------------------------------
echo "Checking Gatekeeper..."
if spctl --assess --type execute --verbose=2 "${APP}"; then
    echo "Gatekeeper accepts the app."
elif [ "${NOTARIZE}" = 0 ]; then
    echo "(Expected: Gatekeeper rejects an app that isn't notarized yet.)"
else
    exit 1
fi

ditto -c -k --keepParent "${APP}" "${ZIP}"
echo "Done: ${ZIP}"
