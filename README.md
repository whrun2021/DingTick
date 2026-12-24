<div align="center">
  <img src="apps/windows/src-tauri/icons/128x128@2x.png" width="88" height="88" alt="叮刻 DingTick 图标" />
  <h1>叮刻 (DingTick)</h1>
  <p><strong>原生轻量级的跨平台钉钉考勤倒计时、全屏防漏打卡提醒、统一工作台与只读审批助手</strong></p>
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

**叮刻 (DingTick)** 通过钉钉官方开源 CLI [`dingtalk-workspace-cli (dws)`](https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli) 自动同步你的个人钉钉排班、班次午休时段与实时打卡记录，提供清晰的桌面考勤面板、支持离线排班兜底的多显示器全屏防漏打卡提醒，并在一体化工作台中集成 **考勤统计**、**加班申请**（自动填充与严格确认提交）、**我的审批**（全量只读审批视图）与 **设置**（账号切换、周首日、缓存管理与在线更新），助你精准把握上下班节点、告别忘记打卡。

---

## 核心功能

### 1. 实时考勤倒计时与工作日时间轴
- **全状态考勤感知**：统一按北京时间（`Asia/Shanghai`）实时计算，完整覆盖 **12 种考勤状态**——`未连接钉钉`、`待同步`、`休息`、`距上班`、`上班到点`、`已过上班卡点`（30 分钟弹性窗内）、`已超过弹性时段`、`距下班`（区分钉钉确认 / 手动确认 / 暂估参考）、`待核对`、`下班到点`、`加班中` 与 `已打卡`。
- **横向工作日时间轴**：主卡片内置横向进度条，直观展示今日进度百分比、午休时段、当前时刻竖标以及超点后的加班延伸段。
- **弹性打卡与手动卡点**：当钉钉排班尚未返回调整后的下班时间（`changedCheckTime`）时，自动以「暂估」方式提示（`≈ HH:mm:ss`）；点击「预设下班」或「确认今日卡点」可内联修改：
  - 支持 `18:30`、`1830`、空格或中文冒号等宽松时间格式输入；
  - 提供 `−5` / `+5` 分钟快捷微调；
  - 在 30 分钟弹性上班窗内打卡时，支持一键「按打卡推算」顺延今日下班卡点，也可随时「恢复」。
- **精简主面板与自启引导**：顶栏提供 **刷新**、**工作台** 与 **皮肤快切** 菜单（默认 / 圣诞限定 / 春节限定），底栏提供 **退出叮刻**；未开启登录时自动启动时，主面板直接显示「未开启登录时启动」提醒横幅并支持一键开启（设置入口统一收纳至 **工作台 → 设置**）。

### 2. 多显示器全屏防漏打卡提醒浮层
- **断网时仍可按本地排班提醒**：联网同步时，叮刻会在后台预取未来 7 天的排班。断网或连接超时时，只要当前账号已缓存当天的工作排班，就能继续收到上班提醒、已确认的下班倒计时和参考下班时间的核对通知。
- **原生顶层穿透渲染**：macOS 基于 AppKit `.screenSaver` 透明窗口、Windows 基于 Win32 `UpdateLayeredWindow` 分层窗口绘制，**全鼠标穿透、不抢占键盘焦点与输入法**、自动覆盖所有外接显示器，并遵守系统「减弱动态效果」辅助功能设置。
- **上班未打卡红光预警**：开机、屏幕解锁或进入设定提前量（支持 `上班准点` 及提前 `5 / 15 / 30 / 60 / 120 / 180 分钟`，默认提前 1 小时）时若仍未打上班卡，屏幕四周亮起红色呼吸光晕并顶部提示「请打上班卡」。在线提醒期间每 15 秒轮询打卡状态（断网时遵守退避节奏），打卡后自动消失，也可在主面板中手动关闭。
- **下班 10 秒倒计时圆环与绿光提醒**：确认卡点进入最后 10 秒时，屏幕中央弹出圆形倒计时表盘（最后 3 秒高亮提示）；到点切换为翡翠绿全屏呼吸光晕与「请打下班卡」提示胶囊，可在面板点击「停止绿色提醒」停止。
- **系统通知与休眠/锁屏感知**：暂估参考下班点到点时发送系统核对通知；锁屏或系统休眠时自动隐藏浮层，唤醒或解锁后立即重新同步最新状态。设置页提供独立的「预览上班提醒」与「预览下班提醒」（下班预览含 3 秒倒计时），可随时安全试看效果。

