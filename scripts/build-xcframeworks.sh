#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
FRAMEWORKS_DIR="$ROOT_DIR/Frameworks"

mkdir -p "$BUILD_DIR" "$FRAMEWORKS_DIR"

# 1. Ensure Go 1.27.4 toolchain is available
GO_VER="go1.27.4"
UNAME_ARCH="$(uname -m)"
if [ "$UNAME_ARCH" = "arm64" ]; then
  GO_ARCH="arm64"
else
  GO_ARCH="amd64"
fi

CURRENT_GO="$(command -v go >/dev/null 2>&1 && go version || true)"
if [[ "$CURRENT_GO" != *"go1.27"* ]]; then
  echo "== Installing $GO_VER for darwin-$GO_ARCH =="
  GO_TMP="/tmp/go-toolchain"
  if [ ! -x "$GO_TMP/go/bin/go" ]; then
    rm -rf "$GO_TMP" && mkdir -p "$GO_TMP"
    curl -fsSL --retry 3 --max-time 300 -o /tmp/go.tgz "https://go.dev/dl/${GO_VER}.darwin-${GO_ARCH}.tar.gz"
    tar -C "$GO_TMP" -xzf /tmp/go.tgz
    rm -f /tmp/go.tgz
  fi
  export PATH="$GO_TMP/go/bin:$PATH"
fi
go version

# 2. Clone and patch Xray-core v26.11.9
XRAY_DIR="$BUILD_DIR/xray-core"
if [ ! -d "$XRAY_DIR/.git" ]; then
  rm -rf "$XRAY_DIR"
  git clone --depth 1 --branch v26.11.9 https://github.com/XTLS/Xray-core.git "$XRAY_DIR"
fi

echo "== Applying plaintext-VLESS patch to Xray-core v26.11.9 =="
python3 - "$XRAY_DIR/infra/conf/xray.go" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = '''\t\tif requiresTransportSecurity(vlessCfg.Address) {
\t\t\treturn errors.New("vless without TLS or other encryption is prohibited unless the server address is a private IP or domain")
\t\t}'''
new = '''\t\t// LanunVPN legacy patch parity: allow plaintext VLESS on user-configured public servers
\t\t_ = requiresTransportSecurity'''
if new in s:
    print("Patch already applied:", p)
else:
    assert s.count(old) == 1, f"Expected 1 guard block, found {s.count(old)}"
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print("Patched:", p)
PY

# 3. Build LanunCore.xcframework (Go c-archive for iphoneos/arm64)
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
CC_BIN="$(xcrun --sdk iphoneos -f clang)"
CXX_BIN="$(xcrun --sdk iphoneos -f clang++)"
FLAGS="-isysroot ${SDK_PATH} -miphoneos-version-min=15.0 -arch arm64"

echo "== Resolving Go modules and building liblanuncore.a =="
cd "$ROOT_DIR/core"
go mod tidy

mkdir -p "$BUILD_DIR/lanuncore-ios" "$BUILD_DIR/lanuncore-headers"
CGO_ENABLED=1 \
GOOS=ios \
GOARCH=arm64 \
GOFLAGS="-tags=ios" \
CC="$CC_BIN" \
CXX="$CXX_BIN" \
CGO_CFLAGS="$FLAGS" \
CGO_CXXFLAGS="$FLAGS" \
CGO_LDFLAGS="$FLAGS" \
go build -trimpath -ldflags="-s -w -buildid=" -buildmode=c-archive -o "$BUILD_DIR/lanuncore-ios/liblanuncore.a" .

cp "$BUILD_DIR/lanuncore-ios/liblanuncore.h" "$BUILD_DIR/lanuncore-headers/liblanuncore.h"
cat > "$BUILD_DIR/lanuncore-headers/module.modulemap" <<'EOF'
module LanunCore {
    header "liblanuncore.h"
    export *
}
EOF

rm -rf "$FRAMEWORKS_DIR/LanunCore.xcframework"
xcodebuild -create-xcframework \
  -library "$BUILD_DIR/lanuncore-ios/liblanuncore.a" \
  -headers "$BUILD_DIR/lanuncore-headers" \
  -output "$FRAMEWORKS_DIR/LanunCore.xcframework"

# 4. Clone and build HevSocks5Tunnel.xcframework (2.14.4)
HEV_DIR="$BUILD_DIR/hev-socks5-tunnel"
if [ ! -d "$HEV_DIR/.git" ]; then
  rm -rf "$HEV_DIR"
  git clone --recursive --depth 1 --branch 2.14.4 https://github.com/heiher/hev-socks5-tunnel.git "$HEV_DIR"
fi

echo "== Building HevSocks5Tunnel.xcframework =="
cd "$HEV_DIR"
make clean || true
make PP="$CC_BIN" CC="$CC_BIN" \
  CFLAGS="-arch arm64 -isysroot ${SDK_PATH} -miphoneos-version-min=15.0" \
  LFLAGS="-arch arm64 -isysroot ${SDK_PATH} -miphoneos-version-min=15.0" \
  static

mkdir -p "$BUILD_DIR/hev-ios" "$BUILD_DIR/hev-headers"
libtool -static -o "$BUILD_DIR/hev-ios/libhev-socks5-tunnel.a" \
  bin/libhev-socks5-tunnel.a \
  third-part/lwip/bin/liblwip.a \
  third-part/yaml/bin/libyaml.a \
  third-part/hev-task-system/bin/libhev-task-system.a

cp src/hev-main.h "$BUILD_DIR/hev-headers/hev-main.h"
if [ -f module.modulemap ]; then
  cp module.modulemap "$BUILD_DIR/hev-headers/module.modulemap"
else
  cat > "$BUILD_DIR/hev-headers/module.modulemap" <<'EOF'
module HevSocks5Tunnel {
    header "hev-main.h"
    export *
}
EOF
fi

rm -rf "$FRAMEWORKS_DIR/HevSocks5Tunnel.xcframework"
xcodebuild -create-xcframework \
  -library "$BUILD_DIR/hev-ios/libhev-socks5-tunnel.a" \
  -headers "$BUILD_DIR/hev-headers" \
  -output "$FRAMEWORKS_DIR/HevSocks5Tunnel.xcframework"

echo "== XCFrameworks ready =="
ls -lh "$FRAMEWORKS_DIR"
