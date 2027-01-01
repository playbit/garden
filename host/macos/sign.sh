#!/bin/sh
# host/macos/sign.sh <identity> <provisionprofile> [<profile>]: Garden.app with
# the identity that opens the vault (docs/vzrun.md 9). Signs
# _build/release/Garden.app, which host/macos/package.sh made, where it is,
# with a Developer ID certificate, the hardened runtime and the application
# identifier that selects the vault's private Keychain group. That is enough
# for the Mac that built it. host/macos/notarize.sh runs this first for the
# others. Nothing here leaves this Mac but the request for Apple's timestamp.
#
#   host/macos/sign.sh "Developer ID Application: Playbit, inc (US) (KBJTKLMMGM)" Garden.provisionprofile .garden-personal
#
# <identity> is a Developer ID Application certificate in the keychain, by
# name or by hash (security find-identity -v -p codesigning lists them).
# <provisionprofile> authorizes Garden's private Keychain group for Developer
# ID distribution. <profile> is the app's own profile, a directory whole or
# from the home folder, for an app that is to live beside another's ~/.garden.
# The signature seals it, so that the Dock, the bundled garden, the agent
# service and garden mcp all find the same one with no environment.
set -eu
_err() { echo "$0: $*" >&2; exit 1; }

[ $# -eq 2 ] || [ $# -eq 3 ] || { echo "usage: $0 <identity> <provisionprofile> [<profile>]" >&2; exit 1; }
identity="$1"
case "$2" in
    /*) provision="$2" ;;
    *) provision="$PWD/$2" ;;
esac
own="${3-}"
[ $# -eq 2 ] || [ -n "$own" ] || _err "the profile's name is empty"
cd "$(dirname "$0")/../.."

out=_build/release
app=$out/Garden.app
[ -f "$app/Contents/Resources/disk.tar.xz" ] \
  || _err "no $app that runs by itself: run host/macos/package.sh first"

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
[ "$allowed" = "$appID" ] || [ "$allowed" = "$prefix.*" ] || _err "$2 authorizes $allowed, expected $appID"
[ "$("$plist" -c 'Print :ProvisionsAllDevices' "$info")" = true ] || _err "$2 is not a Developer ID profile"
cp "$provision" "$app/Contents/embedded.provisionprofile"
cp host/macos/Garden.entitlements "$entitlements"
"$plist" -c "Add :com.apple.application-identifier string $appID" "$entitlements"
"$plist" -c "Add :com.apple.developer.team-identifier string $team" "$entitlements"
"$plist" -c 'Delete :GardenProfile' "$app/Contents/Info.plist" 2>/dev/null || true
# plutil takes the name as it is. A PlistBuddy command has quoting of its own.
[ -z "$own" ] || plutil -replace GardenProfile -string "$own" "$app/Contents/Info.plist"

# The CLI first: code nested in a bundle is signed before the bundle, whose
# signature seals it. The bundle's own is vzrun's, with the virtualization
# and app ID entitlements. The notary service takes only code signed with
# the hardened runtime and a timestamp of Apple's.
codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/garden"
codesign --force --options runtime --timestamp --sign "$identity" \
  --entitlements "$entitlements" "$app"
codesign --verify --strict --deep "$app"
touch "$app" # the bundle's date is its signing's (host/macos/package.sh)