### 3. 统一工作台与考勤统计
- **侧栏一体化工作台**：左侧常驻当前组织与账号卡片（点击可直达设置），整合 **考勤统计**、**加班申请**、**我的审批** 与底部 **设置**（内嵌版本与更新）四个模块，macOS 采用原生毛玻璃材质，Windows 采用深色玻璃界面并支持窗口自适应缩放。
- **多维工时汇总**：顶部三联卡片展示 `本周工时` / `所选周工时`、`本月工时`（含完整打卡天数与日均工时）及 `本月打卡加班估算`（Windows 显示 `本月加班估算`；工作日按确认卡点或计划下班时间计算，已知休息日按完整打卡时段计算）。
- **月历视图与可配置周首日**：支持在 **工作台 → 设置** 切换 **周首日**（`周一至周日` 或 `周日至周六`），同步影响月历排布与周工时统计区间；直观标识「完整」（绿色）、「在岗」（靛蓝）与「异常」（橙色）状态，支持跨月切换与一键回到「今天」。
- **单日精准明细与缺卡异常**：精确到秒显示上班、下班打卡时间与工作/加班时长；自动扣除已知班次休息时段（无当日排班缓存的历史日期会明确标注），跨午夜下班打卡自动显示「次日」标签；自动汇总当月 `迟到`、`早退`、`缺上班卡`、`缺下班卡`、`全天缺卡`、`旷工` 与 `时间异常`，点击条目即可定位到对应日期。
- **本地无限期记录与优先同步**：打开考勤统计时先显示**本地考勤记录**，再优先同步选中周，最多并行查询 3 周。联网时切换到过去的月份，可以补存该月打卡、计划下班时间和异常信息；已入库记录不会在 30 天后自动删除。历史单边打卡若未经次日后复核会标记为 `待确认`，不会过早判定缺卡。

### 4. 加班申请（自动填充与确认提交）
- **先显缓存、同步后再编辑**：打开加班申请、切换月份或刷新时，叮刻会**先显示本地缓存**。候选时段按已保存的打卡和上次同步的规则估算，首次使用时采用默认规则。同步期间可只读查看候选日期、申请时段和模板名称；接口返回后更新列表，查询失败的周保留缓存标记，表单编辑和提交仍需等本次加载结束。
- **纯净「候选加班日」视图与规则核算**：左侧栏专注展示本月「候选加班日」；自动查询企业加班规则（无权限或不可用时回退默认规则并明确标注来源），按起算门槛、晚餐/休息扣除时段（支持跨午夜展开）与步长取整规则核算，支持选择今日进行中的暂估时段、`±15` 分钟快捷微调或手动填写最长 31 天的任意区间。（离线查看本机保存的加班申请记录请前往 **工作台 → 我的审批 → 我发起的**。）
- **双路模板发现与降级兜底**：优先调用 `attendance +get-approve-template` 发现加班审批模板，为空时自动回退 `oa +search-forms --query 加班`，并按账号记住上次选择的模板。动态渲染经典 OA 表单的假日/核算方式下拉项与附加文本字段；遇宜搭表单、必填附件或不支持的必填控件时自动进入降级模式，提供一键 **复制摘要** 与 **在钉钉打开**（官方 AppLink）。
- **历史核验与防重复保护**：拉取本月已发起申请及明细并维护本地 SQLite 防重提交账本，标明 `未申请`、`已申请`、`已提交` 与 `核验未知` 状态；区间重叠时硬拦截提交，同日分段申请需显式勾选确认，超时或中断后持续保护原时段避免重复提单。
- **只读预演与严格确认门禁**：编辑路由敏感字段后自动调用只读 `forecast-process` 预览审批人与抄送节点（支持中文输入法组合态保护，避免预演打断输入），检测必填自选审批人时引导至钉钉完成。**「加班原因」始终留空由本人填写**；正式调用 `oa approval create-instance` 前须在二次确认窗口核对完整快照并显式确认。

