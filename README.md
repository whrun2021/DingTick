<div align="center">
  <img src="apps/windows/src-tauri/icons/128x128@2x.png" width="88" height="88" alt="叮刻 DingTick 图标" />
  <h1>叮刻 (DingTick)</h1>
  <p><strong>原生轻量级的跨平台钉钉考勤倒计时、全屏防漏打卡提醒与工时统计桌面助手</strong></p>
  <p>
    支持 <strong>macOS</strong>（菜单栏常驻 · Swift 6 + SwiftUI + AppKit）与 <strong>Windows</strong>（系统托盘 &amp; 桌面悬浮胶囊 · Tauri v2 + React + Rust）
  </p>
  <p>
    <a href="#核心功能">核心功能</a> ·
    <a href="#页面预览">页面预览</a> ·
    <a href="#安装与使用">安装与使用</a> ·
    <a href="#从源码构建与开发">源码构建</a> ·
    <a href="#常见问题">常见问题</a> ·
    <a href="LICENSE">MIT License</a>
  </p>
</div>

---

**叮刻 (DingTick)** 通过钉钉官方开源 CLI [`dingtalk-workspace-cli (dws)`](https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli) 自动同步你的个人钉钉排班、班次午休时段与实时打卡记录，将其转化为清晰直观的桌面考勤面板、多显示器全屏防漏打卡提醒以及月度工时统计日历，助你精准把握上下班节点、告别忘记打卡。

---

## 核心功能

### 1. 实时考勤倒计时与工作日时间轴
- **全状态考勤感知**：统一按北京时间（`Asia/Shanghai`）实时计算，完整覆盖 **12 种考勤状态**——`未连接钉钉`、`待同步`、`休息`、`距上班`、`上班到点`、`已过上班卡点`（30 分钟弹性窗内）、`已超过弹性时段`、`距下班`（区分钉钉确认 / 手动确认 / 暂估参考）、`待核对`、`下班到点`、`加班中` 与 `已打卡`。
- **横向工作日时间轴**：主卡片内置横向进度条，直观展示今日进度百分比、琥珀色午休时段、当前时刻竖标以及超点后的加班延伸段。
- **弹性打卡与手动卡点**：当钉钉排班尚未返回调整后的下班时间（`changedCheckTime`）时，自动以「暂估」方式提示（`≈ HH:mm:ss`）；点击「预设下班」或「确认今日卡点」可内联修改：
  - 支持 `18:30`、`1830`、空格或中文冒号等宽松时间格式输入；
  - 提供 `−5` / `+5` 分钟快捷微调；
  - 在 30 分钟弹性上班窗内打卡时，支持一键「按打卡推算」顺延今日下班卡点，也可随时「恢复」。

### 2. 多显示器全屏防漏打卡提醒浮层
- **原生顶层穿透渲染**：macOS 基于 AppKit `.screenSaver` 透明窗口、Windows 基于 Win32 `UpdateLayeredWindow` 分层窗口绘制，**全鼠标穿透、不抢占键盘焦点与输入法**、自动覆盖所有外接显示器，并遵守系统「减弱动态效果」辅助功能设置。
- **上班未打卡红光预警**：开机、屏幕解锁或进入设定提前量（支持 `上班准点` 及提前 `5 / 15 / 30 / 60 / 120 / 180 分钟`，默认提前 1 小时）时若仍未打上班卡，屏幕四周亮起红色呼吸光晕并顶部提示「请打上班卡」。提醒期间每 15 秒轮询打卡状态，打卡后自动消失，也可在主面板中手动关闭。
- **下班 10 秒倒计时圆环与绿光提醒**：确认卡点进入最后 10 秒时，屏幕中央弹出圆形倒计时表盘（最后 3 秒高亮提示）；到点切换为翡翠绿全屏呼吸光晕与「请打下班卡」提示胶囊，可在面板点击「停止绿色提醒」停止。
- **系统通知与休眠/锁屏感知**：暂估参考下班点到点时发送系统核对通知；锁屏或系统休眠时自动隐藏浮层，唤醒或解锁后立即重新同步最新状态。设置页提供独立的「预览上班提醒」与「预览下班提醒」（下班预览含 3 秒倒计时），可随时安全试看效果。

