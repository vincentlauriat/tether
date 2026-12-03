#!/bin/zsh
# Build TetheriOS and install it on a real iPhone or iPad, signed with a development
# provisioning profile you downloaded from the developer portal. No Xcode account needed.
#
# The profile must be for the app's bundle id (fr.lauriat.tether.ios, or your own) with
# App Groups (group.fr.lauriat.tether), Push Notifications and Time Sensitive Notifications,
# and must list the device.
#
# Usage: Scripts/install-ios-device.sh <device-udid> <profile.mobileprovision> [signing-identity-sha1]
#   device-udid   from `xcrun devicectl list devices`
#   identity      an "Apple Development" identity from `security find-identity -v -p codesigning`
#                 included in the profile (default: the first one in the keychain)
set -euo pipefail

device=${1:?device UDID}
profile=${2:?path to the .mobileprovision}
identity=${3:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}

root=${0:A:h:h}
work=$(mktemp -d -t tether-device)
trap 'rm -rf "$work"' EXIT

security cms -D -i "$profile" > "$work/profile.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$work/profile.plist"; }
team=$(pb 'TeamIdentifier:0')
app_id=$(pb 'Entitlements:application-identifier')
bundle_id=${app_id#"$team."}
[[ $bundle_id == fr.lauriat.tether.ios ]] || { echo "profile is for $bundle_id; project.yml builds fr.lauriat.tether.ios" >&2; exit 1; }

# Build with no entitlements first (automatic signing only knows Xcode-managed profiles),
# then re-sign with the downloaded profile and the full entitlements.
cat > "$work/empty.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict/></plist>
EOF
cat > "$work/app.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>application-identifier</key><string>$app_id</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
<key>get-task-allow</key><true/>
<key>keychain-access-groups</key><array><string>$app_id</string></array>
<key>com.apple.security.application-groups</key><array><string>group.fr.lauriat.tether</string></array>
<key>aps-environment</key><string>development</string>
<key>com.apple.developer.usernotifications.time-sensitive</key><true/>
</dict></plist>
EOF

cd "$root"
xcodegen -q
xcodebuild -project Tether.xcodeproj -scheme TetheriOS -configuration Debug \
  -destination "id=$device" -derivedDataPath "$work/dd" \
  DEVELOPMENT_TEAM="$team" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" \
  CODE_SIGN_ENTITLEMENTS="$work/empty.entitlements" \
  build 2>&1 | grep -E 'error:|BUILD'

app="$work/dd/Build/Products/Debug-iphoneos/TetheriOS.app"
cp "$profile" "$app/embedded.mobileprovision"
find "$app" -name '*.dylib' -exec codesign -f -s "$identity" {} \;
codesign -f -s "$identity" --entitlements "$work/app.entitlements" "$app"
codesign -v --strict "$app"
xcrun devicectl device install app --device "$device" "$app"
echo "Installed $bundle_id on $device."
