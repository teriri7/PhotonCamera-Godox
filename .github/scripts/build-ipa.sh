#!/bin/bash
set -euo pipefail

: "${IOS_CERTIFICATE_BASE64:?Configure the Apple Distribution PKCS#12 secret}"
: "${IOS_CERTIFICATE_PASSWORD:?Configure the PKCS#12 password secret}"
: "${IOS_PROFILE_BASE64:?Configure the Ad Hoc provisioning profile secret}"
: "${RUNNER_TEMP:?Run this script on a GitHub macOS runner}"

umask 077
work="$(mktemp -d "$RUNNER_TEMP/godox-signing.XXXXXX")"
keychain="$work/signing.keychain-db"
profile_destination=""
cleanup() {
  if [[ -n "$profile_destination" ]]; then rm -f -- "$profile_destination"; fi
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -rf -- "$work"
}
trap cleanup EXIT

printf '%s' "$IOS_CERTIFICATE_BASE64" | base64 -D > "$work/certificate.p12"
printf '%s' "$IOS_PROFILE_BASE64" | base64 -D > "$work/profile.mobileprovision"
security cms -D -i "$work/profile.mobileprovision" > "$work/profile.plist"

python3 - "$work/profile.plist" "$work" <<'PY'
import datetime
import pathlib
import plistlib
import re
import sys
import uuid

profile = plistlib.loads(pathlib.Path(sys.argv[1]).read_bytes())
entitlements = profile['Entitlements']
if not profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices') or entitlements.get('get-task-allow'):
    raise SystemExit('Use an Ad Hoc distribution provisioning profile with the target iPhone registered.')
if profile['ExpirationDate'].replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
    raise SystemExit('The provisioning profile has expired.')
team = profile['TeamIdentifier'][0]
bundle = entitlements['application-identifier'].split('.', 1)[1]
identifier = str(uuid.UUID(profile['UUID'])).upper()
if not re.fullmatch(r'[A-Z0-9]{10}', team) or not re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', bundle):
    raise SystemExit('Use a provisioning profile with an explicit App ID.')
work = pathlib.Path(sys.argv[2])
for name, value in [('team', team), ('bundle', bundle), ('profile-id', identifier)]:
    (work / name).write_text(value, encoding='ascii')
PY

team="$(cat "$work/team")"
bundle="$(cat "$work/bundle")"
profile_id="$(cat "$work/profile-id")"
password="$(openssl rand -hex 24)"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/certificate.p12" -k "$keychain" -P "$IOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain"
security list-keychains -d user -s "$keychain"

profile_directory="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profile_directory"
profile_destination="$profile_directory/$profile_id.mobileprovision"
cp "$work/profile.mobileprovision" "$profile_destination"

xcodebuild -project GodoxRawIOS.xcodeproj -scheme GodoxRawIOS \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/build" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Distribution' \
  DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" \
  PROVISIONING_PROFILE_SPECIFIER="$profile_id" CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" build

app="$work/build/Build/Products/Release-iphoneos/GodoxRawIOS.app"
codesign --verify --strict --deep "$app"
cmp "$work/profile.mobileprovision" "$app/embedded.mobileprovision"
mkdir -p "$work/Payload" artifacts
ditto "$app" "$work/Payload/GodoxRawIOS.app"
ditto -c -k --keepParent "$work/Payload" artifacts/GodoxRawIOS.ipa