### 5. 我的审批（全量只读审批单视图）
- **四大分类全量浏览**：提供 **我发起的**、**待我审批**、**我已处理** 与 **抄送我的** 四个分类，支持关键词防抖搜索（标题、发起人或关键词）、状态筛选（`全部状态` / `审批中` / `已完成` / `已撤销`，用于「我发起的」与「我已处理」）、`仅看未读` 筛选（「抄送我的」）以及每页 20 条分页加载。
- **完整表单与审批记录**：右侧详情面板展示审批状态、发起人/部门/起止时间/审批编号/实例编号、分组展开的表单字段（含表格明细、签名/图片/附件摘要）、操作时间线（含抄送人数与备注）及当前待处理任务数；支持一键 **复制单号**、**刷新详情** 与 **在钉钉中打开**。
- **严格只读与安全外链**：页面绝不调用同意、拒绝、撤销或发起审批命令；外链严格校验仅允许 `https://`（域名限于 `dingtalk.com` / `*.dingtalk.com`）与合法 `dingtalk://` 目标。通用审批表单正文与审批人仅保留在当前会话内存中，不写入 SQLite。
- **离线回退查看加班记录**：在「我发起的」分类下断网或接口失败时，自动呈现只读的 **本机保存的加班申请记录** 月度视图（读取本地 SQLite `overtime_applications` / `overtime_submissions`），可按月切换并复制实例编号。

### 6. 设置、数据缓存与在线更新
- **开机自启与账号组织管理**：顶部醒目展示登录自启状态横幅；**账号与组织** 卡片打开时自动发现本机已授权钉钉账号，支持多组织一键切换、登录失效后原地 **重新验证** 或扫码添加新账号。
- **考勤提醒与主题外观**：配置 **周首日**（周一 / 周日）、**上班打卡提醒** 提前量、**预览上班/下班提醒**、通知权限（macOS），以及三套主题皮肤与 **显示桌面悬浮计时胶囊**（Windows）。
- **分类数据与缓存管理**：**数据与缓存** 卡片展示本机已缓存的考勤统计天数与加班审批记录条数，支持带确认地分别 **清除统计缓存** 与 **清除加班缓存**；清理时严格保护今日考勤、未来 7 天排班缓存、其他账号数据与加班防重提交账本。
- **内嵌版本与更新（在线更新）**：在 **工作台 → 设置 → 版本与更新** 展示当前版本号、处理器架构与 DWS 内置状态，随时手动检查 GitHub Releases 最新正式版（**未连接钉钉时同样可用**）。点击 **更新并重启** 后自动匹配系统架构与 `with-dws` / `without-dws` 版本：macOS 依次校验 DMG SHA-256、Developer ID 签名、团队、应用标识、公证状态及版本并原子替换重启（启动失败自动回滚）；Windows 通过 Tauri Updater 校验签名清单（`windows-x64-*.json`）后拉起安装程序。同时始终保留 **发布页** 手动下载入口。

### 7. 三套主题皮肤
- 内置 **默认（原生静谧玻璃）**、**圣诞限定（飘雪圣诞树 · 礼物铃铛）** 与 **春节限定（大红喜庆 · 烟花鞭炮）** 三套皮肤（macOS 默认皮肤自动跟随系统浅色/深色模式）。
- 可在主面板右上角一键切换，或在 **工作台 → 设置 → 主题外观** 直观预览选择。

