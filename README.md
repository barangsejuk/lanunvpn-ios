# LanunVPN for iOS (`v3.0.41`)

Native SwiftUI + `NEPacketTunnelProvider` iOS port of **LanunVPN 3.0.41** for iPhone and iPad (`iOS 15.0+`, `arm64`).

> **Download Latest Build:** [**`LanunVPN-3.0.41-original-ios.ipa` (Build 41)**](https://github.com/barangsejuk/lanunvpn-ios/releases/latest)
>
> *Note: Tiada TestFlight sebab modal Apple $99/tahun keras. Install the unsigned `.ipa` directly using **TrollStore**, **Signing Certificates**, or **iLoader** below.*

---

## Need a VPN Profile or Subscription?

LanunVPN is a client app and requires an active VPN or SSH server node to connect. Looking to get a ready-to-use LanunVPN subscription, node config, or setup support? Reach out directly on Telegram:

- **Buy VPN / Contact on Telegram:** [**t.me/Lanunvpn (`@Lanunvpn`)**](https://t.me/Lanunvpn)

---

## Credits & Acknowledgements

- **Lanun Community**: Original LanunVPN project, UI artwork, protocol ecosystem, and community support.
- **[Tuan Faris](https://github.com/tuan-faris)**: Original author and core contributions behind LanunVPN.

---

## Features

- **Original 3.0.41 Console & 3D Hologram (`main` branch)**: Full-resolution original UI textures, interactive 3D `SceneKit` skull hologram (`hologram.glb`), energy-throttled animations, animated scanline, orbital traffic particles, and radar arc (`lite` 2D-only edition is preserved on branch `lite`).
- **Auto Switch & VPN Hotspot (`3.0.41`)**: Background 30-second SOCKS5 TLS health probing with ordered non-SSH backup failover, plus in-tunnel local Proxy hotspot sharing (`SOCKS5 :10808`, `HTTP :10809`, `Shadowsocks aes-128-gcm :10810`, `PAC :18080/proxy.pac`) with QR generation and Keychain-protected Wi-Fi hotspot cards.
- **Custom HTTP Upgrade Payloads (`3.0.41`)**: Local Xray-to-TLS/TCP Upgrade bridge supporting `[host]`, `[crlf]`, and `[split]` templates on `VLESS` + `WebSocket` / `HTTPUpgrade`.
- **Multi-Protocol Tunnel Engine (`LanunTunnel.appex`)**:
  - `vless://` (including legacy plaintext VLESS), `vmess://`, `trojan://`, `ss://`, `hysteria2://` / `hy2://`, `wireguard://`, `lanunvpn://node/...`, and custom Xray JSON.
  - `ssh` proxy tunnel with SHA-256 host-key pinning.
  - Powered in-process by **Xray-core**, `golang.org/x/crypto/ssh`, and **HevSocks5Tunnel** (`tun2socks`) with a 28 MiB Go memory cap to stay safely inside iOS's 50 MiB Network Extension limit.
- **Re-Sign Resilient Live Telemetry (Build 35+)**: Streams real-time Download, Upload, and Session Data counters over a `127.0.0.1` loopback UDP bridge + XNU `utun` kernel stat sync, so live speeds continue ticking even when third-party certificate signers change Bundle IDs or strip App Groups.

---

## Installation Guide (How to Use the `.ipa`)

`LanunVPN-3.0.41-original-ios.ipa` is compiled unsigned for `arm64` with `com.apple.developer.networking.networkextension` (`packet-tunnel-provider`) and `group.my.ghostroute.ios` entitlements pre-embedded via `ldid`.

| Install Method | iOS Version | VPN Tunnel Works? | Expiry / Refresh |
| :--- | :--- | :---: | :--- |
| **TrollStore** | iOS 14.0 - 16.6.1, 16.7 RC, 17.0 | Yes | Permanent (no expiry) |
| **Signing Certificate (`.p12` + `.mobileprovision`)** | iOS 15.0 - 18+ | Yes (with Packet Tunnel cert) | Valid for certificate duration (typically 1 year) |
| **iLoader (`iloader.app`)** | iOS 15.0 - 18+ | Paid Apple Dev account only* | 7 days (Free ID) / 1 year (Paid Dev) |

*\*Apple restricts the `packet-tunnel-provider` VPN entitlement to paid Apple Developer certificates and TrollStore. Sideloading with a free Apple ID (or running inside `LiveContainer`) cannot start an iOS system VPN tunnel.*

> **Upgrading from an older build:** Disconnect the VPN inside **LanunVPN** (or **iOS Settings > VPN**) before installing a newer `.ipa` so iOS reloads the updated `LanunTunnel` extension cleanly.

### 1. TrollStore (Recommended on Supported iOS Versions)

1. Download [`LanunVPN-3.0.41-original-ios.ipa`](https://github.com/barangsejuk/lanunvpn-ios/releases/latest) on your iPhone or iPad.
2. Open the **Files** app (or Safari downloads), tap **Share** on the `.ipa`, and select **TrollStore** (or open **TrollStore > `+` > Install IPA File**).
3. Tap **Install**. TrollStore automatically keeps the embedded `packet-tunnel-provider` and App Group entitlements intact without re-signing.
4. Open **LanunVPN**, import a profile (clipboard, subscription URL, QR scan, or manual editor), tap **Connect**, and tap **Allow** when iOS asks to **Add VPN Configurations**.

### 2. Signing Certificates (Feather, ESign, GBox, Scarlet)

Use this method on **iOS 15 / 16 / 17 / 18+** if you have a 1-year UDID signing certificate or personal Apple Developer certificate (`.p12` + `.mobileprovision`) with **Network Extensions (Packet Tunnel)** enabled.

1. **Enable Developer Mode (iOS 16+)**: Go to **Settings > Privacy & Security > Developer Mode**, toggle it **ON**, restart your device, and confirm.
2. Open your on-device signer (**Feather**, **ESign**, **GBox**, or **Scarlet**) and verify your `.p12` certificate and `.mobileprovision` profile are imported.
3. Download [`LanunVPN-3.0.41-original-ios.ipa`](https://github.com/barangsejuk/lanunvpn-ios/releases/latest) and import it into your signer's app library.
4. Sign and install the app:
   - **Important:** Keep plug-ins/extensions enabled (**do not** enable *"Remove All PlugIns"* or *"Strip App Extensions"*), because `PlugIns/LanunTunnel.appex` is the VPN tunnel engine.
   - Default bundle ID re-signing by Feather/ESign is supported automatically in Build 35+.
5. Launch **LanunVPN**, import your VPN/SSH node, tap **Connect**, and approve the iOS **Add VPN Configurations** prompt.

### 3. iLoader (Desktop USB Sideloading on Windows / macOS / Linux)

[**iLoader**](https://iloader.app/) ([`nab138/iloader`](https://github.com/nab138/iloader)) lets you sign and push `.ipa` packages over USB from a desktop computer.

> **Important VPN Entitlement Check:** Because Apple blocks free Apple IDs from signing `NEPacketTunnelProvider` extensions, sign in to iLoader using an **Apple Developer account** that supports `Network Extensions (Packet Tunnel)`. Free Apple ID accounts (and `LiveContainer` installs) will either reject `LanunTunnel.appex` during signing or fail to create the system VPN profile.

1. **Install USB drivers (Windows only)**: Install Apple's desktop **iTunes** (non-Microsoft Store version) so Windows has Apple's `usbmuxd` device drivers (`macOS` includes them out of the box; on `Linux`, install `usbmuxd`).
2. Download and open **iLoader** from [iloader.app](https://iloader.app/), then download [`LanunVPN-3.0.41-original-ios.ipa`](https://github.com/barangsejuk/lanunvpn-ios/releases/latest) to your computer.
3. Connect your iPhone or iPad via USB, unlock the screen, and tap **Trust** on the *Trust This Computer?* prompt.
4. Sign in to **iLoader** with your Apple Account and select your connected device.
5. Import `LanunVPN-3.0.41-original-ios.ipa` in iLoader and start the installation so iLoader signs and pushes the app to your device.
6. On your iPhone or iPad:
   - Go to **Settings > General > VPN & Device Management**, select your Developer App profile, and tap **Trust** (if prompted).
   - On **iOS 16+**, make sure **Settings > Privacy & Security > Developer Mode** is enabled.
7. Open **LanunVPN**, import a node, tap **Connect**, and allow the VPN configuration prompt.

---

## Building From Source (No Local Mac Needed)

This repository builds cleanly on GitHub Actions (`macos-15`) using **XcodeGen**, **Go (`c-archive`)**, **CMake/Clang**, and **`ldid`**:

- `project.yml`: XcodeGen specification for `LanunVPN` (`application`) and `LanunTunnel` (`app-extension`).
- `scripts/build-xcframeworks.sh`: Compiles `LanunCore.xcframework` (Xray-core + Go SSH) and `HevSocks5Tunnel.xcframework` for `ios-arm64`.
- `scripts/package-ipa.sh`: Builds unsigned `Release-iphoneos` binaries, embeds entitlements with `ldid`, and packages `dist/LanunVPN-3.0.41-original-ios.ipa`.
- `.github/workflows/build-ipa.yml`: Automated cloud build workflow (trigger manually anytime via **Actions > Build LanunVPN iOS IPA > Run workflow**).
