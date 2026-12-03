#!/bin/zsh
# Build TetheriOS and install it on a real iPhone or iPad, signed with a development
# provisioning profile downloaded from the developer portal. Xcode needs no signed-in account:
# the app is built unsigned, then signed here with the profile.
#
# The profile must be for fr.lauriat.tether.ios with App Groups (group.fr.lauriat.tether),
# Push Notifications and Time Sensitive Notifications, and must list the device.
#
# Usage: Scripts/install-ios-device.sh <device-udid> <profile.mobileprovision> [signing-identity-sha1]
#   device-udid   the hardware UDID (00008xxx-…): `xcrun xctrace list devices`
#   identity      default: the first keychain identity whose certificate is in the profile
set -euo pipefail

device=${1:?device UDID}
profile=${2:?path to the .mobileprovision}
profile=${profile:A}
[[ -r $profile ]] || { echo "cannot read $profile" >&2; exit 1; }

root=${0:A:h:h}
work=$(mktemp -d -t tether-device)
trap 'rm -rf "$work"' EXIT

security cms -D -i "$profile" > "$work/profile.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$work/profile.plist"; }
team=$(pb 'TeamIdentifier:0')
app_id=$(pb 'Entitlements:application-identifier')
bundle_id=${app_id#"$team."}
[[ $bundle_id == fr.lauriat.tether.ios ]] || { echo "profile is for $bundle_id; project.yml builds fr.lauriat.tether.ios" >&2; exit 1; }
for key in com.apple.security.application-groups aps-environment com.apple.developer.usernotifications.time-sensitive get-task-allow; do
  pb "Entitlements:$key" >/dev/null 2>&1 || { echo "profile lacks the $key entitlement" >&2; exit 1; }
done
aps=$(pb 'Entitlements:aps-environment')

# Signing identity: one of the profile's certificates that has a private key in the keychain.
if (( $# >= 3 )); then
  identity=$3
else
  keychain=$(security find-identity -v -p codesigning | awk '{print $2}')
  identity=
  i=0
  while pb "DeveloperCertificates:$i" >/dev/null 2>&1; do
    python3 -I -c 'import plistlib,sys; sys.stdout.buffer.write(plistlib.load(open(sys.argv[1],"rb"))["DeveloperCertificates"][int(sys.argv[2])])' \
      "$work/profile.plist" $i > "$work/cert.der"
    sha=$(openssl x509 -inform der -in "$work/cert.der" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
    if print -r -- "$keychain" | grep -qx "$sha"; then identity=$sha; break; fi
    i=$((i + 1))
  done
  [[ -n $identity ]] || { echo "no keychain identity matches a certificate in the profile" >&2; exit 1; }
fi

cat > "$work/app.entitlements" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>application-identifier</key><string>$app_id</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
<key>get-task-allow</key><true/>
<key>keychain-access-groups</key><array><string>$app_id</string></array>
<key>com.apple.security.application-groups</key><array><string>group.fr.lauriat.tether</string></array>
<key>aps-environment</key><string>$aps</string>
<key>com.apple.developer.usernotifications.time-sensitive</key><true/>
</dict></plist>
EOF

cd "$root"
xcodegen -q
log=${TMPDIR:-/tmp}/tether-device-build.log
if ! xcodebuild -project Tether.xcodeproj -scheme TetheriOS -configuration Debug \
     -destination "id=$device" -derivedDataPath "$work/dd" CODE_SIGNING_ALLOWED=NO build > "$log" 2>&1; then
  tail -30 "$log" >&2
  echo "build failed; full log: $log" >&2
  exit 1
fi

app="$work/dd/Build/Products/Debug-iphoneos/TetheriOS.app"
cp "$profile" "$app/embedded.mobileprovision"
find "$app" \( -name '*.dylib' -o -name '*.framework' \) -prune -exec codesign -f -s "$identity" {} \;
codesign -f -s "$identity" --entitlements "$work/app.entitlements" "$app"
codesign -v --strict "$app"
xcrun devicectl device install app --device "$device" "$app"
echo "Installed $bundle_id on $device."