### 3. 工作台
- **多维工时汇总**：顶部三联卡片展示 `本周工时` / `所选周工时`、`本月工时`（含出勤天数与日均工时）及 `本月加班`（含加班天数）。
- **月历视图与状态图例**：按周一至周日排列，直观标识「完整」（绿色）、「在岗」（靛蓝）与「异常」（橙色）状态，支持跨月切换与一键回到「今天」。
- **单日精准明细**：精确到秒显示上班、下班打卡时间与工作/加班时长；自动扣除已知班次休息时段（无当日排班缓存的历史日期会明确标注），跨午夜下班打卡自动显示「次日」标签。
- **缺卡与异常清单**：自动汇总当月 `迟到`、`早退`、`缺上班卡`、`缺下班卡`、`全天缺卡`、`旷工` 与 `时间异常`，点击条目即可定位到对应日期查看详情。
- **本地 30 天快照缓存**：本地持久化保存最近 30 天每日考勤快照，打开考勤统计时优先展示缓存，并按周（3 路并发、优先当前选中周）同步最新记录。
- **加班申请与软件更新**：在工作台侧栏切换到「加班申请」或「软件更新」。软件更新页支持查看当前版本和手动检查最新正式版。

### 4. 三套主题皮肤
- 内置 **默认（原生静谧玻璃）**、**圣诞限定（飘雪圣诞树 · 礼物铃铛）** 与 **春节限定（大红喜庆 · 烟花鞭炮）** 三套皮肤（macOS 默认皮肤自动跟随系统浅色/深色模式）。
- 可在主面板右上角一键切换，或在设置页直观预览选择。

### 5. 自适应低扰轮询与本地隐私
- **分时段动态同步**：上下班关键窗口期（上班前后 30/45 分钟每 5 分钟、下班前后 20/15 分钟每 2 分钟）保持高频感知；其余工作时段每 15–30 分钟同步；全屏提醒期间每 15 秒仅刷打卡结果；休息日或打完下班卡（且非暂估卡点）后停止高频后台轮询。断网或超时采用 `15s → 30s → 60s → 120s → 300s` 指数退避重试。
- **纯本地直连**：所有数据直接通过本机调用钉钉官方 CLI `dws` 获取，不经过任何第三方中转服务器；绑定账号与 30 天考勤快照均仅保存在本地应用配置中。

---

## 页面预览

> macOS 与 Windows 版本在核心交互、主题皮肤、全屏提醒效果与考勤统计页面上保持一致体验。以下高分界面预览展示了各主要视图与状态：

### 主考勤面板与主题皮肤

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/images/panel-default.png" alt="默认皮肤主面板" width="260" /><br />
      <sub><strong>默认 · 原生静谧玻璃</strong><br />倒计时主卡片、工作日时间轴、上下班打卡卡片与考勤详情</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/panel-christmas.png" alt="圣诞限定皮肤" width="260" /><br />
      <sub><strong>圣诞限定 · 飘雪圣诞树</strong><br />动态飘雪、松树礼盒、串灯铃铛节日背景</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/panel-spring-festival.png" alt="春节限定皮肤" width="260" /><br />
      <sub><strong>春节限定 · 大红喜庆</strong><br />金边回纹边框、鞭炮烟花与新春暖金配色</sub>
    </td>
  </tr>
</table>

### 考勤统计独立窗口

<p align="center">
  <img src="docs/images/statistics.png" alt="考勤统计窗口" width="820" /><br />
  <sub><strong>考勤统计窗口</strong>：周/月工时与加班汇总、月历视图、单日精确明细（含午休扣除）与缺卡/异常快速定位</sub>
</p>

### 全屏防漏打卡提醒浮层（多显示器穿透）

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/images/overlay-start.png" alt="上班打卡红色预警浮层" width="260" /><br />
      <sub><strong>上班未打卡红光预警</strong><br />四边红色呼吸光晕 + 顶部提示胶囊</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/overlay-countdown.png" alt="下班 10 秒倒计时圆环" width="260" /><br />
      <sub><strong>下班倒计时圆环</strong><br />确认卡点前 10 秒（预览为 3 秒）屏幕中央倒计时</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/images/overlay-end.png" alt="下班打卡绿色提醒浮层" width="260" /><br />
      <sub><strong>下班到点绿光提醒</strong><br />翡翠绿四边光晕 + 「请打下班卡」胶囊</sub>
    </td>
  </tr>
</table>

### 账号连接引导、手动卡点与设置面板

<table>
  <tr>
    <td align="center" valign="top" width="33%">
      <img src="docs/images/panel-onboarding.png" alt="连接钉钉账号引导页" width="260" /><br />
      <sub><strong>首次连接引导</strong><br />支持浏览器扫码授权或直接复用本机已登录账号</sub>
    </td>
    <td align="center" valign="top" width="33%">
      <img src="docs/images/panel-manual-end.png" alt="手动确认下班卡点编辑器" width="260" /><br />
      <sub><strong>手动下班卡点 &amp; 弹性推算</strong><br />支持直接输入、±5 分钟步进微调与一键按上班打卡推算</sub>
    </td>
    <td align="center" valign="top" width="33%">
      <img src="docs/images/panel-settings.png" alt="设置面板" width="260" /><br />
      <sub><strong>设置面板</strong><br />主题皮肤选择、账号管理、提醒提前量、浮层预览、悬浮胶囊与开机自启</sub>
    </td>
  </tr>