### 8. 自适应低扰轮询与本地隐私
- **分时段动态同步**：上下班关键窗口期（上班前后 30/45 分钟每 5 分钟、下班前后 20/15 分钟每 2 分钟）保持高频感知；其余工作时段每 15–30 分钟同步；在线全屏提醒期间每 15 秒仅刷打卡结果；休息日或打完下班卡（且非暂估卡点）后停止高频后台轮询。断网或超时采用 `30s → 60s → 120s → 240s → 300s` 指数退避重试。
- **本机 SQLite 隐私边界**：叮刻通过本机钉钉官方 CLI `dws` 同步数据，按账号将考勤快照和加班申请元数据存入**本机 SQLite 数据库**（启用 WAL 模式）。升级时自动导入旧考勤缓存和提交记录，保留原文件。数据库**不保存**加班原因、审批人、完整表单、凭证或通用审批详情。
- macOS 数据库路径：`~/Library/Application Support/com.dingtick.macos/records.sqlite3`；Windows 数据库路径：`%LOCALAPPDATA%\com.dingtick.windows\records.sqlite3`。数据库未单独加密，包含个人打卡时间与审批编号，请勿公开分享。

---

## 页面预览

> macOS 与 Windows 版本在核心交互、主题皮肤、全屏提醒效果与统一工作台页面上保持一致体验。以下高分界面预览展示了当前版本各主要视图与状态：

### 主考勤面板与主题皮肤

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/images/panel-default.png" alt="默认皮肤主面板" width="260" /><br />
      <sub><strong>默认 · 原生静谧玻璃</strong><br />顶栏刷新 / 工作台 / 皮肤快切，倒计时主卡片、时间轴、上下班打卡与考勤详情</sub>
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

### 统一工作台 · 考勤统计

<p align="center">
  <img src="docs/images/statistics.png" alt="统一工作台中的考勤统计视图" width="840" /><br />
  <sub><strong>统一工作台（考勤统计）</strong>：左侧常驻当前组织/账号与四大导航（考勤统计 / 加班申请 / 我的审批 / 设置）；主区展示周/月工时与加班估算、同步与缓存状态、可配置周首日月历、单日精确明细及缺卡异常快速定位</sub>
</p>

### 统一工作台 · 加班申请

<p align="center">
  <img src="docs/images/overtime.png" alt="统一工作台中的加班申请视图" width="840" /><br />
  <sub><strong>统一工作台（加班申请）</strong>：左侧纯净「候选加班日」列表；中部动态渲染模板选项、±15 分钟时段微调与本人必填的加班原因；右侧展示折算明细、只读审批流预演与企业规则说明</sub>
</p>

### 统一工作台 · 我的审批（只读）

<p align="center">
  <img src="docs/images/approvals.png" alt="统一工作台中的我的审批只读视图" width="840" /><br />
  <sub><strong>统一工作台（我的审批）</strong>：覆盖「我发起的 / 待我审批 / 我已处理 / 抄送我的」四大分类，支持搜索与状态/未读筛选、表单表格展开、审批操作时间线、复制单号及在钉钉中安全打开</sub>
</p>

### 统一工作台 · 设置（含缓存管理与在线更新）

<p align="center">
  <img src="docs/images/settings.png" alt="统一工作台中的设置视图" width="840" /><br />
  <sub><strong>统一工作台（设置）</strong>：顶部开机自启状态横幅；双栏整合多账号自动发现与切换、周首日与上班提醒提前量、浮层预览、三套皮肤与悬浮胶囊开关、分类数据与缓存清理，以及内嵌的版本与更新卡片</sub>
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

