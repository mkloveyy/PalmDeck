# 用 Android 手机操作 Mac，怎么选？

[回到 PalmDeck](README.md) · [下载 0.4.0](https://github.com/mkloveyy/PalmDeck/releases/tag/v0.4.0) · [提交更正](https://github.com/mkloveyy/PalmDeck/issues/new)

**想单手操作自己那台 Mac？** 如果两端都在用 Tailscale，可以试试 PalmDeck。竖屏时在上半屏看桌面，拇指在下半屏滑动，指尖不会挡住要点的按钮。横过手机，整块屏幕都能当触控板。坐回电脑前，还能关掉画面，继续用手机控制键鼠。

**先看使用条件。** 本页按 PalmDeck 两端均为 0.4.0 介绍。需要 Android 9+、macOS 14+，两端都要安装 Tailscale。[Android APK](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.0/PalmDeck-0.4.0.apk) 可覆盖安装。[Mac 通用包](https://github.com/mkloveyy/PalmDeck/releases/download/v0.4.0/PalmDeck-0.4.0-macOS-universal.zip) 支持 Intel 和 Apple 芯片，采用本地签名，未经 Apple 公证。共享画面需要录屏和辅助功能权限。只用键鼠时，Mac 可以只授予辅助功能权限。

## 按需求选

| 我想做什么 | 可以先看 | 使用条件 |
| --- | --- | --- |
| 在手机上只看一个窗口，或切换 Mac 已有的显示器 | [PalmDeck](README.md) | 两端更新至 0.4.0，在手机的「会话工具」中选「窗口与显示器」 |
| 同时看多个窗口，或给 Mac 加一块虚拟屏 | [MeowDisplay](https://play.google.com/store/apps/details?id=com.raisecaterror.meowdisplay.android) | Mac 装配套应用，Android 10+ |
| 尽量不在 Mac 安装额外应用 | [DualMac](https://play.google.com/store/apps/details?hl=en_GB&id=com.mariuslabs.dualmac)、[bVNC](https://play.google.com/store/apps/details?hl=en&id=com.iiordanov.freebVNC) | 先核对 [Mac 屏幕共享设置](https://support.apple.com/en-gb/guide/mac-help/mh11848/mac)和认证方式 |
| 手机用浏览器操作 Mac | [CmdPalm](https://github.com/rahatsagor/CmdPalm) | Mac 端运行配套服务 |
| 在家扫码配对，外出用 Tailscale 连接 | [Tetherly](https://play.google.com/store/apps/details?id=link.tetherly)、[OwnDesk](https://github.com/im-fahad/OwnDesk) | 首次配对需在同一 Wi-Fi 下完成 |
| 还要访问 Windows 或 Linux | [RustDesk](https://tailscale.com/docs/solutions/access-remote-desktops-with-rustdesk?tab=android)、[Devolutions RDM](https://forum.devolutions.net/topics/52313/version-20261025-march-5-2026) | RustDesk 可按 Tailscale 教程配置。RDM 需要目标设备提供对应协议的服务 |
| 主要操作终端和开发任务 | [Herdr](https://herdr.dev/app/docs/)、[Andy](https://github.com/j-roskopf/Andy/blob/main/docs/ANDROID_MOBILE.md) | Herdr 面向终端会话。Andy 另提供 VNC 桌面入口 |
| 同屋遥控，看着 Mac 屏幕移动指针 | [Remote Mouse](https://www.remotemouse.net/onlyforapp)、[Android BT Remote](https://github.com/jqssun/android-bt-remote) | 一个使用配套助手，另一个使用蓝牙 |

## PalmDeck 和 MeowDisplay

两款都能用 Tailscale 远程连接、选择单个窗口，也都能关掉视频后继续用触控板。PalmDeck 还可以在[会话工具](app/src/main/java/dev/palmdeck/MainActivity.java#L801-L838)里查看性能统计，或在支持画中画的手机上开小窗观看。系统声音默认关闭，需 Mac 允许、手机开启。即使只看一个窗口，声音也可能包含其他应用和通知。

| 场景 | PalmDeck | MeowDisplay |
| --- | --- | --- |
| 安装 | Android 9+。macOS 14+，本地签名 | [Android 2.0](https://play.google.com/store/apps/details?id=com.raisecaterror.meowdisplay.android) 需要 Android 10+。[Mac 2.2](https://meowdisplay.app/docs) 需要 macOS 14+，支持两种芯片，已做 Apple 公证 |
| 窗口和显示器 | 普通连接从主屏开始，可切换为[单独采集一个窗口或一块已有显示器](mac/Sources.swift#L6-L29)。支持双指缩放和[放大当前窗口](app/src/main/java/dev/palmdeck/Pad.java#L236-L253)，不创建虚拟屏 | [窗口视图](https://play.google.com/store/apps/details?id=com.raisecaterror.meowdisplay.android)能选择一个或多个窗口，也能镜像桌面或扩展显示器 |
| 只用触控板 | 可在 Mac 开启连接前勾选[仅控制键鼠](mac/App.swift#L286-L288)，全程不采集画面和声音。普通连接也能在手机上切到纯触控板，[停止画面和声音](mac/Server.swift#L442-L461) | 关闭 [Video](https://github.com/raiseCatError/meowdisplay/blob/main/README.md#trackpad-mode-without-the-picture) 仍可操作键鼠。用 [Pause](https://meowdisplay.app/features) 暂停串流时，输入也会暂停 |
| 手机打字 | 在有画面时，点击[能识别的非密码输入框](mac/Desktop.swift#L512-L535)会请求弹出键盘。支持 Mac 组合键，能获取文字光标位置时会[跟随放大](app/src/main/java/dev/palmdeck/Pad.java#L141-L157)。密码框或未识别时可手动打开键盘 | 可点键盘按钮，提供输入预览条和跟随文本光标的缩放。能否点到特定 Mac 输入框就弹出 Android 键盘，仍需实测 |
| 外出重连 | 首次用八位码配对并记住手机后，可免码再连。前台断网时[最多自动重试 4 次](app/src/main/java/dev/palmdeck/MainActivity.java#L692-L713)。若[无法确认原窗口或副屏](app/src/main/java/dev/palmdeck/MainActivity.java#L599-L614)，会停止恢复。普通切后台会断开 | [配对后可经 Tailscale 连接](https://github.com/raiseCatError/meowdisplay/blob/main/PARITY.md)，远程断线可在前台有限次重试。[允许连接和允许控制分开设置](https://meowdisplay.app/features)，外出前请验证能实际移动指针 |

PalmDeck 0.4.0 的新功能已做模拟桌面、音频和 Android 界面测试。真实手机上的键盘、画中画、跨屏和声音体验仍需验证。外出前请确认 Mac 正在共享，关掉手机 Wi-Fi 试一次。Mac 重启后要手动重新开启共享。

MeowDisplay 的 [Android 平台对照表](https://github.com/raiseCatError/meowdisplay/blob/main/PARITY.md)区分了真机验证与单元测试。开发者报告用手机移动网络和 Tailscale 验证过远程重连。输入预览条做过手机检查，光标跟随只有单元测试记录。两款在相同手机、输入法和网络上的实际差异，见下方复测方法。

## 40 个备选方案

以下资料核对于 2026-12-26。40 项按用途分组，每个产品或组合计一次，含上文介绍的 MeowDisplay，另有终端、蓝牙和 iOS 等相邻场景。产品名和表内链接指向项目、厂商、应用商店或作者说明。各地区的价格和版本可能变化。本文未对这些产品做统一真机测试，排列顺序与性能无关。

**Tailscale 一栏怎么看？** “有说明”表示产品方或 Tailscale 写明了连接方法。“内置”表示产品集成了相关能力。“可试 IP”表示基于私网地址或协议兼容性可以尝试，尚未验证这组设备。“待核实”表示 Android 端能否沿用已有 Tailscale 网络仍需确认。实际连接可能经过[中继](https://tailscale.com/docs/reference/connection-types)。

### 手机与 Mac 配套应用

| 方案 | Tailscale | 使用方式与条件 | 费用或许可 |
| --- | --- | --- | --- |
| [MeowDisplay](https://play.google.com/store/apps/details?id=com.raisecaterror.meowdisplay.android) | 有说明 | 触控板、直触、单窗口、扩展屏、画中画和离线演示。可单独关闭视频 | 免费 · [GPL-3.0](https://github.com/raiseCatError/meowdisplay) |
| [Tetherly](https://play.google.com/store/apps/details?id=link.tetherly) | 有说明 | Android 12+，macOS 14+。扫码或发现附近 Mac，核码后在 Mac 上批准。[支持直触、触控板和 Mac 快捷键](https://www.datahase.com/products/tetherly) | 收费待核实 |
| [OwnDesk](https://github.com/im-fahad/OwnDesk) | 有说明 | Android 8+，macOS 14+。扫码配对，可用触控板、直触和 SSH 终端。Intel Mac 需自行构建 | MIT |
| [CmdPalm](https://github.com/rahatsagor/CmdPalm) | 有说明 | 手机浏览器扫码连接。画面下方可放触控板或键盘。可把 Mac 的 Tailscale 地址写入配对二维码 | 免费 · AGPL-3.0 |
| [DeskDUO Remote](https://play.google.com/store/apps/details?id=pro.digitaldive.deskduo) | 有说明 | Android 配合 Mac 上的 DeskDUO Host。支持直触、精确指针、多屏切换，折叠屏可用下半屏滑动 | 试用 7 天，年付或买断 |
| [Sill for Android](https://github.com/rahimnathwani/sill-android#controls) | 有说明 | [Sill](https://github.com/Saffsanity/sill) 的第三方 Android 客户端。可扫码、选窗口、使用 Mac 修饰键。Android 版文档把触控板列为尚未提供 | 客户端 Apache-2.0 |
| [Yosei Pad](https://github.com/GuangYiDing/yosei-pad) | 内置 | 面向 Android 10+ 平板的第三方客户端，需匹配 Yosei Mac 版本。提供中文联想和键位映射。[作者介绍](https://www.v2ex.com/t/1263809) | 客户端源码可见，Mac 另计 |
| [QuietDesk](https://github.com/nXiaoK/QuietDesk) | 内置 | Android 10+。可选择应用或窗口，支持 Tailscale、Headscale、局域网和自托管中继 | MIT |
| [MacRemote](https://eeman1113.github.io/MacRemote/) | 待核实 | Android 8+，macOS 15+。通过本地 Wi-Fi 连接。可在触控板上方看画面，放大时切到原生像素 | 免费开源 |
| [remoteYourDevice](https://github.com/HarithBashar/remoteYourDevice) | 待核实 | Android 可控 Mac 或 Windows，扫码配对，使用 Wi-Fi 或自建中继，提供触控板、直触和快捷键 | 免费 · AGPL-3.0 |

### 屏幕共享和 VNC 客户端

VNC 是远程桌面协议。Mac 自带屏幕共享，但不同客户端支持的认证方式有差异。表中也有需要另装服务端的组合。

| 方案 | Tailscale | 使用方式与条件 | 费用或许可 |
| --- | --- | --- | --- |
| [DualMac](https://play.google.com/store/apps/details?hl=zh_CN&id=com.mariuslabs.dualmac) | 有说明 | Android 12+。使用 Mac 内置屏幕共享，可填 IP 或 Tailscale 名称。支持直触、触控板和文本剪贴板。[开发者说明](https://play.google.com/store/apps/details?hl=en_GB&id=com.mariuslabs.dualmac)列出切后台后保留连接 25 秒 | 收费待核实 |
| [Devolutions RDM](https://devolutions.net/remote-desktop-manager/release-notes/android/) | 可试 IP | [Android 更新说明](https://forum.devolutions.net/topics/52313/version-20261025-march-5-2026)列出 RDP、VNC 会话的自动键盘选项，以及 RDP、ARD、VNC 和 SSH 断线重连。ARD 的键盘行为要单独确认 | [Solo 免费，团队付费](https://devolutions.net/landing/remote-desktop-manager-free-it/) |
| [bVNC](https://play.google.com/store/apps/details?hl=en&id=com.iiordanov.freebVNC) | 可试 IP | 支持 Mac 认证、单手操作、拖动、缩放和屏幕辅助键 | [GPL-3.0，免费及 Pro 版](https://github.com/iiordanov/remote-desktop-clients) |
| [AVNC](https://github.com/gujjwal00/avnc) | 可试 IP | 需兼容的 VNC 服务。提供自定义手势、画中画、虚拟键和[无视频模式](https://github.com/gujjwal00/avnc/releases) | GPL-3.0 |
| [MultiVNC](https://github.com/bk138/multivnc) | 可试 IP | 需兼容的 VNC 服务。[Android 客户端](https://play.google.com/store/apps/details?hl=en&id=com.coboltforge.dontmind.multivnc)提供触控板模式、鼠标键震动反馈和双指滑动 | GPL-3.0 |
| [RealVNC Connect](https://help.realvnc.com/hc/en-us/articles/360018541231-Using-RealVNC-Viewer-for-Mobile-to-control-a-remote-device) | 按套餐 | 按 Viewer 与 Server 组合比较。手机可缩放、拖动和发送特殊键。[按 IP 直连](https://help.realvnc.com/hc/en-us/articles/38538874117533-RealVNC-Viewer-and-Server-Basics)取决于订阅 | [非商业 Lite 免费](https://www.realvnc.com/en/connect/plan/lite/)，另有付费版 |
| [Ferry Android Beta](https://ferryremote.com/zh-hans/) | 待核实 | 需要 Android 8+ 和 64 位 ARM。官网列出 Mac 屏幕共享、触控板、快捷键栏和 Tailscale 目录，Android 测试版仅有部分功能 | Android 计费待核实 |

### 跨平台远程桌面

| 方案 | Tailscale | 使用方式与条件 | 费用或许可 |
| --- | --- | --- | --- |
| [remote-control](https://github.com/Peteroooooooo/remote-control/blob/main/docs/guides/android.md) | 待核实 | Android 10+ arm64。可扫码或用连接码，提供窗口预览、Mac 键位、直触、触控板和后台保持 | 免费 · [AGPL-3.0](https://github.com/Peteroooooooo/remote-control) |
| [Jump Desktop](https://www.jumpdesktop.com/download-web-android.html) | 待核实 | [Android 测试版](https://play.google.com/store/apps/details?id=com.p5sys.jump.android)配合 Jump Desktop Connect，使用 Fluid。提供缩放、精确指针、多屏、音频和外接键鼠支持 | 测试版免费，另有[付费方案](https://jumpdesktop.com/pricing-plans.html) |
| [RustDesk](https://github.com/rustdesk/rustdesk) | [有说明](https://tailscale.com/docs/solutions/access-remote-desktops-with-rustdesk?tab=android) | 可用公共服务或自托管。支持指定 IP 连接和[鼠标与触摸模式](https://rustdesk.com/docs/en/client/android/)。复测中文时可参考[输入问题讨论](https://github.com/rustdesk/rustdesk/discussions/14288) | 开源免费，另有 [Pro](https://www.rustdesk.com/pricing/?lang=en) |
| [AnyDesk](https://support.anydesk.com/docs/anydesk-for-android) | 待核实 | [局域网直连](https://support.anydesk.com/docs/anydesk-is-slow-despite-having-a-lan-connection)与移动端自填地址需分开核对。Android 提供鼠标、触控板、直触和自动键盘开关 | [非商业个人免费，商业付费](https://anydesk.com/en/solutions/remote-access) |
| [TeamViewer](https://www.teamviewer.com/en-us/solutions/use-cases/remote-desktop/android/) | 待核实 | 可使用账号和设备 ID 连接，Android 可控制 Mac 的鼠标和键盘 | [个人非商业免费，商业付费](https://www.teamviewer.com/en/legal/product-descriptions/teamviewer-remote/) |
| [Chrome Remote Desktop](https://support.google.com/chrome/answer/1649523?co=GENIE.Platform%3DAndroid&hl=en) | 待核实 | 通过 Google 账号和主机组件连接，支持[直连和中继](https://support.google.com/chrome/a/answer/16364503?hl=en)。Android 控 Mac 使用虚拟触控板，可双指缩放、长按拖动 | 未见单独订阅说明 |
| [Splashtop Personal](https://www.splashtop.com/products/personal) | 待核实 | [Android 有触摸和鼠标模式](https://support-splashtoppersonal.splashtop.com/hc/en-us/articles/5995195872027-New-features-in-Splashtop-Personal-App-for-Android)。本地和异地使用的许可不同 | 个人同网有限免费，异地加购 |
| [NoMachine](https://www.nomachine.com/support/documents/getting-started-with-nomachine-for-android) | 可试 IP | [Android 可填写私网 IP](https://www.nomachine.com/everybody/nomachine-for-mobile)，也可通过 Network 使用机器 ID。支持手势和实体键鼠 | 移动端免费，[主机端另核](https://www.nomachine.com/) |
| [HopToDesk](https://www.hoptodesk.com/) | 待核实 | 默认使用设备 ID，支持文件传输。[文档](https://help.hoptodesk.com/)有 Direct IP 说明，[Android 入口](https://play.google.com/store/apps/details?id=com.hoptodesk.app)待核实 | 基础功能免费，管理平台另计 |

### 国内远控服务

| 方案 | Tailscale | 使用方式与条件 | 费用或许可 |
| --- | --- | --- | --- |
| [向日葵](https://sunlogin.oray.com/news/58009.html) | 待核实 | 通过同账号设备或识别码连接，支持触摸、鼠标模式、缩放和无人值守 | [基础免费，会员分档](https://sunlogin.oray.com/news/57979.html) |
| [ToDesk](https://www.todesk.com/special_fullplatformcoverage.html) | 待核实 | 通过设备列表访问，提供模拟触屏、指针和跨端剪贴板。Mac 键位映射以 Android 版本为准 | [免费及个人付费档](https://www.todesk.com/pricing_pc) |
| [网易 UU 远程](https://app.mi.com/details?id=com.netease.uuremote) | 待核实 | Android 应用说明列出 Mac 被控、多屏和按键映射 | 基础免费，有[会员](https://apps.apple.com/cn/app/uu%E8%BF%9C%E7%A8%8B-%E6%B5%81%E7%95%85%E5%8F%AF%E9%9D%A0-%E5%B0%B1%E6%98%AF%E5%A5%BD%E7%94%A8/id1642306791)，各平台价格分开 |
| [RayLink](https://www.raylink.live/helpcenter/support-1031.html) | 待核实 | [Android 和 Mac 客户端](https://www.raylink.live/download.html)通过设备码和密码连接。[移动端教程](https://www.raylink.live/news/post-id-1421/)列出虚拟鼠标和组合键 | [基础免费，另有会员](https://www.raylink.live/price.html?from=top_banner_jymember) |

### 游戏串流和身边遥控

| 方案 | Tailscale | 使用方式与条件 | 费用或许可 |
| --- | --- | --- | --- |
| [Moonlight + Sunshine](https://github.com/moonlight-stream/moonlight-docs/wiki/Setup-Guide) | 有说明 | Mac 运行 [Sunshine](https://github.com/LizardByte/Sunshine)，手机安装 Moonlight。适合对照动态画面，Mac 的采集和输入要求按主机端版本核对 | 开源，自建主机端 |
| [Parsec](https://support.parsec.app/hc/en-us/articles/32381582866452-Install-Parsec-App-on-Android) | 待核实 | Android 端属实验性支持，有键鼠兼容限制。[Mac 被控](https://support.parsec.app/hc/en-us/articles/32381555792148-Install-Parsec-App-on-macOS)需满足系统和硬件要求 | [个人免费，另有付费版](https://parsec.app/pricing) |
| [Remote Mouse](https://www.remotemouse.net/) | [有说明](https://www.remotemouse.net/onlyforapp) | 手机配合电脑端助手，可填 Tailscale IP。适合看着电脑屏幕使用手机键盘、鼠标和触控板 | [基础免费，Pro 订阅或买断](https://www.remotemouse.net/terms) |
| [Unified Remote](https://www.unifiedremote.com/features) | 待核实 | 多指键鼠、媒体遥控和第三方键盘。完整版本包含 Screen Viewer | 基础免费，按平台买断完整版 |
| [KDE Connect](https://kdeconnect.kde.org/) | 待核实 | [Android 与 macOS 均有客户端](https://kdeconnect.kde.org/download.html)。提供设备协同、演示遥控和虚拟触控板，Mac 插件覆盖范围需核实 | 免费开源 |
| [Android BT Remote](https://github.com/jqssun/android-bt-remote) | 蓝牙 | Android 9+ 模拟蓝牙键鼠，Mac 端无需桌面服务。限蓝牙覆盖范围 | 开源 |

### 终端、开发工具和其他平台参照

| 方案 | Tailscale | 使用方式与条件 | 费用或许可 |
| --- | --- | --- | --- |
| [Herdr](https://herdr.dev/app/docs/) | 有说明 | [Android 应用](https://play.google.com/store/apps/details?id=dev.herdr.app)可通过 SSH 或 Tailscale SSH 接入主机上的终端与开发任务，支持文字和语音输入 | 提供源码，移动端条款另核 |
| [Andy](https://github.com/j-roskopf/Andy/blob/main/docs/ANDROID_MOBILE.md) | 有说明 | 保存 Tailscale 名称或地址。桌面走 VNC，项目对话和提醒通过配套服务提供 | [MIT](https://github.com/j-roskopf/Andy) |
| [NiceScreens](https://www.v2ex.com/t/1261413) | 内置 | 以作者演示的 iPhone 和 iPad 为参照。提供触摸、触控板及免连电脑的练习桌面 | Apple 端，按商店计费 |
| [MeshPin](https://www.v2ex.com/t/1262202) | 待核实 | 作者介绍了组网与远程桌面一体的方案。能否接入现有 Tailscale 网络、Android 能否控制 Mac 仍需核实 | 许可待核实 |

## 怎样在自己的设备上比较

在同一台手机和 Mac 上，固定显示设置、输入法和网络条件，记下两端的应用与系统版本。先试默认配置，再记录改了哪些选项。无法完成的任务请区分功能不适用、版本限制、权限缺失和操作失败。

| 任务 | 怎么试 | 记录什么 |
| --- | --- | --- |
| 第一次连接 | 从打开下载页到第一次移动 Mac 指针。注明是否已装好 Tailscale | 耗时、手动输入项、在哪一步需要帮助 |
| 看清并点准 | 打开同一份 12 号字的测试文档，找到指定字符，点一个小按钮 | 误读、误点和缩放次数 |
| 输入中文 | 输入「明天 10 点，修复 issue-42」，改成 11 点，再收起键盘 | 键盘是否自动弹出，是否漏字、重复输入、遮挡光标或丢失原阅读位置 |
| 恢复会话 | 分别试切后台 15 秒、Wi-Fi 切移动网、断网 10 秒 | 回到原窗口并能点击的时间，是否需要重新配对或在 Mac 批准。重复测试时保留失败次数 |
| 只用触控板 | 眼睛看 Mac，手机横屏移动、选字、滚动、右击 | 误触情况，能否关掉视频后继续操作，首次连接是否需要录屏权限 |

## 补充或更正

发现版本变化或资料有误，欢迎[提交公开 Issue](https://github.com/mkloveyy/PalmDeck/issues/new)。请写清产品名、两端版本、对应条目和官方链接，或附脱敏后的复现步骤。请勿在公开讨论中上传设备地址、配对码、密钥、真实桌面内容或安全漏洞细节。
