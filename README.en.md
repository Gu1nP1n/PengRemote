<p align="center"><img src="assets/mac-icon.png" width="128" height="128" alt="PengRemote"></p>

# PengRemote

**[Download for Apple Silicon](https://github.com/Gu1nP1n/PengRemote/releases/latest)** · macOS 13+ · SwiftUI

[Русский](README.md) · English

Control your Mac from Safari on iPhone or iPad over your local network. The macOS menu bar app serves the remote directly from your Mac.

## Contents

- [Features](#features)
- [Technology and requirements](#technology-and-requirements)
- [Getting started](#getting-started)
- [Project structure](#project-structure)
- [Building from source](#building-from-source)
- [Access and sessions](#access-and-sessions)
- [Testing](#testing)
- [License](#license)
- [Author](#author)

## Features

- The panel opens when you launch or reopen the app. Devices (Устройства) shows valid sessions with device type, IP address and last request time. Click Отключить to revoke a single session.
- Control playback, volume and full-screen mode.
- Move the pointer, left-click, right-click or double-tap and hold to drag.
- Scroll and zoom with two fingers. Swipe with three to switch desktops or view windows.
- Type directly into the active window. Use shortcuts and Fn combinations such as Fn + ⌫ for forward delete.
- Adjust pointer speed and choose English or Russian in remote settings. Russian is the default. Your browser remembers the choice for the current address.

## Technology and requirements

Requires macOS 13 or later, Safari on iPhone or iPad and a shared IPv4 network. SwiftUI powers the menu bar interface, Network.framework serves the remote, and Core Graphics handles input. The browser client uses HTML, CSS and JavaScript.

## Getting started

[Build from source](#building-from-source) or open the [Apple Silicon DMG](https://github.com/Gu1nP1n/PengRemote/releases/download/v1.0.1/PengRemote-1.0.1-macOS-arm64.dmg), drag PengRemote to Applications and eject the image.

### If macOS blocks the first launch

This build is signed locally and has not been notarized by Apple. If macOS says Apple could not verify the app, proceed only if you trust the source and the file.

1. Click **Done** in the warning.
2. Go to **System Settings → Privacy & Security** and scroll to **Security**.
3. Click **Open Anyway** next to PengRemote and confirm. If the button is missing, try opening the app from Applications again. The option lasts about an hour.

This exception applies only to PengRemote. If macOS reports malware or a damaged file, do not open it. [Apple’s guide](https://support.apple.com/guide/mac-help/mh40616/mac).

### Pair your remote


1. Open `PengRemote.app`. Click «Запросить доступ» and choose Open System Settings in the macOS prompt. If the prompt is missing or dismissed, click «Открыть настройки доступа» in PengRemote. Enable PengRemote under Accessibility. The app relaunches automatically.
2. Allow local network access when prompted. If several networks appear, select your home network and click «Запустить пульт» (Start remote).
3. Scan the QR code or open the displayed address in Safari. Type or paste the PIN from your Mac. Pairing starts automatically after the sixth digit.
4. Tap the sliders icon, then choose «Язык» → English. To save the remote, choose Share → Add to Home Screen in Safari.

### Mac app language

Open the gear menu and choose Русский or English. Russian is the default. The Mac app saves your choice separately from the web remote.

### Persistent address in 1.1.0

Wait for “QR Bonjour”. The default address uses the Mac name transliterated to Latin letters and digits, e.g. `http://pengremote-macbookair2.local:8765/` for MacBook Air 2. This name is visible on the local network. Click the gear, disable «Использовать имя Mac» and enter 1–32 ASCII letters or digits, e.g. `Office2`. Click «Сохранить» to save. If the name is taken, the app appends a number and remembers the address. Recreate your shortcut using the QR code after a change.

Select Bonjour or IP below the QR code. The copy button copies the full URL including http:// and the port. Only the IP address appears when Bonjour is unavailable. Switching addresses may require another login and language selection. If the IP changes, the app tries to restart on the same interface with a new PIN. Guest Wi-Fi may block discovery or direct connections. Use a trusted network. A local name does not authenticate the Mac or encrypt HTTP.

### Launch at login in 1.1.0

Launch PengRemote from Applications, click the gear and enable «Запускать при входе в macOS». If approval is pending, click «Настройки автозапуска» and allow PengRemote. This switch applies immediately. Save the network name separately.

The «Защита PIN» switch is available in settings while the server is running. Click «Сбросить» to restore the Mac name, enable PIN protection and disable launch at login. An existing PIN stays unchanged.

Stopping the remote keeps the server off across launches until you click «Запустить пульт». Quitting the app leaves the login setting unchanged.

## Project structure

Native build and test files.

| Path | Purpose |
|---|---|
| `scripts/AppIcon.swift` | Generate the rounded macOS app icon |
| `Build.command` | Bundle creation and local signing |
| `macOS/PengRemote.swift` | Menu, QR code and permissions |
| `macOS/Bonjour.swift` | Local name registration |
| `macOS/Preferences.swift` | Mac settings and login item management |
| `macOS/ru.lproj/`, `macOS/en.lproj/` | Mac app translations and system permission descriptions |
| `macOS/Server.swift` | Network interfaces and HTTP |
| `macOS/WebSocket.swift` | WebSocket handshake and message framing |
| `macOS/Remote.swift` | Sessions and command validation |
| `macOS/InputEvents.swift` | Mouse, keyboard and media events |
| `macOS/Info.plist` | App metadata |
| `index.html` | Remote layout |
| `remote.js` | Controls, gestures, sessions and translations |
| `remote.css` | Responsive styles |
| `assets/favicon.ico`, `assets/favicon-*.png` | Tab, bookmark and web app icons |
| `app.webmanifest` | Web app metadata |
| `assets/mac-icon.png`, `assets/penguin.svg`, `assets/icon.png`, `assets/apple-touch-icon.png`, `assets/touch-*.png` | Logo and device icons |
| `tests/NativeTests.swift` | Swift integration tests |
| `tests/test_pad.js` | Browser client tests |

## Building from source

Install Command Line Tools with `xcode-select --install` if needed. Quit PengRemote and run these commands from the project root.

```sh
./Build.command
open PengRemote.app
```

The script targets the current Mac architecture, bundles web assets and verifies the ad hoc signature. After verification, the new bundle replaces PengRemote.app in the project root. Temporary build files are removed automatically. After editing web assets, rebuild and refresh Safari.

## Access and sessions

Use a trusted network. Pairing and session checks use HTTP. Commands use WebSocket with HTTP fallback. Both transports are unencrypted. Avoid typing passwords and never expose port 8765 to the internet. The QR code contains only the address. Disabling the PIN allows any device on the subnet to control your Mac.

Sessions have no time limit. A ninth login evicts the oldest session. Choose Disconnect from Mac to sign out on one device. To revoke all sessions, click «Новый PIN» (New PIN), toggle PIN protection or stop the server.

## Testing

Run from the project root. Browser client tests require Node.js. Swift tests use loopback and simulate input.

```sh
mkdir -p .build
swiftc macOS/Bonjour.swift macOS/InputEvents.swift macOS/Remote.swift macOS/Server.swift macOS/WebSocket.swift tests/NativeTests.swift -o .build/test-native
.build/test-native
node --test tests/test_pad.js
```

## License

PengRemote is available under the [PolyForm Noncommercial License 1.0.0](LICENSE). You may use, modify and distribute the software for noncommercial purposes under its terms. Contact [Gu1nP1n](https://github.com/Gu1nP1n) for separate commercial permission.

Required Notice: Copyright 2026 Gu1nP1n

## Author

[Gu1nP1n](https://github.com/Gu1nP1n)