### 账号连接引导与手动卡点编辑

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-onboarding.png" alt="连接钉钉账号引导页" width="270" /><br />
      <sub><strong>首次连接引导与自启提醒</strong><br />支持浏览器扫码授权或复用本机已登录账号，未开启开机自启时直接展示引导横幅</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-manual-end.png" alt="手动确认下班卡点编辑器" width="270" /><br />
      <sub><strong>手动下班卡点 &amp; 弹性推算</strong><br />支持直接输入、±5 分钟步进微调、保存/取消与一键按上班打卡推算</sub>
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
| **常驻入口** | 顶部菜单栏图标 + 实时计时文字（自定义线性状态图标与等宽计时融合绘制） | 系统托盘菜单 + 可拖拽桌面悬浮迷你计时胶囊（自动记忆坐标） |
| **工作台** | 原生毛玻璃一体化窗口（考勤统计 / 加班申请 / 我的审批 / 设置，含缓存管理与在线更新） | 深色玻璃自适应缩放窗口（考勤统计 / 加班申请 / 我的审批 / 设置，含缓存管理与在线更新） |
| **主题质感** | 原生毛玻璃（`.regularMaterial`），默认皮肤自动跟随系统浅/深色 | 半透明圆角悬浮面板 + Canvas 动态节日特效 |
| **全屏提醒** | AppKit `.screenSaver` 层级多屏透明 `NSWindow` | Win32 `UpdateLayeredWindow` 多屏分层顶层窗口 |
| **在线更新** | DMG SHA-256 + Developer ID / 团队 / 公证校验，原子替换并重启 | Tauri Updater 签名清单（`windows-x64-*.json`）校验并启动安装 |
| **开机自启** | `SMAppService.mainApp` 系统登录项 | `tauri-plugin-autostart` 开机自动启动（静默驻留） |
| **系统通知** | `UNUserNotificationCenter` | `tauri-plugin-notification` |
| **分发格式** | 已签名公证 DMG（`arm64` / `x86_64`，`with-dws` &amp; `without-dws`） | x64 NSIS 安装包（`with-dws` &amp; `without-dws`）与签名更新清单（`.json`） |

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
   - 如果你此前已经在终端中通过 `dws auth login` 登录过，可直接点击 **使用已登录账号** 跳过扫码直接绑定；后续也可在 **工作台 → 设置 → 账号与组织** 切换多组织账号或在登录失效后点击 **重新验证**。
3. **日常考勤查看与手动微调**
   - 连接后主面板自动同步今日班次、午休时段及上下班打卡记录，并在菜单栏 / 悬浮胶囊实时跳秒显示。
   - 若今日显示「暂估」（尚未拿到钉钉确认的弹性下班卡点），可点击 **预设下班** 或 **确认今日卡点** 输入目标下班时间，或直接点 **按打卡推算** 一键顺延。
   - 遇到正在闪屏提醒时，可点击面板顶部的 **关闭红色预警** 或 **停止绿色提醒** 提前结束当前浮层。
4. **使用工作台与设置**
   - 点击面板顶栏 **工作台**（或从 Windows 托盘菜单打开），侧栏可切换 **考勤统计**、**加班申请**、**我的审批** 与底部 **设置**。
   - 在 **工作台 → 加班申请** 选择左侧「候选加班日」（或手动调整起止时间与 `±15` 分钟微调），核对核算选项并由本人填写 **加班原因**；待右侧 **审批流预览** 通过后点击 **提交加班申请** 并在二次确认中提交。若模板进入降级模式或包含必填自选审批人，可点击 **复制加班摘要** 并点击 **在钉钉打开**。
   - 在 **工作台 → 我的审批** 可只读查阅「我发起的 / 待我审批 / 我已处理 / 抄送我的」审批单及详情时间线；断网时可在「我发起的」下按月浏览本机保存的加班申请记录。
   - 在 **工作台 → 设置** 管理登录自启、多账号切换、周首日（周一 / 周日）、上班提醒提前量、浮层预览、皮肤外观（Windows 含桌面悬浮胶囊开关）以及 **数据与缓存**（分别清理统计缓存或加班缓存，不会删除防重账本与当日/未来排班）。
   - 在 **工作台 → 设置 → 版本与更新** 点击 **检查更新** 查询最新正式版。点击 **更新并重启** 后自动匹配架构与 DWS 版本下载校验并重启，也可点击 **发布页** 手动下载（未连接钉钉时同样可用）。
   - macOS 需要从可写目录运行已安装的应用。Windows 在线更新需要当前应用内置更新公钥且新版提供对应的签名清单。缺少匹配的更新包时可使用手动下载。

