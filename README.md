# PalmDeck

[English](README.en.md) · [安装](#安装) · [手势](#手势和画面) · [对比 40 个备选方案](COMPARISON.md) · [常见问题](#常见问题)

**用 Android 手机通过 Tailscale 操作 Mac。** 竖屏时在上面看桌面，拇指在下面滑动，点小按钮时手指不会挡住它。横过手机，整块屏幕都能当触控板。坐回 Mac 前，还可以关掉画面继续操作。

**[Mac 通用版 0.4.1](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.2/PalmDeck-0.4.1-macOS-universal.zip) · [Android 0.4.2 APK](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.2/PalmDeck-0.4.2.apk)** · [发布说明](https://github.com/mkloveyy/PalmDeck/releases/tag/v0.4.2) · [SHA256SUMS](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.2/SHA256SUMS)

![竖屏滑动指针、放大窗口并勾选清单，横屏切换纯触控板](assets/demo.gif)

*动图和安装截图以 0.3 系列为例，使用模拟桌面和示例地址。动画节奏不代表网络延迟。*

## 上手试试

1. **滑动再轻点。** 像用笔记本触控板一样，先把指针移到目标上，再在触控板上轻点。
2. **放大再打字。** 选中窗口，点「放大窗口」。点进文本框，用手机输入法打中文。输入法没弹出时，点右上角的键盘图标。
3. **只用触控板。** 点键盘旁的模式按钮，停止传输画面。再点一次就能看到桌面。

## 安装

| 平台 | 安装要求 | 已验证范围 |
| --- | --- | --- |
| Android | Android 9（API 28）及以上，无品牌限制 | 0.4.2 通过 Android 15（API 35）模拟界面测试。小米真机试用的是 0.3 系列 |
| Mac | [macOS 14.0](https://support.apple.com/zh-cn/105113) 及以上，Intel（x86_64）和 Apple 芯片（arm64） | Apple 芯片原生运行测试，Intel 代码经 Rosetta 验证。0.4.0 已通过模拟桌面、音频转换与配对测试，实际采集和跨屏操作仍待真机验证 |

最低版本是安装要求，未逐一测试所有系统和机型。两台设备都需运行 [Tailscale](https://tailscale.com/download)。无需部署 PalmDeck 服务器，也无需打开 macOS 的「屏幕共享」。

**从 0.3 升级，建议先更新手机。** 直接覆盖安装 `PalmDeck-0.4.2.apk`，不要卸载或清除数据。手机可先连旧 Mac，使用前台断网重连和画中画。旧手机仍能连接新版 Mac 的普通共享模式。选窗口和副屏、系统声音、组合键、光标跟随及 Mac 端的仅键鼠模式需要两端均为 0.4.0 或更高版本。保留同一台设备上的原签名、地址和应用数据即可沿用配对。

Intel 和 Apple 芯片都下载 `PalmDeck-0.4.1-macOS-universal.zip`。替换 Mac 应用会短暂断开现有会话，重开后请点「开启连接」。

1. 在 Mac 解压 ZIP，将 `PalmDeck.app` 放到个人「应用程序」目录（`~/Applications`）再打开。升级时先退出旧版，再替换同一位置的应用。
2. 把 APK 传到手机，例如通过 [Taildrop](https://tailscale.com/docs/features/taildrop)。在文件管理中打开 APK。升级时直接覆盖安装，保留应用数据。
3. 在 Tailscale 里分别查看 Mac 和手机的 [IPv4 地址](https://tailscale.com/docs/concepts/tailscale-ip-addresses)。两端都填同一对地址，分清哪一个属于 Mac。应用尝试自动填写本机地址，请按 Tailscale 的显示核对。

<p align="center"><img src="assets/android.png" width="650" alt="手机端首次设置，分别填写 Mac 和手机的 Tailscale IPv4"></p>

本地签名的 Mac 构建没有经过 Apple 公证，从网络下载时 macOS 可能阻止打开。请核对来源和校验值，或自行从源码构建。参阅 [Apple 关于安全打开应用的说明](https://support.apple.com/zh-cn/102445)。

## 第一次连接

<img src="assets/mac.png" alt="Mac 端首次配置，示例地址只用于展示" width="378">

- **Mac** 填好两端的地址，按「去允许」授予录屏与辅助功能权限。只需要键鼠时，先勾选「仅控制键鼠，不采集屏幕和声音」，只需辅助功能权限。按系统提示重开应用，点「开启连接」。
- **手机** 点「保存地址」，输入 Mac 上显示的 8 位配对码，点「连接 Mac」。只在自己控制的手机上勾选「记住这台手机，下次免码连接」。
- **验证免码** 在手机上断开，保持 Mac 共享和两端 Tailscale 在线，再点「连接 Mac」。出门前建议用移动网络试一次。macOS 可能另行询问是否允许直接共享主屏幕，请在 Mac 旁先验证。

从 0.2.x 升级时，如果已经记住手机，补填原地址后即可使用旧配对。地址只保存在本机。要修改时，在 Mac 停止共享后编辑，在手机连接页点「修改地址」。换 Mac 需要重新配对。切回原地址可以继续使用原配对，前提是还没有用新配对覆盖它。

## 手势和画面

| 想做什么 | 在手机上怎么操作 |
| --- | --- |
| 移动和单击 | 单指滑动移动指针，轻点在指针处单击。慢滑微调，快划跨屏 |
| 右键、滚动、拖动 | 双指轻点右击，双指同向滑动滚动，单指长按后拖动 |
| 看清小字 | 双指捏合或张开可在 1–4 倍间缩放。选中窗口再点「放大窗口」，点「还原」回到全屏 |
| 切换方向 | 默认跟随系统，点「横屏」或「竖屏」手动切换，长按恢复跟随 |
| 打字 | 可识别的输入框会请求弹出键盘。密码框或没有响应时点键盘按钮 |
| 只用触控板 | 点右上角的模式按钮，停止采集和传输画面。再点一次恢复 |
| 调整画质 | 默认高清，最长边 2560 像素，最高 15 帧/秒。点「高清」切到流畅，最长边 1600 像素，最高 20 帧/秒 |

画面由 ScreenCaptureKit 采集并编码为 JPEG。实际帧率受网络和桌面内容影响。普通切后台会断开，在会话工具中主动进入画中画可继续观看。

## 0.4 系列会话工具

连接后点手机顶部的「•••」。选窗口和声音需要先开启画面。

**0.4.2 只需更新手机。** Mac 继续使用 0.4.1。手机上的「已配对」和「••• → 会话工具」都有「允许截屏」开关，默认关闭，选择会保存在手机上。开启后，录屏和投屏也可能显示远程画面。

手机输入法点「发送」会向 Mac 发送一次回车并收起键盘。重复的编辑焦点通知不会重新弹出键盘。如果聊天应用一直保留焦点，可点右上角键盘图标继续输入。

**Mac 0.4.1 的单窗口滚动。** 选择单个窗口时，如果 Mac 指针原先在窗外，手机指针会从窗口中心开始，双指可直接滚动。要滚动侧栏或其他区域，先单指把指针移到那里。

Mac 0.4.1 会为已配对的手机记住「Mac 唤醒后恢复等待」和系统声音许可。升级后首次需要在 Mac 勾选，之后可随时取消。临时配对码连接不继承这些偏好，更换或撤销配对会清除它们。手机仍需每次手动打开声音，Mac 重启后仍需手动开启共享。

| 想做什么 | 怎么用 |
| --- | --- |
| 只用鼠标和键盘 | Mac 开启连接前勾选「仅控制键鼠」。无需录屏权限，仍需辅助功能权限。该模式需要新版手机 |
| 选择画面 | 手机上点「•••」进入「窗口与显示器」，选择一个窗口或一块 macOS 已识别的显示器。PalmDeck 不创建虚拟屏。窗口被遮挡时会拦截可能点错的操作，必要时先在桌面把窗口移到前台 |
| 输入与快捷键 | 打开键盘即可使用 Cmd、Opt、Ctrl、Shift、Esc、Tab 和方向键。能识别文字插入点的应用会跟随输入位置，收起键盘后恢复阅读位置 |
| 看小窗或连接质量 | 在会话工具中点「画中画」进入只看模式，需系统支持并允许。点「性能统计」查看接收帧率、媒体速率和往返时间 |
| 听 Mac 的声音 | 先在 Mac 允许，再在手机会话工具中打开「系统声音」。默认关闭，不采集麦克风。切到纯触控板或断开会停止声音，返回后需要重新打开 |
| 短时断网 | 已配对的前台会话间隔 1、2、4、8 秒重试，连续稳定 30 秒后重置次数。主动断开、收到停止或撤销通知、普通切后台均不自动重连。重连时无法确认原窗口或副屏会停止恢复 |

**请留意共享范围。** 初次连接普通共享模式会显示主屏。打开来源列表会把可选窗口标题发给已连接的手机。单窗口只限制采集画面，不能隔离 Mac 的全局快捷键或取代系统账户权限。即使只看一个窗口，声音仍可能包含其他应用和通知。48 kHz 双声道 PCM 每分钟约 11.5 MB，另计画面和网络开销。

**出门前**，用 Mac 的「出门前检查」确认地址、授权和监听状态，关掉手机 Wi-Fi 试连一次。可选登录时启动应用，仍需手动开启共享。已配对时，可让本次共享在 Mac 唤醒后等候解锁和网络恢复，最多等待 60 秒。不能远程唤醒或解锁 Mac。关闭控制面板后应用仍在菜单栏运行，请点「停止共享」或退出以结束监听。

## 怎么选远控工具

| 你的使用场景 | 可以先试 |
| --- | --- |
| 安卓手机连自己的 Mac，竖屏时看着上方的指针单手操作 | PalmDeck |
| 同时查看多个窗口，或让平板成为第二块 Mac 显示器 | [MeowDisplay](https://github.com/raiseCatError/meowdisplay) |
| Mac 只开启系统自带的屏幕共享 | [DualMac](https://play.google.com/store/apps/details?id=com.mariuslabs.dualmac) 或 [bVNC](https://play.google.com/store/apps/details?id=com.iiordanov.freebVNC) |
| 手机只想用浏览器 | [CmdPalm](https://github.com/rahatsagor/CmdPalm) |
| 还需要远控 Windows 或 Linux | [RustDesk](https://tailscale.com/docs/solutions/access-remote-desktops-with-rustdesk?tab=android) |

PalmDeck 和 MeowDisplay 都能通过 Tailscale 连接，也都可以关掉画面继续用触控板。两者的窗口放大、输入和重连方式有区别。[查看逐项对照及 40 个备选方案](COMPARISON.md)

## 常见问题

**出门后还要看 Mac 上的配对码吗？** 首次配对时勾选记住手机，之后保持 Mac 端共享开启，两端 Tailscale 在线，点「连接 Mac」即可。普通切后台后回来再点一次即可。

**手机连不上，先查哪里？** 看 Mac 是否醒着、PalmDeck 是否已开启连接，再核对两端填写的设备地址。如果只有切到移动网络后才失败，检查手机上的 Tailscale 是否仍然在线，以及[设备间访问规则](https://tailscale.com/docs/features/access-control/acls)。

**点了输入框没弹键盘？** 先确认指针停在输入框里，再轻点。对密码框或无法识别的编辑器，点键盘图标手动输入。

**能只传一个窗口吗？** 可以。初次普通连接会先显示主屏，请先移走敏感内容。在「窗口与显示器」中选择具体窗口后，Mac 只采集该窗口。「放大窗口」仅改变手机画面的缩放比例。

遇到问题，可以[按安装、输入或连接问题反馈](https://github.com/mkloveyy/PalmDeck/issues/new/choose)。请隐去地址、配对码、密钥和私人画面。发现安全漏洞请[私下报告](https://github.com/mkloveyy/PalmDeck/security/advisories/new)。如果 PalmDeck 对你有用，欢迎点 Star 收藏。

## 暂停、撤销和安全边界

- Mac 点「停止共享」或按 ⌘Q 会停止监听并保留配对。点「取消授权」会删除记住的手机公钥并停止共享。一次只记住一台手机。
- 已配对后，每次开启共享默认防止 Mac 因闲置而睡眠。手动取消后，本次共享期间手机断开重连也不会自动勾回。停止共享会解除防睡眠。建议接电、开盖。此选项不取消锁屏，不能阻止合盖或手动睡眠。重启后需重新开启共享。
- 仅支持 `100.64.0.0/10` 内两个不同的 IPv4 地址。Mac 在指定地址的 TCP 48271 端口监听，仅接受配置的手机来源。手机发送配对请求前会核对实际出口地址。地址检查本身不能证明对端身份。
- 传输依赖 Tailscale 隧道，PalmDeck 没有另做 TLS 或独立的 Mac 身份校验。只在自己信任的网络中使用，核对目标设备并限制 [Tailscale 访问范围](https://tailscale.com/docs/features/access-control/acls)。不要做公网端口映射。
- 免码连接使用 Android Keystore 中的设备私钥签署随机挑战，Mac 保存对应公钥。配对码不会保存。免码连接不额外要求指纹，能解锁手机的人也可能发起远控。手机丢失时应立即停止共享并撤销配对。

## 从源码构建

在 Mac 上安装 Xcode Command Line Tools 和 JDK 21。请让 `JAVA_HOME` 或 `PATH` 指向 JDK。脚本从固定版本的 AOSP 下载 Android 35 构建工具并检查摘要，无需 Android Studio。

```sh
./build.sh --init-key   # 仅首次创建本机 Android 签名并构建
./build-mac.sh          # 分别编译 arm64 和 x86_64，合成一个通用应用后签名
./package.sh            # 检查两种架构，生成 build/release/0.4.1/ 下的安装包和校验文件
```

后续用 `./build.sh` 构建 APK。备份 `.tools/signing/`，不要提交或分享。脚本拒绝覆盖已有密钥，并核对签名、包名和版本号。Android 只能用[相同签名](https://developer.android.com/studio/publish/app-signing)直接覆盖旧版。自己的签名无法覆盖其他人签名的 APK。

Mac 默认使用临时签名。要跨版本保留签名身份，可将自己已解锁且对 `codesign` 可见的签名证书指纹设为 `PALMDECK_SIGN_IDENTITY`。也可以将该指纹（40 位十六进制）写入本地 `.tools/signing/mac.sha1` 固定使用，优先于环境变量。系统权限由 macOS 管理。签名只影响安装和升级，不改变连接方式或应用功能。

构建后按上面的安装流程使用。若已在 Mac 开启过连接并安装 Tailscale CLI，也可双击 `发送到手机.command`，核对设备名和地址后将本地 APK 发给目标手机。

### 可选的 Apple 公证

普通构建不会提交给 Apple。准备公证时，需拥有 [Developer ID Application 签名证书](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)和已通过 [notarytool](https://developer.apple.com/documentation/technotes/tn3147-migrating-to-the-latest-notarization-tool) 存入钥匙串的团队凭据。仅在确认要上传应用副本时运行以下命令。

```sh
PALMDECK_DEVELOPER_ID_SHA1='<40 位签名证书指纹>' PALMDECK_NOTARY_PROFILE='<已有配置名>' ./notarize-mac.sh
```

脚本会用指定证书给临时副本签名并提交 Apple。公证通过后附加票据并验证，在 `build/notarized/<版本>/` 生成独立的 ZIP 和校验文件。不会替换原包、安装或发布。更换签名身份可能需要重新授予系统权限。

## 验证

```sh
# 在两个安装包所在目录校验完整性
shasum -a 256 -c SHA256SUMS

# 在源码根目录完成构建后运行，需要 Gradle（已测试 9.2.1）
./tests/run.sh
```

测试包括手势、地址校验、配对迁移、免码重连、防睡眠、协议回环和 Robolectric 界面测试。回环测试使用模拟桌面和本机回环地址，不采集真实屏幕或控制真实鼠标。首次运行会下载测试依赖。

## 许可

[MIT](LICENSE)。Tailscale 是独立安装的网络工具。第三方构建和测试工具遵循各自许可证，不随源码打包。
