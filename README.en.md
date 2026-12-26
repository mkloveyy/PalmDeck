# PalmDeck

[简体中文](README.md) · [Download v0.3.1](https://github.com/mkloveyy/PalmDeck/releases/tag/v0.3.1) · [Mac universal ZIP](https://github.com/mkloveyy/PalmDeck/releases/download/v0.3.1/PalmDeck-0.3.1-macOS-universal.zip) · [Android APK](https://github.com/mkloveyy/PalmDeck/releases/download/v0.3.1/PalmDeck-0.3.0.apk) · [SHA256SUMS](https://github.com/mkloveyy/PalmDeck/releases/download/v0.3.1/SHA256SUMS)

Control your Mac from an Android phone over Tailscale. In landscape, the whole screen works as a trackpad. In portrait, you can see the desktop above your fingers. Sitting in front of your Mac? Tap the mode button to turn off the video and use just the trackpad.

![PalmDeck's Android controls with a simulated Mac desktop](assets/demo.gif)

*Rendered with the released Android UI and a simulated Mac desktop. The timing illustrates the gestures and does not measure network latency.*

## Try these gestures

| Action | On your phone |
| --- | --- |
| Point and click | Slide one finger to move the pointer. Tap anywhere to click at the pointer. |
| Right-click or scroll | Tap with two fingers to right-click. Slide both fingers together to scroll. |
| Drag | Touch and hold, then move your finger. |
| Read small text | Pinch to zoom from 1× to 4×. Or select a window and tap **放大窗口** to zoom in on it. Tap **还原** to zoom out. |
| Type | Click a text field. If the keyboard stays hidden, tap the keyboard icon. |
| Rotate | Tap **横屏** for landscape or **竖屏** for portrait. Hold the button to follow system rotation again. |

## Install and pair

You need **Android 9 or later** and **macOS 14 or later**. Connect both devices to the same [Tailscale](https://tailscale.com/download) network. You can leave macOS Screen Sharing off. The app controls are in Chinese.

The v0.3.1 release includes one Mac app for Apple silicon and Intel. It ships with the unchanged **Android 0.3.0** APK. If you already have that APK, update only the Mac.

1. Download the ZIP, APK and checksum file above. To check both downloads, run `shasum -a 256 -c SHA256SUMS` in the folder containing all three files.
2. **Mac** — Unzip the archive, move `PalmDeck.app` to `~/Applications` and open it. The app is locally signed. Apple hasn't notarized it. If macOS blocks it, see [Apple's guide to opening apps safely](https://support.apple.com/en-us/102445).
3. **Android** — Transfer the APK to your phone with [Taildrop](https://tailscale.com/docs/features/taildrop) or download it on the phone. Open it from your file manager.
4. **Both devices** — Enter the same pair of [Tailscale IPv4 addresses](https://tailscale.com/docs/concepts/tailscale-ip-addresses) in both apps. On Android, **此手机** means “this phone.” Check any autofilled addresses.

<p align="center"><img src="assets/android.png" width="650" alt="Android setup showing the Mac and phone Tailscale IPv4 fields"></p>

5. **Mac** — Click **去允许** to grant Screen Recording and Accessibility permissions. Reopen PalmDeck if prompted, then click **开启连接** to start sharing.
6. **Android** — Tap **保存地址** and enter the eight-digit code shown on the Mac. To skip the code next time, check **记住这台手机，下次免码连接**. Only do this on a phone you control. Tap **连接 Mac**.

<p align="center"><img src="assets/mac.png" width="378" alt="PalmDeck on macOS with sample addresses and permission controls"></p>

**Before you leave home**, disconnect, turn off Wi-Fi on the phone and tap **连接 Mac** again over mobile data. Check that you can see the desktop and move the pointer. macOS may ask you to approve screen capture on the Mac itself.

## Common questions

**Can I leave my Mac unattended?** After pairing, PalmDeck prevents idle sleep by default while sharing. Keep Tailscale connected and leave your laptop plugged in with the lid open. Your Mac can still lock, and you can put it to sleep manually. Start sharing again after a restart.

**Why did the session end?** Pressing Back or putting PalmDeck in the background disconnects the phone. A remembered phone can reconnect by tapping **连接 Mac**. Otherwise, enter a fresh code from the Mac.

**Can I reduce lag?** Tap **高清** to switch from HD (up to 2560 pixels on the long edge at 15 fps) to **流畅** (up to 1600 pixels at 20 fps). Actual frame rates vary. PalmDeck streams JPEG frames of the main display without audio. The mode button in the top right stops screen capture and transmission while you use the trackpad.

**Will an update keep my pairing?** Quit PalmDeck on the Mac and replace the app in the same location. Install Android updates over the existing app without uninstalling it. Pair again if you switch Macs.

**Which devices have been tested?** We tried PalmDeck on a Xiaomi phone and an Apple silicon Mac running macOS 26.3. Automated UI tests cover Android 15. The Intel build passed pairing, simulated desktop and idle sleep tests under Rosetta. We haven't tested screen capture or input on an Intel Mac.

**Can I share just one window?** This release captures the full main display. Window zoom changes the view on your phone. Close or move sensitive windows before sharing.

[Report an installation, keyboard or connection issue](https://github.com/mkloveyy/PalmDeck/issues/new/choose). Leave out IP addresses, pairing codes, keys and private screen content. [Report security vulnerabilities privately](https://github.com/mkloveyy/PalmDeck/security/advisories/new).

## Stop sharing and revoke access

- To stop listening and keep the pairing, click **停止共享** or press ⌘Q on the Mac. To remove a lost phone, click **取消授权并停止** while sharing or **取消授权** when stopped.
- The Mac remembers one phone's public key. The phone signs a fresh challenge with its private key in Android Keystore. PalmDeck discards the pairing code. Anyone who can unlock a remembered phone may be able to connect without another fingerprint check.
- PalmDeck requires two distinct IPv4 addresses in `100.64.0.0/10`. The Mac listens on TCP port `48271` at the configured address and accepts only the configured phone address. An IP address alone cannot prove identity.
- PalmDeck relies on Tailscale for transport encryption. It has no additional TLS layer or independent check of the Mac's identity. Verify the target device, [restrict access in Tailscale](https://tailscale.com/docs/features/access-control/acls) and never forward this port to the public internet.

## Choosing a tool

| What you need | Try |
| --- | --- |
| Remote desktop and a trackpad-only mode over Tailscale | PalmDeck |
| A tablet as an extra Mac display | [MeowDisplay](https://play.google.com/store/apps/details?id=com.raisecaterror.meowdisplay.android) |
| Built-in macOS Screen Sharing without another Mac app | [DualMac](https://play.google.com/store/apps/details?id=com.mariuslabs.dualmac) |
| Control from a phone browser without an APK | [CmdPalm](https://github.com/rahatsagor/CmdPalm) |

[40 alternatives (Chinese)](COMPARISON.md)

## Build and test

On a Mac, install Xcode Command Line Tools, JDK 21 and Gradle (tested with 9.2.1). Set `JAVA_HOME` or put the JDK on your `PATH`. The Android build downloads pinned Android 35 tools from AOSP and checks their digests. You can build without Android Studio.

```sh
./build.sh --init-key  # First build only. Use ./build.sh for subsequent builds.
./build-mac.sh         # Build and sign the universal Mac app.
./tests/run.sh         # Download test dependencies on the first run.
./package.sh           # Write both packages and SHA256SUMS to build/release/0.3.1/.
```

Back up `.tools/signing/` privately. Android requires [the same signing key](https://developer.android.com/studio/publish/app-signing) for in-place updates. An APK signed with your own key cannot replace the release APK.

The Mac build uses an ad hoc signature by default. To reuse a signing identity, set `PALMDECK_SIGN_IDENTITY` to the fingerprint of an unlocked signing certificate available to `codesign`. A 40-digit hexadecimal fingerprint in `.tools/signing/mac.sha1` takes precedence.

Tests cover gestures, address checks, pairing migration, code-free reconnection, idle sleep prevention and the Android UI. Protocol tests use a simulated desktop over loopback and leave your real screen and pointer alone.

## License

[MIT](LICENSE). Tailscale is installed separately. Third-party tools retain their own licenses.