**常用快捷键**：
- 考勤统计页刷新：`⌘R`（macOS）/ `Ctrl+R`（Windows）
- 考勤统计页切换上/下个月：`⌘[` / `⌘]`（macOS）
- 加班申请确认弹窗取消：`Esc`
- 退出应用：`⌘Q`（macOS）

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

- 考勤面板与统计通过 `dws` 查询 `attendance schedule`、`attendance +check-result` 与 `attendance class`；加班申请另会调用 `attendance +get-complex-overtime-setting`、`attendance +get-approve-template`、`contact user get-self` / `contact user get`、`oa +search-forms` 及 `oa approval` 子命令；**我的审批** 会只读调用 `oa approval list-submitted`、`list-pending`、`list-executed`、`list-cc` 与 `detail`。若所在企业限制了开放平台/工作台相关权限，需联系企业钉钉管理员授予对应只读或发起审批权限；加班申请也可直接使用 **复制加班摘要** + **在钉钉打开** 兜底。

</details>

<details>
<summary><strong>3. 提示「钉钉登录已失效」怎么处理？</strong></summary>

- 钉钉会话过期或组织授权变更时会自动检测并弹出提示卡片，点击 **重新连接钉钉** 在浏览器重新完成扫码即可自动恢复（也可在 **工作台 → 设置 → 账号与组织** 中点击当前账号的 **重新验证**）。重新登录同一账号会保留本地考勤和加班记录。

</details>

<details>
<summary><strong>4. macOS 无法开启「登录时启动」或提示需要批准？</strong></summary>

- 请确保先将 `DingTick.app` 移动到 `/Applications`（应用程序）文件夹再从该路径启动；若显示需要批准，请点击设置页按钮前往「系统设置 → 通用 → 登录项」中允许「叮刻」。

</details>

<details>
<summary><strong>5. 统计窗口中部分历史日期提示「未扣休息时段（无当日排班缓存）」？</strong></summary>

- 钉钉历史打卡接口返回实际打卡时间与计划下班时间，但不含班次午休明细。只有叮刻已同步并保存当日排班与休息时段时，统计才会精确扣除该休息时长。

</details>

<details>
<summary><strong>6. 应用内「版本与更新」无法直接自动安装怎么办？</strong></summary>

- **macOS**：请确保叮刻位于可写的「应用程序」（`/Applications`）等目录运行（避免在只读 DMG 或系统 App Translocation 临时路径中直接打开）。
- **Windows**：在线更新需要当前安装的版本已内置更新公钥，且目标 Release 上传了对应的 `windows-x64-*.json` 签名清单。
- 若网络受限、版本未启用签名或找不到匹配的架构/`dws` 安装包，可随时点击 **发布页** 前往 GitHub Releases 页面手动下载更新。

</details>

<details>
<summary><strong>7. 断网时，提醒和打卡状态以什么为准？</strong></summary>

- 叮刻按当前账号和北京时间读取当天排班。开机、解锁或跨天后都能使用已缓存的排班。当天休息、排班不完整或本地没有当天排班时，叮刻不会套用其他日期的班次。
- 如果断网后已用手机打卡，电脑可能还没收到新记录。可以手动关闭提醒。联网后叮刻会自动核对，点击「立即同步」或「刷新」也可以马上核对。
- 已确认的下班时间沿用倒计时和绿光提醒。只有参考下班时间时，叮刻会发送系统通知，请确保已授权通知。临时调班请以钉钉最新排班为准。