</table>

### Windows 桌面悬浮迷你计时胶囊

<p align="center">
  <img src="docs/images/floating-pill.png" alt="Windows 桌面悬浮迷你计时胶囊" width="680" /><br />
  <sub><strong>桌面悬浮胶囊（Windows 专属）</strong>：从左至右依次为「距上班」「距下班」「加班中」与「春节限定」皮肤效果；可自由拖拽至任意屏幕角落并记忆位置，点击即可展开或收起主面板</sub>
</p>

### 双端特性对比

| 特性 / 平台 | macOS (`apps/macos`) | Windows (`apps/windows`) |
| :--- | :--- | :--- |
| **技术栈** | Swift 6 · SwiftUI · AppKit | Tauri v2 · React 19 · TypeScript · Rust · Win32 |
| **常驻入口** | 顶部菜单栏图标 + 实时计时文字（含自定义绘制线性状态图标） | 系统托盘菜单 + 可拖拽桌面悬浮迷你计时胶囊（自动记忆坐标） |
| **主题质感** | 原生毛玻璃（`.regularMaterial`），默认皮肤自动跟随系统浅/深色 | 半透明圆角悬浮面板 + Canvas 动态节日特效 |
| **全屏提醒** | AppKit `.screenSaver` 层级多屏透明 `NSWindow` | Win32 `UpdateLayeredWindow` 多屏分层顶层窗口 |
| **开机自启** | `SMAppService.mainApp` 系统登录项 | `tauri-plugin-autostart` 开机自动启动（静默驻留） |
| **系统通知** | `UNUserNotificationCenter` | `tauri-plugin-notification` |
| **分发格式** | `DingTick-*-macos-arm64.dmg` / `x86_64.dmg` | NSIS 安装包 (`.exe`) & 绿色便携压缩包 (`portable.zip`) |

---

## 安装与使用

### 环境要求
- **macOS**：macOS 14.0 (Sonoma) 及以上，原生支持 Apple Silicon (`arm64`) 与 Intel (`x86_64`)。
- **Windows**：Windows 10 / 11 (x64)，需具备 Microsoft Edge WebView2 Runtime（Windows 11 默认内置）。

### 1. 下载安装（推荐）

