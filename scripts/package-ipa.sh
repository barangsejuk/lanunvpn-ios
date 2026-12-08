#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "== Generating Xcode project =="
xcodegen generate

echo "== Building Release iphoneos (arm64) =="
rm -rf build/DerivedData build/Payload dist
xcodebuild build \
  -project LanunVPN.xcodeproj \
  -scheme LanunVPN \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build/DerivedData \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=YES

APP_SRC="build/DerivedData/Build/Products/Release-iphoneos/LanunVPN.app"
if [ ! -d "$APP_SRC" ]; then
  echo "ERROR: LanunVPN.app not found at $APP_SRC"
  exit 1
fi
if [ ! -d "$APP_SRC/PlugIns/LanunTunnel.appex" ]; then
  echo "ERROR: LanunTunnel.appex not embedded inside LanunVPN.app/PlugIns"
  exit 1
fi
if [ ! -f "$APP_SRC/hologram.glb" ]; then
  echo "ERROR: hologram.glb not bundled inside LanunVPN.app"
  exit 1
fi
if [ ! -f "$APP_SRC/Assets.car" ]; then
  echo "ERROR: Assets.car not compiled inside LanunVPN.app"
  exit 1
fi

echo "== Staging Payload and embedding entitlements with ldid =="
mkdir -p build/Payload dist
cp -R "$APP_SRC" build/Payload/LanunVPN.app

ldid -STunnel/LanunTunnel.entitlements "build/Payload/LanunVPN.app/PlugIns/LanunTunnel.appex/LanunTunnel"
ldid -SApp/LanunVPN.entitlements "build/Payload/LanunVPN.app/LanunVPN"

echo "== Creating LanunVPN-3.0.24-original-ios.ipa =="
ditto -c -k --sequesterRsrc --keepParent build/Payload dist/LanunVPN-3.0.24-original-ios.ipa

ls -lh dist/LanunVPN-3.0.24-original-ios.ipa
unzip -l dist/LanunVPN-3.0.24-original-ios.ipa | head -n 60
