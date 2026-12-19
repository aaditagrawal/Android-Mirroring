## What's new in 1.1.0

- Connect over USB or Wi-Fi with guided setup in **Phones**. Saved phones stay
  visible when offline, and you can cancel a reconnect or switch phones.
- Launch favorite Android apps from the menu bar. Press **Shift-Command-T** to
  keep the mirror controls visible.
- `droidctl mcp` supports stateless MCP 2026-07-28 requests, discovery and
  cancellation. Older clients can still use `initialize`. If you capture a
  custom-sized screenshot, pass the same `max_dimension` with coordinates.
- Repeated screenshots reuse the encoded image when the frame hasn't changed.
  The MCP bridge forwards images and UI trees without decoding them again.
- The bridge checks batch arguments before starting and no longer repeats a
  phone action when the app's reply is lost.

The automated checks cover the Mac build, media processing and CLI/MCP behavior.
This release hasn't been tested with a physical Android phone.

## Installation

Precompiled **Apple silicon** build for macOS 14 or later.

1. Download the `arm64.dmg` asset, open it, and drag Android Mirroring to Applications.
2. Install ADB with `brew install --cask android-platform-tools`.
3. Open the app and pair your Android phone. No Xcode or Swift installation is needed.

The app includes `droidctl` for CLI and MCP agent access. See the
[README](https://github.com/aaditagrawal/Android-Mirroring#readme) for setup.

This build is **ad-hoc signed and not Apple-notarized**. macOS may block the
downloaded app. The ZIP is an alternative containing the same app; `.sha256`
files provide checksums. No Intel binary is included in this release.
