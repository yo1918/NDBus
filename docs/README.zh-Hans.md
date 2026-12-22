# NDBus

[English](../README.md) | [한국어](README.ko.md) | [日本語](README.ja.md) | **简体中文**

通过 **雷雳网桥（Thunderbolt Bridge / `bridge0`）** 在两台 Mac 之间实现超低延迟、无损直通 Hi-Fi 音频共享的开源 macOS 应用。

零外部依赖（纯 Apple SDK + C11），支持无压缩 **32-bit Float Linear PCM**、最高 192 kHz 采样率自动匹配、**CRC32 位精确校验**、原生虚拟麦克风驱动以及 **10 种界面语言**。

<p align="center">
  <img src="screenshots/preview-en.png" alt="NDBus 菜单栏界面" width="460" />
</p>

---

## 核心特性

- **收听远程 Mac 系统音频（远程 Mac → 主 Mac）**
  - 基于 macOS 14.2+ CoreAudio Process Tap 采集系统音频，通过雷雳网桥传输无压缩 32-bit Float PCM。
  - 音量设为 **100%** 时跳过乘法运算，实现**位精确无损直通（Bit-Transparent）**。
  - 支持 **44.1 / 48 / 88.2 / 96 / 192 kHz**，自动匹配主 Mac DAC 的采样率以避免重采样。
- **Hi-Fi 位精确校验与信号路径可视化**
  - **菜单栏实时采样率读数**：在 macOS 菜单栏直接显示当前活跃音频流采样率（例如 `96 kHz`，可在 **高级设置 → 在菜单栏显示采样率** 中开关）。
  - **信号路径（`Signal Path`）仪表卡片**：内嵌黑曜石玻璃卡片，直观呈现 **`Bit-Exact`** 与 **`Hi-Res`** 状态徽章，并可展开 4 级光纤时间线（`远程采集 → 雷雳链路 → 信号处理 → 主输出 DAC`）。
  - **非实时线程 CRC32 位精确完整性校验**：在实时音频线程之外周期性计算 PCM 帧窗口的 IEEE 802.3 CRC32 校验值，并通过 TCP 控制通道完成收发比对（完全兼容现有 UDP v1 音频协议）。
  - **液晶玻璃 L/R 峰值电平表**：带悬浮峰值保持游丝与 dBFS 数值读数的 `-48` 至 `0 dBFS` 立体声电平表。
  - **悬浮暗色玻璃 DAC 迷你 HUD**：不抢占键盘焦点、不打断全屏应用的悬浮仪表盘，支持 `关闭` / `自动提示` / `固定显示` 三种模式。
  - **统一黑曜石丝绒暗色玻璃 UI**：与全新 `NDBus` 应用图标呼应的深色玻璃质感与水晶波形细节。
- **双向麦克风共享（主 Mac 麦克风 → 远程 Mac 虚拟麦克风）**
  - 将主 Mac 麦克风以共享模式传输至远程 Mac 的虚拟麦克风（优先使用应用内置的 Universal `arm64` + `x86_64` C11 HAL 驱动 `NDBusMic.driver`，支持一键安装；未安装时自动回退至 `BlackHole 2ch`）。
  - 基于 CoreAudio AUHAL（`kAudioUnitSubType_HALOutput`）直接采集并传输无任何 DSP 染色的纯净无加工 **32-bit Float Linear PCM**。
- **零配置自动发现与断线重连**
  - 用雷雳 3 / 4 / 5 数据线直连两台 Mac 即可自动识别 `bridge0`（支持 macOS 默认 `169.254.x.x` 链路本地地址与网桥子网），默认拒绝 Wi-Fi 或普通局域网连接（仅在高级设置中手动指定“对端 IP”时放行），休眠唤醒后自动重连。
  - 若两台 Mac 角色冲突，界面会提示并提供一键切换按钮。
- **内置 10 种语言**
  - 支持英语、韩语、日语、简体中文、繁体中文、西班牙语、德语、法语、葡萄牙语（巴西）与俄语，可在 **高级设置 → 语言** 中实时切换。

<p align="center">
  <img src="screenshots/signal-path-en.png" alt="NDBus 4 级信号路径与 CRC32 位精确校验" width="430" />
</p>
<p align="center">
  <img src="screenshots/hud-en.png" alt="NDBus 悬浮 DAC 迷你 HUD" width="380" />
</p>

---

## 快速开始

1. 使用 **雷雳 3 / 4 / 5 数据线**直连两台 **macOS 14.2+** Mac（Apple Silicon `arm64` 与 Intel `x86_64` Universal Binary；不支持仅充电 USB-C 线，无需手动设置 IP）。
2. 从 [GitHub Releases](https://github.com/yo1918/NDBus/releases) 下载并打开 **`NDBus-*.dmg`**（精简的 `NDBus.app → Applications` 双图标拖拽安装器，**Apple Developer ID 签名与公证**），将 **`NDBus.app`** 拖入 **`Applications`** 文件夹。
3. 在两台 Mac 上启动 NDBus，内置的 **10 语言设置指南**会自动打开，无需终端即可完成角色选择、网桥检测、权限设置以及内置虚拟麦克风驱动的一键安装。
4. 在主 Mac 菜单栏打开总开关即可（若系统已安装 `BlackHole 2ch`，也会自动识别作为备用方案）。

> **命令行脚本与独立驱动（`.zip`）：** `.dmg` 为纯净的双图标拖拽安装器（`NDBusMic.driver` 已内置于 `NDBus.app` 中，可在设置指南内一键安装）；命令行脚本（`Install.command`、`Uninstall.command`、`install-driver.sh`）与独立的 `NDBusMic.driver` 包含在 **`NDBus-*.zip`** 压缩包中。卸载时可运行 `.zip` 中的 `Uninstall.command`（或源码目录中的 `Scripts/Uninstall.command`）。

---

## 许可协议

基于 [MIT License](../LICENSE) 免费开源（无订阅、无付费墙、无遥测数据）。

*声明：BlackHole 是 Existential Audio Inc. 的商标。NDBus 不包含、不链接、也不再分发 BlackHole，仅在用户自行安装 `BlackHole 2ch`（[existential.audio/blackhole](https://existential.audio/blackhole/)）时自动检测作为兼容备选。*

---

<!-- POLAR_DONATION_SLOT: 确认 Polar 链接后取消下方注释即可显示
NDBus 是免费开源软件，捐赠完全自愿。[支持开发](https://YOUR_CONFIRMED_POLAR_URL)
-->

## 开发者的其他作品

- **NDPane** — [https://ndpane.com/?ref=ndbus](https://ndpane.com/?ref=ndbus)
