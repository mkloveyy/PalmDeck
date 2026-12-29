# PalmDeck

[简体中文](README.md) · [Release v0.4.2](https://github.com/mkloveyy/PalmDeck/releases/tag/v0.4.2) · [Mac universal ZIP](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.2/PalmDeck-0.4.1-macOS-universal.zip) · [Android APK](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.2/PalmDeck-0.4.2.apk) · [SHA256SUMS](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.2/SHA256SUMS)

Control your Mac from an Android phone over Tailscale. In landscape, the whole screen works as a trackpad. In portrait, you can see the desktop above your fingers. Sitting in front of your Mac? Tap the mode button to turn off the video and use just the trackpad.

![PalmDeck's Android controls with a simulated Mac desktop](assets/demo.gif)

*The demo and setup screenshots below show PalmDeck 0.3.x. The demo uses a simulated Mac desktop to illustrate gestures. Its timing does not measure network latency.*

## Try 0.5.x from source

**Use Mac 0.5.7 with Android 0.5.8.** If the Mac is awake but its display is asleep, an authenticated request for video can light up the physical screen. PalmDeck waits up to three seconds for the display. Listening for connections and input-only mode do not request a display wake. This feature cannot wake a sleeping computer or unlock the Mac.

The downloads above are **Android 0.4.2 and Mac 0.4.1**. To try the features below, [build both apps from source](#build-and-test). You can still connect to a 0.4.x device using JPEG. Keep your existing signing keys, addresses and app data to preserve pairings.

**If you installed the published APK**, use a separate test device for a build signed with your own key. Android blocks updates signed with a different key, and uninstalling PalmDeck erases your saved pairings.

| Feature | How to try it |
| --- | --- |
| H.264 video | On Android 10 or later, PalmDeck tries hardware H.264 when both devices support it. HD can reach 30 fps at up to 2560 pixels on the long edge. Android 9 uses JPEG, which also serves as the fallback if hardware encoding or decoding fails. Android 0.5.5 and later can retry with a system H.264 software decoder after a JPEG frame. Software decoding can use more power. In 0.5.7, if software decoding also fails, the phone retries hardware decoding after a JPEG frame using delays of 5, 15, 30 and 60 seconds, then once per minute. The Mac retries a failed encoder after 15 seconds. The first automatic H.264 quality reduction lowers the frame rate while preserving resolution. The bottom bar identifies hardware or software decoding. |
| Data saver | Enable **省流模式** in session tools. A green **省流** badge and **省流中** in the bottom bar indicate that it is active. The phone remembers your choice. Video targets 1.6 Mbps, with H.264 up to 1920 pixels on the long edge at 12 fps. The Mac prefers low-latency H.264. Large JPEG frames use a smaller preview while scrolling and regain full detail when updates stop. Audio adds traffic separately. |
| Live usage | The bottom bar shows the displayed codec, incoming fps, combined send and receive rate, total data for this connection and round-trip time. Use **实时流量与性能** to hide it. Totals reset on reconnect and include audio and control messages. They exclude tunnel and TCP/IP overhead and retransmissions. |
| Automatic quality | A 0.5.0 session starts in **自动**. PalmDeck adjusts resolution and frame rate as frame delivery slows down or recovers. Tap the quality button to cycle through **高清** (HD), **流畅** (Smooth) and **自动** (Auto). |
| Text clipboard | On the Mac, enable **允许已配对手机手动传输剪贴板文字** for the remembered phone. Reconnect without a code, then tap **••• → 剪贴板** and choose a direction. Each transfer replaces the destination clipboard with up to 32 KB of plain text. Nothing syncs automatically. Check for sensitive text first. |
| Multiple Macs | Open **我的 Mac** on the phone to add or switch Macs. Tap **管理** to rename or remove one. Pair each additional Mac separately. Removing a Mac from the list leaves its authorization in place. |
| Momentum scrolling | Flick with two fingers and lift them to keep scrolling. Tap the trackpad to stop without clicking. |
| Keyboard | Tap a supported text field again to reopen the keyboard, even if it still has focus. Clicking a recognized Send button on the Mac dismisses the phone keyboard. Use the keyboard icon for password fields or apps that don't expose their controls to macOS Accessibility. |
| Update checks | Tap **检查更新** on the disconnected phone or open **更新** on the Mac to check GitHub releases. Daily checks are off by default on both devices. Downloads and installation require confirmation. Stop sharing before installing on the Mac, then start sharing again after PalmDeck restarts. |

## Upgrading to the published release

**For v0.4.2, update only Android.** The Mac app remains at 0.4.1. Toggle **允许截屏** on the paired screen or in the ••• session menu. The phone remembers your choice. Screenshots are blocked by default. Enabling them can also expose the remote view in screen recordings and casts.

In Android 0.4.2, Send on the keyboard sends one Return to the Mac and dismisses the keyboard. Repeated focus reports no longer reopen it. If the editor stays focused, tap the keyboard icon to type again.

**Window scrolling on Mac 0.4.1.** If the Mac pointer is outside a newly selected window, the phone starts its pointer in the center so you can scroll immediately. Move it to a sidebar or another scrollable area to scroll there.

Mac 0.4.1 remembers wake recovery and system audio permission for the paired phone. Select the options once on the Mac after upgrading. Temporary code connections do not inherit them. Replacing or revoking the pairing clears them. Start audio manually on the phone each session and start sharing manually after restarting the Mac.

**Install the new APK over the existing app. Do not uninstall PalmDeck or clear its data.** The 0.4.2 APK uses the same signing key as the 0.3.0 release. On the Mac, quit PalmDeck, replace the app in the same location, then reopen it and start sharing. A remembered phone can reconnect to the same Mac without a new pairing code.

You can upgrade in either order. Android 0.3.0 still works with Mac 0.4.x in normal screen sharing mode. Android 0.4.0 can reconnect automatically and use picture-in-picture with Mac 0.3.1. Update **both devices** for window and display selection, system audio, the shortcut bar, text cursor tracking and the Mac's input-only mode.

## Try these gestures

| Action | On your phone |
| --- | --- |
| Point and click | Slide one finger to move the pointer. Tap anywhere to click at the pointer. |
| Right-click or scroll | Tap with two fingers to right-click. Slide both fingers together to scroll. |
| Drag | Touch and hold, then move your finger. |
| Read small text | Pinch to zoom from 1× to 4×. Or select a window and tap **放大窗口** to zoom in on it. Tap **还原** to zoom out. |
| Type | Click a text field. If the keyboard stays hidden, tap the keyboard icon. In supported apps, the view follows the text cursor and returns to its original position when you dismiss the keyboard. |
| Use shortcuts | Tap Cmd, Opt, Ctrl or Shift above the keyboard, then press a key. The bar also has Esc, Tab and arrow keys. |
| Rotate | Tap **横屏** for landscape or **竖屏** for portrait. Hold the button to follow system rotation again. |

## Install and pair

You need **Android 9 or later** and **macOS 14 or later**. Connect both devices to the same [Tailscale](https://tailscale.com/download) network. You can leave macOS Screen Sharing off. The app controls are in Chinese.

The same Mac download works on Apple silicon and Intel.

1. Download the ZIP, APK and checksum file above. To check both downloads, run `shasum -a 256 -c SHA256SUMS` in the folder containing all three files.
2. **Mac** — Unzip the archive, move `PalmDeck.app` to `~/Applications` and open it. The app is locally signed. Apple hasn't notarized it. If macOS blocks it, see [Apple's guide to opening apps safely](https://support.apple.com/en-us/102445).
3. **Android** — Transfer the APK to your phone with [Taildrop](https://tailscale.com/docs/features/taildrop) or download it on the phone. Open it from your file manager.
4. **Both devices** — Enter the same pair of [Tailscale IPv4 addresses](https://tailscale.com/docs/concepts/tailscale-ip-addresses) in both apps. On Android, **此手机** means “this phone.” Check any autofilled addresses.

<p align="center"><img src="assets/android.png" width="650" alt="Android setup showing the Mac and phone Tailscale IPv4 fields"></p>

5. **Mac** — Click **去允许** to grant Accessibility and Screen Recording permissions. For keyboard and trackpad control without screen or audio capture, select **仅控制键鼠，不采集屏幕和声音** before connecting. This mode only needs Accessibility. Reopen PalmDeck if prompted, then click **开启连接** to start sharing.
6. **Android** — Tap **保存地址** and enter the eight-digit code shown on the Mac. To skip the code next time, check **记住这台手机，下次免码连接**. Only do this on a phone you control. Tap **连接 Mac**.

<p align="center"><img src="assets/mac.png" width="378" alt="PalmDeck on macOS with sample addresses and permission controls"></p>

**Before you leave home**, click **出门前检查** on the Mac to check the local setup. Then disconnect, turn off Wi-Fi on the phone and tap **连接 Mac** again over mobile data. Check that the pointer moves and, if sharing video, that you can see the desktop. macOS may ask you to approve screen capture on the Mac itself.

## Session tools

Tap **•••** on the phone while viewing the Mac.

| Tool | What it does |
| --- | --- |
| 窗口与显示器 | Switch to one window or another display already available to macOS. PalmDeck does not create a virtual display. |
| 系统声音 | Listen to Mac system audio. First enable **允许手机请求共享整台 Mac 的系统声音** on the Mac. Audio is off by default and stops when you disconnect or switch to trackpad-only mode. |
| 画中画 | Keep a view-only window open while using other apps, if Android allows picture-in-picture. |
| 性能统计 | View incoming frame rate and media bitrate. Round-trip time requires Mac 0.4.0. |

**What the phone can see and hear.** Normal sharing starts on the main display. Opening the source picker sends available window titles to the phone. Selecting a window limits the picture, but system shortcuts can still affect other apps. System audio includes other apps and notifications even when viewing a single window. It uses about 11.5 MB per minute before network overhead. PalmDeck does not capture the microphone.

## Common questions

**Can I leave my Mac unattended?** After pairing, PalmDeck prevents idle sleep by default while sharing. Keep Tailscale connected and leave your laptop plugged in with the lid open. You can opt to resume listening after the Mac wakes. PalmDeck waits up to 60 seconds for the Mac to be unlocked and the network to return. It cannot wake or unlock the Mac. Opening PalmDeck at login is optional. Start sharing manually after a restart.

**Why is the picture paused?** During an H.264 resolution change or brief connection loss, the phone can hold the last frame for up to five seconds with controls paused. **网络重连中** means you can cancel a network retry. **正在恢复画面** means the app is waiting for fresh video. Switching sources or leaving the foreground clears the held frame.

**What if the network drops?** A remembered phone in the foreground retries after delays of 1, 2, 4 and 8 seconds. If it cannot confirm the previous window or secondary display, it stops instead of switching to the main display. Leaving the app without picture-in-picture ends the session. Tap **连接 Mac** to reconnect manually.

**Can I reduce lag?** In the 0.4.x release, tap **高清** to switch from HD (up to 2560 pixels on the long edge at 15 fps) to **流畅** (up to 1600 pixels at 20 fps). With 0.5.0 on both devices, try **自动** first. Actual frame rates vary. Tap the mode button in the top right to stop screen capture and use only the trackpad and keyboard.

**Is zooming the same as sharing one window?** **放大窗口** magnifies part of the current picture on your phone. To capture a single window, use **窗口与显示器**. If another window blocks clicks, bring the target window to the front on your Mac.

**What has been tested?** Android 0.4.2 passed 32 Android 15 Robolectric tests. Mac tests ran on Apple silicon and under Rosetta using simulated desktops and synthetic audio. The earlier Xiaomi and Apple silicon hands-on trial covered 0.3.x. End-to-end testing on a physical phone and Mac, including an Intel Mac, is still pending for 0.4.0.

[Report an installation, keyboard or connection issue](https://github.com/mkloveyy/PalmDeck/issues/new/choose). Leave out IP addresses, pairing codes, keys and private screen content. [Report security vulnerabilities privately](https://github.com/mkloveyy/PalmDeck/security/advisories/new).

## Stop sharing and revoke access

- Closing the Mac window leaves PalmDeck running in the menu bar. To stop listening and keep the pairing, click **停止共享** or press ⌘Q on the Mac. To remove a lost phone, click **取消授权并停止** while sharing or **取消授权** when stopped.
- Each Mac remembers one phone's public key. The phone signs a fresh challenge with its private key in Android Keystore. PalmDeck discards the pairing code. Anyone who can unlock a remembered phone may be able to connect without another fingerprint check. If you lose the phone, revoke access on each paired Mac.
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
./package.sh           # Write both packages and SHA256SUMS to build/release/0.5.7/.
```

Back up `.tools/signing/` privately. Android requires [the same signing key](https://developer.android.com/studio/publish/app-signing) for in-place updates. An APK signed with your own key cannot replace the release APK.

The Mac build uses an ad hoc signature by default. To reuse a signing identity, set `PALMDECK_SIGN_IDENTITY` to the fingerprint of an unlocked signing certificate available to `codesign`. A 40-digit hexadecimal fingerprint in `.tools/signing/mac.sha1` takes precedence.

Tests cover gestures, keyboard focus, saved Macs, pairing migration, code-free reconnection, video quality, clipboard permissions, update checks and the Android UI. Protocol tests use a simulated desktop over loopback and leave your real screen and pointer alone.

## License

[MIT](LICENSE). Tailscale is installed separately. Third-party tools retain their own licenses.
