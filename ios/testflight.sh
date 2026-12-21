#!/usr/bin/env bash
# Archive FastChat for the iPhone, export it for the App Store, and upload it to
# TestFlight with an App Store Connect API key (the same key and flow as
# FastPlay's ios/testflight.sh). Needs the App Store Connect app record for
# me.masonasons.fastchat.
#
#   ios/testflight.sh              archive, export, upload (internal testers get it once processed)
#   ios/testflight.sh --public     ...and release it to the public testers (the group "Public",
#                                  made if missing, with Apple's beta review)
#   ios/testflight.sh --no-upload  stop after the export (to check that it builds and signs)
#
# The version is APP_VERSION in src/version.h; the build number is the count of
# commits, so each upload's is higher than the last. Signing is by hand, with a
# distribution certificate in the keychain (iPhone Distribution; SIGN_IDENTITY="Apple
# Distribution" for one of those, as GitHub's builds would have) and the
# "FastChat App Store CI" profile installed; automatic signing is not used, so no
# run ever makes a certificate.
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-}"
TEAM="${ASC_TEAM_ID:-9QBYDAX396}"
KEY_ID="${ASC_KEY_ID:-FB9N292RPN}"
ISSUER="${ASC_ISSUER_ID:-02117eeb-7d87-4d4d-bf11-850f80204c4c}"
KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8}"
[ -f "$KEY_PATH" ] || { echo "The App Store Connect key is not at $KEY_PATH" >&2; exit 1; }

VERSION=$(sed -n 's/^#define APP_VERSION "\(.*\)"/\1/p' ../src/version.h)
BUILD=$(git rev-list --count HEAD)
echo "==> FastChat $VERSION ($BUILD)"

xcodegen generate

ARCHIVE="build/FastChat.xcarchive"
EXPORT_DIR="build/export"

echo "==> Archiving"
rm -rf "$ARCHIVE"
xcodebuild archive -project FastChat.xcodeproj -scheme FastChat \
    -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" -derivedDataPath build/dd-archive \
    DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_IDENTITY="${SIGN_IDENTITY:-iPhone Distribution}" \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD"

echo "==> Exporting (App Store)"
rm -rf "$EXPORT_DIR"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" \
    -exportOptionsPlist exportOptions.plist

if [ "$MODE" = "--no-upload" ]; then
    echo "Exported to $EXPORT_DIR; not uploaded."
    exit 0
fi

echo "==> Uploading to TestFlight"
xcrun altool --upload-app -f "$EXPORT_DIR"/*.ipa -t ios --apiKey "$KEY_ID" --apiIssuer "$ISSUER"
echo "Uploaded. Processing in App Store Connect > TestFlight may take a few minutes; internal testers get it then."

if [ "$MODE" != "--public" ]; then
    exit 0
fi
echo "==> Releasing to the public testers"
python3 -m venv build/asc-venv
build/asc-venv/bin/pip install -q pyjwt cryptography
ASC_KEY_ID="$KEY_ID" ASC_ISSUER_ID="$ISSUER" ASC_KEY_PATH="$KEY_PATH" \
    build/asc-venv/bin/python scripts/testflight-public.py "$BUILD" "$(git log -1 --pretty=%B | grep -v -e '^Co-Authored-By:' -e '^Claude-Session:')"
