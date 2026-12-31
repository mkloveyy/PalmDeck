# PalmDeck

[简体中文](README.md) · [Release v1.1.1](https://github.com/mkloveyy/PalmDeck/releases/tag/v1.1.1) · [Mac universal ZIP](https://github.com/mkloveyy/PalmDeck/releases/download/v1.1.1/PalmDeck-1.1.1-macOS-universal.zip) · [Android APK](https://github.com/mkloveyy/PalmDeck/releases/download/v1.1.1/PalmDeck-0.5.8.apk) · [SHA256SUMS](https://github.com/mkloveyy/PalmDeck/releases/download/v1.1.1/SHA256SUMS)

Control your Mac over Tailscale from another Mac, an Android phone, or both at once. In landscape, the whole screen works as a trackpad. In portrait, you can see the desktop above your fingers. Sitting in front of your Mac? Tap the mode button to turn off the video and use just the trackpad.

![PalmDeck's Android controls with a simulated Mac desktop](assets/demo.gif)

*The demo and setup screenshots below show PalmDeck 0.3.x. The demo uses a simulated Mac desktop to illustrate gestures. Its timing does not measure network latency.*

## Connect from another Mac

Use the same universal 1.1.1 ZIP on both Macs running macOS 14 or later. Unzip it and move `PalmDeck.app` to `~/Applications`. This build is locally signed and has not been notarized by Apple. Check the applicable policy on managed devices.

1. On the host, choose **共享此 Mac**. Enter the viewer’s Tailscale IPv4 address under **另一台 Mac · 可选**. Keep your phone address or leave it blank. Leave input-only mode off. Grant Screen Recording and Accessibility on the host, then click **开启连接**.
2. On the viewer, choose **连接另一台 Mac**. Check the local and host Tailscale addresses. Enter the host’s current eight-digit code. Select **记住此 Mac** only on a trusted device and click **连接主机**. A remembered viewer can reconnect with an empty code field. Basic viewing and control require no screen capture or Accessibility permission on the viewer.
3. Start with automatic quality. For congested links, select the fixed 4 Mbps preset to keep the 2560 px long-edge limit at a lower frame rate. The bar shows codec, fps, receive rate, round-trip time and bytes received.

The two clients share the pointer and keyboard focus. While one drags, the other’s input is paused. The limit applies to the Mac session only. Phone traffic, network overhead and retransmissions are separate.

### Mac session controls

Modified clicks and clipboard sync require 0.7.3 or later on both Macs. Only the viewer needs 0.7.4 for the new defaults. Hosts running 0.7.0 or 0.7.1 still start at 10 Mbps and 45 fps. Keep the app data, Keychain entries and Tailscale addresses. Leave the code blank for a remembered Mac. Android 0.5.8 stays compatible. Connections involving a 0.6.0 Mac retain basic 0.6.0 controls.

- Click the PalmDeck Dock icon or choose **返回远程桌面** in the menu bar to bring back the connected window, even when minimized. Command-click links, Shift-click to select a range or Option-drag without full keyboard mode. The remote app determines the result.

**Mac 1.1.1** retries transient update checks and uses the official release page if the GitHub API is rate-limited. If the older app cannot check for updates, download the universal ZIP above, quit the old app and replace it in place.

**Mac 1.1.0** improves encoding and delivery at high resolutions. You can update the viewer first and keep using H.264 with an older host. Both Macs need 1.1.0 for the HEVC and resolution controls. Existing pairings still work.

**New in Mac 1.0.0**

- Click the viewer’s bottom-left statistics to see the last 60 seconds of frame rate, total receive rate and round-trip time. Samples stay in memory. The click ring confirms local input only.
- Paired hosts remember separate automatic and fixed limits and display mode. After a decoding error, the viewer requests JPEG and retries H.264 after about two seconds. Repeated failures increase the interval up to 60 seconds. Automatic mode reacts to sustained increases in queueing and frame acknowledgement times.
- With 1.0.0 or later on both Macs, reconnect without a code and select the main display. Click **独立预览** beside an existing secondary display for one read-only window, up to 960 px on the long edge and 3 fps, sharing the main bandwidth limit. Select the display name to control it. Switching sources or disconnecting closes the preview. Reconnecting does not reopen it.
- Check for updates and open release notes from the viewer setup screen. Disconnect before installing.

- Pick a display or window. Viewer 0.7.4 defaults to **远程输入法** to send keystrokes to the host. Choose **本机输入法** to compose on the viewer. Saved choices take precedence. Click the remote text field, then use **快捷键 → ⌃ 空格** to switch the host input source if needed.
- On a connected host running 0.7.6 or later, open **共享此 Mac → 实时统计** for per-device video dimensions, encoding time, video bitrate and rates of encoding, sending and acknowledgement. Unacknowledged frames include those still being sent. Mac connections also show the current and peak application queue size. Acknowledgement time includes queueing, transport and receiver processing. See the viewer’s quality panel for presentation and decode rates. Static desktops can drop to zero fps. Stats refresh every second and stay in memory.
- Starting with host 0.7.7, Mac sessions can encode two frames concurrently. Encoding times overlap. Check the acknowledgement rate and the viewer’s presentation rate to assess motion. Automatic mode can also reduce frame rate or resolution when encoding falls behind, then step back up as capacity returns. Fixed mode retains the selected limits.
- Click the rate on the right of the session bar to adjust quality without reconnecting. Two Macs running 0.8.0 or later support 1–30 Mbps and up to 60 fps. With a 0.7.5–0.7.8 peer the maximum is 15 Mbps. The right side shows current limits. The left shows receive rate and frame rate.
- With 1.1.0 on both Macs, select **Prefer HEVC** to try hardware encoding and decoding. H.264 remains the default and takes over if HEVC decoding fails. Check the actual codec in the status bar. Android and secondary previews are unchanged.
- For native resolution, try a 3456 px long edge, 12 Mbps and 60 fps. In Auto, **Keep selected resolution** prevents resizing while scrolling or fitting the window. The frame rate and bitrate may still drop. Both switches are saved per paired host. HEVC may reduce traffic while delivering fewer frames.
- **Automatic** starts with a 3456 px long-edge ceiling, 15 Mbps and 60 fps on two Macs running 0.8.0 or later unless a saved preference applies. Smart fit (智能匹配) uses the window’s physical pixels to choose a resolution. Sustained scrolling or dragging can temporarily reduce the long edge to 3024 px. Recovery depends on network and encoder capacity. **Fixed** keeps the selected limits. Capture never upscales smaller sources.
- Choose **适应窗口** to fit the window or **原始像素 1:1** to display received pixels at actual size. Hold Option and Command while dragging to pan locally. For small text, try a fixed 3456 px, 15 Mbps and 45 fps. The 原生 preset remains at 30 fps.
- **显示** counts frames presented via Metal. The fallback counter **解码** measures decoded frames. The quality panel shows decoding time, time from decode to presentation, and the 95th percentile of presentation intervals. Gaps over half a second without recent input are excluded as idle.
- With the desktop focused, hold Option and press Tab to cycle remote apps. Add Shift to go back, release to confirm or press Esc to cancel. In single-window mode use the source list. Commands under **立即发送到远程 Mac** run once per click.
- Choose **快捷键 → 仅接管 ⌘Tab** for Command-Tab alone or **全键盘接管** for more shortcuts. Both are off by default and require Accessibility on the viewer. In full mode, click the remote desktop and look for **接管中**. Moving the pointer out of the canvas or losing focus pauses routing. Click the desktop to resume. Code-free sessions remember the input method and shortcut mode. Click the picture to engage again after reconnecting. Changing sources exits full keyboard mode.
- Full mode routes Command-Tab, Command-Space, Control-Space, Control-arrows, Command-grave, Control-Command-F and Command-M/H/W/Q. **Command-W closes the remote window and Command-Q quits the remote app.** Input method selection remains separate. Screen lock, screenshots and Force Quit are outside the shortcut list.
- Paired sessions retry up to eight times. If the original window is missing, select another source.
- On the host, open **Mac 权限与文件** after starting sharing. Grant clipboard, files and system audio separately. They start off and require key-based reconnection. Clipboard permissions are saved per paired Mac. File and audio permissions reset when sharing stops. The speaker button plays system-wide sound, including other apps and notifications even in window mode.
- **Automatic clipboard sync** requires **允许自动双向同步剪贴板** on the host. Viewer 0.7.4 enables sync on code-free connections unless you turned it off under **传输 → 自动双向同步剪贴板**. Viewer 0.7.3 requires manual opt-in. Select **本次暂停剪贴板同步** before connecting to pause sync for this session, including automatic retries. While **同步中** is visible, newly copied text and images up to 8 MiB replace the other clipboard, even in the background. Existing items, files and items marked as concealed or transient are skipped. **Passwords in plain text may still sync.** Either side can disable sync. It pauses on disconnect and resumes for the same authorized pair. Revoking pairing clears the host permission.
- Use **传输** to send or fetch text or images up to 8 MiB, replacing the receiving clipboard. ⌘C and ⌘V stay within the remote desktop. Drop one regular file up to 512 MiB on the sending PalmDeck window or use the file picker. The recipient has 60 seconds to choose a new destination. Interrupted transfers must be restarted.

### Black out the host display (Mac host 0.7.8)

Once every connected device has reconnected without a code and started video, open PalmDeck on the host through the remote desktop. Select **本机黑屏** next to **实时统计**. Switch from a single window to a display first so you can see the host panel. This option starts off each time.

- **退出并锁屏**, the last viewer disconnecting, or a display layout change requests a macOS screen lock. Pressing Esc on the physical keyboard also stops sharing. Start sharing again on the host before reconnecting.
- The software overlay leaves local input enabled. System windows and the desktop during unlock can remain visible. Turn the overlay on again after unlocking. Try it near the host first.
- If a lock cannot be confirmed within three seconds the overlay closes to restore local access. A crash can also expose the desktop. Confirm that macOS has locked before leaving the computer unattended.

## Android features

**Use Mac 1.1.1 with Android 0.5.8.** If the Mac is awake but its display is asleep, an authenticated request for video can light up the physical screen. PalmDeck waits up to three seconds for the display. Listening for connections and input-only mode do not request a display wake. This feature cannot wake a sleeping computer or automatically unlock the Mac.

You can still connect to a 0.4.x device using JPEG. Keep your existing signing keys, addresses and app data to preserve pairings.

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
| Update checks | On a disconnected phone tap **检查更新**. On the Mac viewer (1.0.0 or later), choose **连接另一台 Mac → 检查更新**. Older versions use **共享此 Mac → 更新 → 检查更新**. Disconnect before installing. Daily checks are off by default on both devices. Downloads and installation require confirmation. Stop sharing before installing on the Mac, then start sharing again after PalmDeck restarts. |
| Update check failures | Starting with Mac 1.1.1, a check retries a transient network failure once after one second. If the GitHub API is unavailable or rate-limited, PalmDeck checks this repository’s latest release page and its version-specific SHA256SUMS file. Checks never download the installer. You can select and copy error messages. |

## Upgrading to the published release

**Android screenshots.** Toggle **允许截屏** on the paired screen or in the ••• session menu. The phone remembers your choice. Screenshots are blocked by default. Enabling them can also expose the remote view in screen recordings and casts.

In Android 0.4.2, Send on the keyboard sends one Return to the Mac and dismisses the keyboard. Repeated focus reports no longer reopen it. If the editor stays focused, tap the keyboard icon to type again.

**Window scrolling on Mac 0.4.1.** If the Mac pointer is outside a newly selected window, the phone starts its pointer in the center so you can scroll immediately. Move it to a sidebar or another scrollable area to scroll there.

Mac 0.4.1 remembers wake recovery and system audio permission for the paired phone. Select the options once on the Mac after upgrading. Temporary code connections do not inherit them. Replacing or revoking the pairing clears them. Start audio manually on the phone each session and start sharing manually after restarting the Mac.

**Install the new APK over the existing app. Do not uninstall PalmDeck or clear its data.** The 0.5.8 APK uses the same signing key as the 0.3.0 release. On the Mac, quit PalmDeck, replace the app in the same location, then reopen it and start sharing. A remembered phone can reconnect to the same Mac without a new pairing code.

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

## Install and pair an Android phone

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

**Can I leave my Mac unattended?** After pairing, PalmDeck prevents idle sleep by default while sharing. Keep Tailscale connected and leave your laptop plugged in with the lid open. You can opt to resume listening after the Mac wakes. PalmDeck waits up to 60 seconds for the Mac to be unlocked and the network to return. If the Mac is awake and still sharing, a paired device may reconnect to the lock screen. macOS authentication is still required. Opening PalmDeck at login is optional. Start sharing manually after a restart.

**Why is the picture paused?** During an H.264 resolution change or brief connection loss, the phone can hold the last frame for up to five seconds with controls paused. **网络重连中** means you can cancel a network retry. **正在恢复画面** means the app is waiting for fresh video. Switching sources or leaving the foreground clears the held frame.

**What if the network drops?** A remembered phone in the foreground retries after delays of 1, 2, 4 and 8 seconds. If it cannot confirm the previous window or secondary display, it stops instead of switching to the main display. Leaving the app without picture-in-picture ends the session. Tap **连接 Mac** to reconnect manually.

**Can I reduce lag?** In the 0.4.x release, tap **高清** to switch from HD (up to 2560 pixels on the long edge at 15 fps) to **流畅** (up to 1600 pixels at 20 fps). With 0.5.0 on both devices, try **自动** first. Actual frame rates vary. Tap the mode button in the top right to stop screen capture and use only the trackpad and keyboard.

**Is zooming the same as sharing one window?** **放大窗口** magnifies part of the current picture on your phone. To capture a single window, use **窗口与显示器**. If another window blocks clicks, bring the target window to the front on your Mac.

**What has been tested?** Android 0.5.8 passed 60 Android 15 Robolectric tests. Mac 1.0.0 passed loopback tests with simulated simultaneous clients and synthetic H.264 frames on Apple silicon. A physical two-Mac and phone session and Intel hardware remain untested.

[Report an installation, keyboard or connection issue](https://github.com/mkloveyy/PalmDeck/issues/new/choose). Leave out IP addresses, pairing codes, keys and private screen content. [Report security vulnerabilities privately](https://github.com/mkloveyy/PalmDeck/security/advisories/new).

## Stop sharing and revoke access

- Closing the Mac window leaves PalmDeck running in the menu bar. To stop listening and keep the pairing, click **停止共享** or press ⌘Q on the Mac. Revoke a phone or Mac separately. To prevent pairing again, stop sharing, clear that device’s address and restart sharing.
- Each host can remember one phone and one viewer Mac. Clients sign fresh challenges with private keys stored in Android Keystore or the viewer’s Keychain. Only remember trusted devices.
- Each device needs a distinct IPv4 address in `100.64.0.0/10`. The host listens on TCP port `48271` at the configured address and accepts only the specified phone and viewer addresses. An IP address alone cannot prove identity.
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
./package.sh           # Write both packages and SHA256SUMS to build/release/1.1.1/.
```

Back up `.tools/signing/` privately. Android requires [the same signing key](https://developer.android.com/studio/publish/app-signing) for in-place updates. An APK signed with your own key cannot replace the release APK.

The Mac build uses an ad hoc signature by default. To reuse a signing identity, set `PALMDECK_SIGN_IDENTITY` to the fingerprint of an unlocked signing certificate available to `codesign`. A 40-digit hexadecimal fingerprint in `.tools/signing/mac.sha1` takes precedence.

Tests cover gestures, keyboard focus, saved Macs, pairing migration, code-free reconnection, video quality, clipboard permissions, update checks and the Android UI. Protocol tests use a simulated desktop over loopback and leave your real screen and pointer alone.

## License

[MIT](LICENSE). Tailscale is installed separately. Third-party tools retain their own licenses.
