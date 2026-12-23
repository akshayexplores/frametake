#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

if [[ -z "${FRAMETAKE_SIGNING_IDENTITY:-}" || -z "${FRAMETAKE_NOTARY_PROFILE:-}" ]]; then
  print -u2 'Set FRAMETAKE_SIGNING_IDENTITY to a Developer ID Application identity and FRAMETAKE_NOTARY_PROFILE to a notarytool Keychain profile.'
  exit 2
fi
if [[ "$FRAMETAKE_SIGNING_IDENTITY" != 'Developer ID Application:'* ]]; then
  print -u2 'FRAMETAKE_SIGNING_IDENTITY must be the full name of a Developer ID Application certificate.'
  exit 2
fi
identities="$(security find-identity -v -p codesigning)"
if [[ "$identities" != *"\"$FRAMETAKE_SIGNING_IDENTITY\""* ]]; then
  print -u2 'The Developer ID Application identity and matching private key are missing from Keychain.'
  exit 2
fi

./build.sh --universal
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
output="$PWD/.build/release/$version"
mkdir -p "$output"
app="$output/FrameTake.app"
submission="$output/FrameTake-$version-notary.zip"
archive="$output/FrameTake-$version-macos-universal.zip"

# Start from the current build's resources and sign the same bundle we submit.
ditto .build/FrameTake.app "$app"
codesign --force --sign "$FRAMETAKE_SIGNING_IDENTITY" --options runtime --timestamp \
  --entitlements Resources/HardenedRuntime.entitlements "$app"
codesign --verify --strict --verbose=2 "$app"

ditto -c -k --keepParent "$app" "$submission"
if ! xcrun notarytool submit "$submission" --keychain-profile "$FRAMETAKE_NOTARY_PROFILE" \
    --wait --output-format json > "$output/notarization.json"; then
  if ! plutil -extract id raw "$output/notarization.json" >/dev/null 2>&1; then
    print -u2 "The Apple submission did not return a request ID. See $output/notarization.json"
    exit 1
  fi
fi
notary_status="$(plutil -extract status raw "$output/notarization.json")"
if [[ "$notary_status" != Accepted ]]; then
  id="$(plutil -extract id raw "$output/notarization.json")"
  xcrun notarytool log "$id" --keychain-profile "$FRAMETAKE_NOTARY_PROFILE" "$output/notarization-log.json"
  print -u2 "Apple notarization returned $notary_status. See $output/notarization-log.json"
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
ditto -c -k --keepParent "$app" "$archive"
(cd "$output" && shasum -a 256 "${archive:t}" > "${archive:t}.sha256")
print "$archive"