在 GitHub Releases 选择对应的平台和版本。文件名带 `with-dws` 的版本内置钉钉 CLI，带 `without-dws` 的版本使用系统中已安装的 CLI。可用 `SHA256SUMS.txt` 核对下载文件。[GitHub Releases](https://github.com/whrun2021/DingTick/releases)

- **macOS** 下载 Apple 芯片（`arm64`）或 Intel 芯片（`x86_64`）的 DMG。打开镜像后将已签名并公证的 **叮刻 (`DingTick.app`)** 拖入「应用程序」。
- **Windows** 下载 x64 安装包（`.exe`）并按向导安装。

### 2. 快速上手

1. **启动应用**
   - **macOS**：运行后常驻在屏幕顶部菜单栏右侧，点击图标与计时即可打开面板。工作台打开后，可点击 Dock 图标切回工作台。
   - **Windows**：运行后默认显示「桌面悬浮计时胶囊」并驻留系统托盘。左键点击胶囊或托盘图标打开主面板，右键托盘图标可快速打开工作台、显示或隐藏悬浮胶囊、立即刷新或退出。
2. **连接钉钉账号**
   - 点击 **扫码连接钉钉**，在自动打开的浏览器页面完成钉钉扫码与目标组织授权，随后在面板列表中点击绑定账号。
   - 如果你此前已经在终端中通过 `dws auth login` 登录过，可直接点击 **使用已登录账号** 跳过扫码直接绑定。
3. **日常考勤查看与手动微调**
   - 连接后主面板自动同步今日班次、午休时段及上下班打卡记录，并在菜单栏 / 悬浮胶囊实时跳秒显示。
   - 若今日显示「暂估」（尚未拿到钉钉确认的弹性下班卡点），可点击 **预设下班** 或 **确认今日卡点** 输入目标下班时间，或直接点 **按打卡推算** 一键顺延。
   - 遇到正在闪屏提醒时，可点击面板顶部的 **关闭红色预警** 或 **停止绿色提醒** 提前结束当前浮层。
4. **打开工作台与设置**
   - 点击面板右上角 **工作台**，或从 Windows 托盘菜单打开。侧栏可切换「考勤统计」「加班申请」和「软件更新」。
   - 在 **工作台 → 软件更新** 点击 **检查更新** 查询最新正式版。点击 **更新并重启** 后，叮刻会匹配处理器架构和当前 DWS 版本类型，下载并校验安装包。macOS 会替换应用并重新打开，Windows 会启动安装程序。也可点击 **手动下载** 前往 GitHub 发布页。未连接钉钉时也可以更新。
   - macOS 需要从可写目录运行已安装的应用。Windows 在线更新需要当前应用内置更新公钥且新版提供对应的签名清单。缺少匹配的更新包时可使用手动下载。
   - 在底部 **设置** 管理账号、提醒、皮肤和开机自启。Windows 的「外观」还可开关桌面悬浮胶囊。

**常用快捷键**：
- 考勤统计页刷新：`⌘R`（macOS）/ `Ctrl+R`（Windows）
- 考勤统计页切换上/下个月：`⌘[` / `⌘]`（macOS）
- 退出应用：`⌘Q`（macOS 设置页）

### 3. `dws` CLI 查找与自定义路径

如果希望使用自己本机安装的 `dws` 版本，叮刻会按以下优先级自动探测可执行文件：
1. 环境变量 `DINGTICK_DWS`（兼容 `WORKTERMINAL_DWS`）指定的路径；
2. 本地常见目录与 `PATH`：`~/.local/bin`、`~/.dws/bin`、`~/bin`（macOS 另含 `/opt/homebrew/bin`、`/usr/local/bin`；Windows 另含 `%LOCALAPPDATA%\Microsoft\WinGet\Links` 与 `%LOCALAPPDATA%\dws\bin`）；
3. 应用包内自带的 `dws` / `dws.exe`（首次调用时会自动按 `RuntimeID.txt` 校验并解压至系统用户缓存目录运行，不污染应用签名目录）。

---

## 常见问题

<details>
<summary><strong>1. 提示「找不到钉钉 CLI」怎么办？</strong></summary>

- 若直接从源码编译且未打包内置 `dws`，可参考 [dingtalk-workspace-cli 安装指南](https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli#installation) 安装 `dws` 到系统 `PATH`，或通过 `DINGTICK_DWS` 环境变量指向可执行文件。
- 推荐直接下载 [GitHub Releases](https://github.com/whrun2021/DingTick/releases) 中已内置 `dws` 的安装包/DMG。

</details>

<details>
<summary><strong>2. 提示「组织未授予此考勤接口的访问权限」或「权限不足」？</strong></summary>

- 叮刻通过 `dws` 查询当前组织的 `attendance schedule`、`attendance +check-result` 与 `attendance class` 接口。若所在企业限制了开放平台/工作台考勤权限，需联系企业钉钉管理员为你或对应应用授予考勤只读权限。

</details>

<details>
<summary><strong>3. 提示「钉钉登录已失效」怎么处理？</strong></summary>

- 钉钉会话过期或组织授权变更时会自动检测并弹出提示卡片，点击 **重新连接钉钉** 在浏览器重新完成扫码即可恢复，无需重启应用或丢失本地 30 天统计缓存。

</details>

<details>
<summary><strong>4. macOS 无法开启「登录时启动」或提示需要批准？</strong></summary>

- 请确保先将 `DingTick.app` 移动到 `/Applications`（应用程序）文件夹再从该路径启动；若显示需要批准，请点击设置页按钮前往「系统设置 → 通用 → 登录项」中允许「叮刻」。

</details>

<details>
<summary><strong>5. 统计窗口中部分历史日期提示「未扣休息时段（无当日排班缓存）」？</strong></summary>

- 钉钉历史打卡接口返回实际打卡时间与计划下班时间，但不含班次午休明细；仅当某天运行过叮刻并缓存了当日排班与休息时段时，统计计算才会精确扣除该休息时长。保持叮刻日常运行会自动沉淀最近 30 天的排班与休息缓存。

</details>

---

## 从源码构建与开发

### 仓库结构

```text
DingTick/
├── apps/
│   ├── macos/               # macOS 原生客户端（Swift 6 / SwiftUI / AppKit / DingTickCore）
│   └── windows/             # Windows 客户端（Tauri v2 / React 19 / TypeScript / Rust）
├── spec/
│   └── fixtures/            # 双端共用的排班、打卡、统计与计时器规格测试夹具
├── docs/
│   └── images/              # README 页面预览图片
├── .github/workflows/       # macOS / Windows CI 与 Windows 发布打包
└── LICENSE                  # MIT 开源协议
```

### macOS（Swift 6.2+ · macOS 14.0+）

```bash
# 1. 运行核心逻辑与规格夹具单元测试
cd apps/macos
swift test

# 2. 构建 Release .app 与 .dmg（输出至 dist/macos/）
#    可选传入 --arch arm64|x86_64 以及包含 dws 可执行文件的目录以打包内置 CLI
./Scripts/build-app.sh --dmg
# 示例（打包内置 dws）：
# ./Scripts/build-app.sh --arch arm64 --dmg /path/to/dws-release-dir

# 3. 独立测试多显示器全屏提醒浮层（无需连接钉钉）
./Scripts/demo-overlay.sh --quick --preview
```

> 如需在 Xcode 中调试或签名，可打开 [apps/macos/DingTick.xcodeproj](apps/macos/DingTick.xcodeproj) 或使用 [apps/macos/project.yml](apps/macos/project.yml) 通过 `xcodegen generate` 重新生成工程。

### Windows（Node.js 22+ · Rust stable）

```bash
# 1. 安装前端依赖
cd apps/windows
npm ci

# 2. 启动前端浏览器调试工作台（内置 14 种模拟考勤状态、悬浮胶囊与统计页预览，macOS/Windows 均可运行）
npm run dev
# 访问 http://localhost:1420/ （主面板与胶囊）或 http://localhost:1420/statistics.html （考勤统计）

# 3. 类型检查与构建前端产物
npm run typecheck && npm run build

# 4. 运行 Rust 核心状态机与规格夹具测试
cd src-tauri
cargo test

# 5. 构建 Windows NSIS 安装包（在 Windows 环境下；如需内置 dws.exe，请先放入 apps/windows/src-tauri/resources/）
cd ..
npm run tauri -- build --bundles nsis
```

### 发布新版本

首次启用 Windows 在线更新时，在 `apps/windows` 运行 `npm run tauri -- signer generate -w ~/.tauri/dingtick.key`，设置密码并安全备份密钥。在 GitHub Actions 添加以下仓库配置，后续版本沿用同一密钥对。

| 类型 | 名称 | 内容 |
| --- | --- | --- |
| Variable | `DINGTICK_UPDATER_PUBLIC_KEY` | `dingtick.key.pub` 文件内容 |
| Secret | `TAURI_SIGNING_PRIVATE_KEY` | `dingtick.key` 文件内容 |
| Secret | `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` | 签名密钥密码 |

启用签名后，发布脚本会为两种 Windows 安装包分别生成并上传 `windows-x64-with-dws.json` 和 `windows-x64-without-dws.json`。公私钥均未配置时，Windows 只提供手动下载。macOS 在线更新校验 DMG 的 SHA-256、Developer ID 签名、团队、应用标识、系统公证结果及版本。

在 macOS 上运行 Python 3、最新版 GitHub CLI 和 Xcode。先用 `gh auth login` 登录有仓库发布权限的账号，并在 Xcode 中登录工程签名团队的 Apple Developer 账号。将 macOS 的 Info.plist 与 Xcode 工程版本、Windows 的 Tauri 和包版本更新一致，再提交并推送到 GitHub。

```bash
./scripts/release.py v0.7.1
```

脚本在本机运行 Swift 测试，用 Xcode 自动签名并公证四个 macOS 应用，再将应用封装成 DMG。同时，GitHub Actions 测试并构建两个 Windows x64 安装包。校验六个安装包后，脚本上传 `SHA256SUMS.txt` 并发布 GitHub Release。运行产物和日志在 `dist/release/<版本>/automation/`。

- 加 `--check` 可预检查版本、GitHub 提交和 Xcode 团队。加 `--draft` 可先上传并验证草稿，去掉该选项重跑即可发布。
- 默认从 GitHub 的默认分支构建，并将首次运行取得的 DWS 正式版本固定给两个平台。也可指定 `--ref` 或 `--dws-tag`。
- 中断后，用相同的版本和参数重跑。脚本复用已完成的产物和 CI 运行。若 CI 构建失败，先在 GitHub Actions 重跑失败的任务。

### 跨平台规格一致性

[spec/fixtures/](spec/fixtures/) 中存放了排班、休息时段、混合打卡记录、统计结果、全屏浮层及计时器阶段测试夹具，由 macOS 侧 `SpecFixtureTests.swift` 与 Windows 侧 `spec_fixtures.rs` 共同验证，确保双端在时区处理、弹性计算、状态流转与异常识别上保持一致行为。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