</details>

---

## 从源码构建与开发

### 仓库结构

```text
DingTick/
├── apps/
│   ├── macos/               # macOS 原生客户端（Swift 6 / SwiftUI / AppKit / DingTickCore）
│   └── windows/             # Windows 客户端（Tauri v2 / React 19 / TypeScript / Rust）
├── scripts/
│   └── release.py           # 双端发布自动化脚本（macOS 签名公证 + Windows CI 校验发布）
├── spec/
│   ├── README.md            # 跨平台行为契约说明（含加班申请与我的审批安全边界）
│   └── fixtures/            # 双端共用的排班、打卡、统计、计时器与审批脱敏夹具
│       ├── dws/             # 含未来 7 天排班预取样例 schedule-upcoming.json
│       ├── overtime/        # 加班规则、模板、Schema、预演、历史与回执夹具
│       └── approvals/       # 我的审批列表与详情解析夹具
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

> 如需在 Xcode 中调试或签名，可打开 [apps/macos/DingTick.xcodeproj](apps/macos/DingTick.xcodeproj) 或使用 [apps/macos/project.yml](apps/macos/project.yml) 通过 `xcodegen generate` 重新生成工程（注意核对 `DingTickCoreTests` 目录同步设置）。

### Windows（Node.js 22+ · Rust stable）

```bash
# 1. 安装前端依赖
cd apps/windows
npm ci

# 2. 启动前端浏览器调试工作台（内置 14 种模拟考勤状态、悬浮胶囊与工作台预览，macOS/Windows 均可运行）
npm run dev
# 访问 http://localhost:1420/ （主面板与胶囊）或 http://localhost:1420/statistics.html （统一工作台）

# 3. 类型检查、前端单元测试与构建产物
npm run typecheck && npm test && npm run build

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
./scripts/release.py v0.9.0
```

脚本在本机运行 Swift 测试，用 Xcode 自动签名并公证四个 macOS 应用，再将应用封装成 DMG。同时，GitHub Actions 测试并构建两个 Windows x64 安装包。校验六个安装包后，脚本上传 `SHA256SUMS.txt` 并发布 GitHub Release。运行产物和日志在 `dist/release/<版本>/automation/`。

- 加 `--check` 可预检查版本、GitHub 提交和 Xcode 团队。加 `--draft` 可先上传并验证草稿，去掉该选项重跑即可发布。
- 默认从 GitHub 的默认分支构建，并将首次运行取得的 DWS 正式版本固定给两个平台。也可指定 `--ref` 或 `--dws-tag`。
- 中断后，用相同的版本和参数重跑。脚本复用已完成的产物和 CI 运行。若 CI 构建失败，先在 GitHub Actions 重跑失败的任务。

### 跨平台规格一致性

[spec/fixtures/](spec/fixtures/) 中存放了排班（含 `dws/schedule-upcoming.json`）、休息时段、混合打卡记录、统计结果、全屏浮层、计时器阶段、[加班审批](spec/fixtures/overtime/)（规则、模板、Schema、预演、历史与创建回执）以及 [我的审批](spec/fixtures/approvals/)（列表、详情、驳回、HTML 预览与外链校验）脱敏测试夹具，详见 [spec/README.md](spec/README.md)。由 macOS 侧 `SpecFixtureTests.swift` / `OvertimeTests.swift` / `ApprovalTests.swift` 与 Windows 侧 `spec_fixtures.rs` / `overtime_tests.rs` / `approvals_tests.rs` / `overtime.test.ts` / `approvals.test.ts` 共同验证，确保双端在时区处理、弹性计算、状态流转、异常识别、加班审批防重与只读审批安全边界上保持一致行为。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
