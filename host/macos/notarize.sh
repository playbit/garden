#!/bin/sh
# host/macos/notarize.sh <identity> <notary-profile> <provisionprofile>: Garden.app for another Mac
# (docs/vzrun.md 9). host/macos/package.sh makes _build/release/Garden.app,
# the app that runs by itself, and signs it ad hoc, which the Mac that
# built it runs and no other does without its person overriding
# Gatekeeper. This signs that app with a Developer ID certificate and the
# hardened runtime, has Apple's notary service check it and staples the
# ticket to it, so that Gatekeeper opens it on a Mac that has never seen
# it:
#
#   host/macos/notarize.sh "Developer ID Application: Playbit, inc (US) (KBJTKLMMGM)" playbit-notarytool-password Garden.provisionprofile
#
# <identity> is a Developer ID Application certificate in the keychain, by
# name or by hash (security find-identity -v -p codesigning lists them).
# <notary-profile> is a keychain profile of notarytool's, which holds an Apple
# account's credentials (xcrun notarytool store-credentials <profile> makes
# one, once). <provisionprofile> authorizes Garden's private Keychain group
# for Developer ID distribution. Apple keeps a record of the submission
# under the notary account.
#
# Signs _build/release/Garden.app where it is, the one that was packaged
# and tried, and writes _build/release/Garden.zip, the app zipped to hand
# over. Run by hand, never by make, after host/macos/package.sh.
set -eu
_err() { echo "$0: $*" >&2; exit 1; }

[ $# -eq 3 ] || { echo "usage: $0 <identity> <notary-profile> <provisionprofile>" >&2; exit 1; }
identity="$1"
profile="$2"
case "$3" in
    /*) provision="$3" ;;
    *) provision="$PWD/$3" ;;
esac
cd "$(dirname "$0")/../.."

out=_build/release
app=$out/Garden.app
zip=$out/Garden.zip
log=$out/notarytool.log
[ -f "$app/Contents/Resources/disk.tar.xz" ] \
  || _err "no $app that runs by itself: run host/macos/package.sh first"
rm -f "$zip" "$log"

# The app ID in the signed entitlement selects the vault's private Keychain
# group. Developer ID updates keep that group across certificate renewals.
info=$out/provision.plist
entitlements=$out/Garden.entitlements
security cms -D -i "$provision" -o "$info"
plist=/usr/libexec/PlistBuddy
team=$("$plist" -c 'Print :TeamIdentifier:0' "$info")
prefix=$("$plist" -c 'Print :ApplicationIdentifierPrefix:0' "$info")
bundle=$("$plist" -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")
appID=$prefix.$bundle
allowed=$("$plist" -c 'Print :Entitlements:com.apple.application-identifier' "$info")
[ "$allowed" = "$appID" ] || [ "$allowed" = "$prefix.*" ] || _err "$3 authorizes $allowed, expected $appID"
[ "$("$plist" -c 'Print :ProvisionsAllDevices' "$info")" = true ] || _err "$3 is not a Developer ID profile"
cp "$provision" "$app/Contents/embedded.provisionprofile"
cp host/macos/Garden.entitlements "$entitlements"
"$plist" -c "Add :com.apple.application-identifier string $appID" "$entitlements"
"$plist" -c "Add :com.apple.developer.team-identifier string $team" "$entitlements"

# The CLI, frontend and LLVM helper first: code nested in a bundle is signed before the
# bundle, whose signature seals it. The bundle's own is vzrun's, with the
# virtualization and app ID entitlements. The notary service takes only code signed
# with the hardened runtime and a timestamp of Apple's.
codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/garden"
codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/garden-llvm"
codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/app-backend"
codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/lang"
codesign --force --options runtime --timestamp --sign "$identity" \
  --entitlements "$entitlements" "$app"
codesign --verify --strict --deep "$app"

# ditto makes the zip: one made by zip(1) is not a bundle the service reads.
# Without extended attributes: macOS puts com.apple.provenance on every file
# here, which a zip carries as a ._ entry beside each, and unzip(1) on the
# other Mac makes files of those, which the bundle's seal does not know.
# notarytool exits 0 for a submission the service looked at and refused, so
# its word is read: on anything but Accepted, the service's log says why,
# when there is a submission to ask about. There is none when notarytool
# could not read the profile, as with the Mac's screen locked.
zipped() { ditto -c -k --keepParent --norsrc --noextattr "$app" "$zip"; }
zipped
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait 2>&1 | tee "$log"
if ! grep -q 'status: Accepted' "$log"; then
  id=$(sed -n 's/^ *id: *//p' "$log" | head -1)
  [ -z "$id" ] || xcrun notarytool log "$id" --keychain-profile "$profile" >&2
  _err "notarytool did not report $zip accepted: its lines are above and in $log"
fi

# The ticket is stapled into the bundle, so the zip is made again from it,
# with the bundle's modification date this moment: a zip carries it to
# where the app is unpacked, and it is what tells macOS that an app put
# where an earlier one was is another (host/macos/package.sh).
xcrun stapler staple "$app"
touch "$app"
rm "$zip"
zipped
spctl --assess --type execute --verbose=2 "$app"
echo "$zip"
