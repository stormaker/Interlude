<p align="center"><img src="assets/icon.png" width="128" alt="Interlude 应用图标"></p>

<h1 align="center">Interlude · 時中</h1>

<p align="center"><b>此时此刻，关注自己，就在此间。</b><br>原生 macOS 专注与休息计时工具</p>

<p align="center"><a href="https://github.com/stormaker/Interlude/releases/download/v0.1.1/Interlude-0.1.1.dmg"><b>下载 Interlude 0.1.1（DMG，22 MB）</b></a> · <a href="https://github.com/stormaker/Interlude/releases">所有版本</a> · <a href="#english">English</a></p>

## 系统要求

- Apple Silicon（M 系列）Mac，不支持 Intel
- macOS 13 或更高版本（最低目标；目前仅在开发者本机验证）

## 安装

1. 下载并打开 `Interlude-0.1.1.dmg`。
2. 将 **Interlude.app** 拖到 **Applications**。
3. 从 Applications 打开。Interlude 常驻菜单栏，点击倒计时数字即可唤出窗口。

> **首次打开会被 macOS 拦截。** 当前版本未经 Apple 公证。确认文件来自本页后，先尝试打开一次，再到 **系统设置 → 隐私与安全性** 点 **仍要打开**。参见 [Apple 官方说明](https://support.apple.com/zh-cn/102445)。如果系统提示文件已损坏或校验和不一致，请不要继续安装。

校验下载文件，结果应与 Release 中的 `.sha256` 一致：

```sh
shasum -a 256 ~/Downloads/Interlude-0.1.1.dmg
```

## 功能

- **专注与休息**：默认专注 30 分钟、休息 5 分钟，时长可调；菜单里可直接「休息 5 分钟」。
- **极简模式**：只显示倒计时，右键恢复完整界面或操作计时。
- **如实记录**：暂停不计时，中断单独记录；睡眠时自动暂停，退出的时间不会补算为专注。
- **外观**：六种皮肤，十档原生毛玻璃材质。
- **声音**：专注结束与休息结束可分别选择提示音；专注时可循环播放 Zen Wind 背景音乐（默认关闭）。
- **导出与备份**：CSV、JSON 导出；运行期间每 30 分钟完整备份一次，保留最近 5 份。
- **多台 Mac 同步**：选择同一个 iCloud Drive 或网盘文件夹，按记录合并。跨设备同步尚未充分实测。
- **三种语言**：简体中文、繁體中文、English。

## 数据与隐私

无需账号，没有服务端。记录保存在本机：

```
~/Library/Application Support/Interlude/
```

只有在你主动选择同步文件夹后，记录才会写入该文件夹，由对应网盘负责传输。更新应用不会删除记录。

## 反馈

请在 [Issues](https://github.com/stormaker/Interlude/issues) 说明 macOS 版本、芯片型号和复现步骤。

## 从源码构建

需要 macOS、Xcode Command Line Tools、Rust stable 和 Python 3（仅测试使用）。

```sh
./scripts/build.sh
open dist/Interlude.app
```

运行测试：

```sh
cargo test --manifest-path core/Cargo.toml --locked
./scripts/test-sounds.sh
./scripts/test-focus-music.sh
./scripts/test-localization.sh
python3 scripts/smoke.py   # 需要先构建
```

代码结构：`core/` 是 Rust 核心，`native/` 是 macOS 界面，`prototype/` 是早期网页原型。

## 许可证

项目代码以 [MIT 许可证](LICENSE) 开源。第三方图标与音频不在 MIT 范围内，各自适用原许可，见下方致谢。

## 说明与致谢

- 技术：Rust 负责计时、记录与同步，SwiftUI / AppKit 提供原生界面，不含 WebView。
- 图标：[IconPark](https://github.com/bytedance/IconPark)，Apache-2.0。
- 背景音乐：Zen Wind，grand_project，来自 [Pixabay](https://pixabay.com/)，适用 [Pixabay 内容许可](https://pixabay.com/service/license-summary/)。
- 可选的 macOS 系统提示音直接读取自你的 Mac，不包含在安装包中。Interlude 与 Apple 无关联。

## English

Interlude is a native focus and break timer for the macOS menu bar, with a minimal mode, session history, CSV/JSON export, automatic local backups and optional folder-based sync. No account, no server.

**Requires** an Apple Silicon Mac with macOS 13 or later.

**Install:** [download the DMG](https://github.com/stormaker/Interlude/releases/download/v0.1.1/Interlude-0.1.1.dmg), drag Interlude.app to Applications, and open it. This build is not notarized by Apple, so macOS will block the first launch: try opening it once, then choose **Open Anyway** in **System Settings → Privacy & Security**.

**Build from source:** run `./scripts/build.sh` with Xcode Command Line Tools and Rust stable installed.

The code is [MIT licensed](LICENSE). Third-party icons and audio keep their own licenses.
