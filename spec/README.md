# DingTick 跨平台行为契约（Spec）

本目录定义 DingTick macOS 端（Swift 6 / SwiftUI）与 Windows 端（Tauri v2 Rust / React 19）共享的核心考勤逻辑、协议解析规则与脱敏测试夹具。双端核心库均直接读取 `spec/fixtures/` 断言一致行为。

## 1. 既有核心契约

- `spec/fixtures/timer-cases.json`：倒计时、弹性上班、加班计时与已打卡状态机契约。
- `spec/fixtures/overlay-cases.json`：全屏上下班提醒遮罩显示与关闭契约。
- `spec/fixtures/dws/`：`dws` CLI 账号列表、排班、午休时段、打卡记录与考勤统计响应解析契约。

### 1.1 排班缓存与离线提醒

1. 当天排班查询成功后，后台单独查询次日起 7 天的排班。同一账号在同一运行会话和考勤日内最多每小时预取一次。结果按账号和北京时间日期保存，切换账号或跨日后丢弃旧请求的返回值。未来日期不进入工时统计和加班候选。
2. 多日查询只接受能从当前记录、父记录或完整卡点时间确定日期的排班。只保存完整工作班次和明确的休息日。缺日期、班次不完整或查询失败时保留原有缓存。共享样例见 `spec/fixtures/dws/schedule-upcoming.json`。
3. 启动、唤醒或进入提前提醒时段时，如果排班或打卡查询的错误仅为断网或超时，且当天有带同步时间的工作排班，本地没有上下班卡记录即可触发上班提醒。离线提醒不会把打卡标记为已核验。手动关闭后，后台重试不会重复弹出，下一次解锁会重新检查。
4. 收到打卡记录、休息日或新班次后重新判断提醒。已确认的下班卡点保留最后 10 秒倒计时和绿光提醒，参考卡点只触发核对通知。登录失效、权限不足和缺少 CLI 不触发离线上班提醒。

### 1.2 考勤与加班记录

1. 两端均使用本机 SQLite。按账号和北京时间日期更新每日考勤，包括排班、休息、手动调整、打卡、计划下班时间、统计异常和提醒状态。统计按日历可见范围读取，不展示未来排班。仅凭当天保存的单边打卡不能认定缺卡，需在该日结束后再次同步确认。
2. 每周成功查询后写入该周记录。查询失败时保留已有记录。旧版考勤快照只补充数据库中缺少的日期，已入库记录不按 30 天自动清理。数据库暂时不可写时提示用户并单独暂存更新，下次写入或启动时重试。重试成功后清除暂存数据。
3. 本地加班时段按账号、模板和起止时间保留。首次迁移旧提交账本后记录版本，已解除保护的时段不能因重启恢复。调用提交命令前必须先在事务中保存待核实时段。写入失败或账本版本冲突时禁止提交。超时保留时段，明确拒绝后释放，已知实例明确失效后保留只读历史。
4. 「申请记录」按时段起日归月，展示本机提交和已同步的审批时段，同一实例的相同时段只显示一次。已同步的历史不能代替在线核验。数据库不保存加班原因、审批人、完整表单或凭证。
5. 打开加班申请页、切换月份或模板、刷新时，先按账号和月份读取考勤，结合上次成功获取的加班规则计算候选时段。没有规则时使用默认值。预览仅保存规则、模板编号和名称，按所选模板显示有效的本地申请。模板链接、表单结构和预演结果不进入缓存。
6. 加载期间只读展示缓存，不据此判定「未申请」或允许提交。考勤按周更新，保留查询失败周的缓存并标识来源。历史核验完整时以接口结果替换本地标记，包括核验结果为空的情况。缓存读取失败不影响在线加载，旧请求不得覆盖新账号、月份或模板的数据。

## 2. 加班申请自动填充与用户确认提交（方案 A）

### 2.1 产品边界与安全红线

1. **仅自动填充，绝不擅自提交**：自动汇总本月加班候选日期与时间区间，但「加班原因」字段必须始终初始化为空字符串，由用户本人手工填写。
2. **严格二次确认门禁**：仅当全部满足以下条件时，才允许触发 `oa approval create-instance`：
   - 表单 Schema 判定为完整支持（非降级模式）；
   - 「加班原因」去除首尾空白后非空；
   - 所有必填动态控件已完成填写且起止时间合法（`start < end`）；
   - 当前草稿预演明确返回 `forecastSuccess=true` 且未检测到必填自选审批人节点（`targetSelect == true && required == true`）；
   - 用户点击「提交加班申请」并在二次确认弹窗/确认条再次显式点击确认；
   - 当前不处于提交中状态（提交中禁用按钮防重复提交）。
3. **只读预演隔离**：发给只读 `forecast-process` 的请求携带 `dateRange` 与全部 `selectFields`（避免部分模板未标注 `required` 的选项影响条件分支时漏传）；`reasonField` 始终填充内部占位文本（`（预演占位）`），`extraTextFields` 一律省略，严禁将占位文本写入 UI 输入框或正式提交 payload。

### 2.2 `dws` 协议交互契约

| 能力 | 主命令 | 降级 / 兜底 |
| --- | --- | --- |
| 企业加班规则 | `dws --profile <id> attendance +get-complex-overtime-setting --users <userId> --format json` | 接口不可用或无权限时降级默认规则（`startTime=30m`、`roundType=floor`、`stepValue=0.5h`、`overtimeRedressBy=vacation`），UI 标注企业规则、部分回退或默认规则 |
| 部门 ID | `dws --profile <id> contact user get-self --format json`（取 `result[0].orgEmployeeModel.depts[0].deptId`，兼容数组/对象） | 回退 `contact user get --ids <userId> --format json`，再失败标明部门未知，刷新核实后才能提交 |
| 双路模板发现 | `dws --profile <id> attendance +get-approve-template --type overtime --format json` | 返回为空时回退 `dws --profile <id> oa +search-forms --query 加班 --format json`；多模板按 `profile` 持久化记住选择 |
| 表单 Schema | `dws --profile <id> oa approval form-schema --process-code <code> --format json` | 遇 `DDBizSuite`、宜搭表单、必填附件/图片或不支持必填控件时进入降级模式，提供 `submitUrl` 或官方 AppLink |
| 本月已提交防重 | `dws --profile <id> oa approval list-initiated --process-code <code> --start <monthStartISO> --end <extendedEndISO> --cursor 0 --limit 20 --format json` + 对非终止/非拒绝单据调用 `oa approval detail --instance-id <id> --format json` | 核验失败、截断或缺少有效区间时提醒用户勾选确认 |
| 审批流预演 | `dws --profile <id> oa approval forecast-process --process-code <code> --dept-id <deptId> --form-values '<json>' --format json` | 检测 `targetSelect && required` 时提示暂不支持自动选人并引导「在钉钉打开」 |
| 用户确认提交 | `dws --profile <id> oa approval create-instance --process-code <code> --dept-id <deptId> --form-values '<json>' --yes --format json` | 发起前持久化账号、模板、时段和发起时间。有实例编号时同时保存编号。超时、无可靠回执或强退重启后继续保护原时段。空列表、截断及查询失败均不能解除保护 |

`dws v1.0.73` 按发起时间查询，从月初查到月末后 35 天与明天二者中的较早时间，每段不超过 120 天。按 `result.hasMore` 翻页，每段最多 5 页，每页 20 条。按实例去重并复核详情状态，保留 `formValueVOS` 中时间控件的每行区间。本地提交记录超出常规查询范围时，另查发起时间附近的历史。查到对应申请后更新回执，收到明确拒绝或已知实例明确撤销后解除保护。以北京时间起日归月，按分钟判断半开区间重叠，重叠禁止提交，同日分段需显式确认。历史状态为 `verifiedEmpty`、`verifiedWithRecords`、`partial` 或 `unknown`。仅当路由敏感字段（`dateRange` 分钟级起止时间、全部 `selectFields`、部门 ID、审批模板）变更时才失效并重新预演；修改「加班原因」或「额外文本」不触发预演请求。仅对 `forecastSuccess=true` 的结果允许在当前窗口会话内做纯内存复用（SQLite 仍不缓存预演结果），失败结果不缓存。正式提交时仍从快照完整校验并重建全部表单字段。单次区间最多 31 天。

### 2.3 候选筛选与时长计算

- **候选筛选**：工作日开始时间取实际上班卡与下班基准中的较晚者，基准优先用确认卡点，再使用打卡结果的计划下班时间。明确排班休息日按完整打卡时段计算。排班未知时标明暂按工作日计算，法定假日按表单明确选择的类型核算。
  - 结束时间优先使用实际下班卡。今日有上班卡但还没有下班卡时，可以手动选择标有截止时间的暂估候选。缺卡历史和反序打卡不生成候选，仍可手工填写。
  - 选用对应日类型的规则，以分钟精度计算。仅保留达到起算门槛且扣除、取整后时长大于零的候选。考勤统计展示打卡估算，申请页另展示企业规则折算结果。
- **扣除与取整**：
  - 将规则中的 `skipTimeByFrames` 展开到覆盖 `start` 至 `end` 的每一天（跨午夜自动展开相邻日），先合并重叠扣除时段，再与 `[start, end]` 求交集得到 `skippedMinutes`；
  - `effectiveMinutes = max(0, rawMinutes - skippedMinutes)`；
  - 按 `roundType`（`floor` / `ceil` / `round` / `none`）与 `stepValue`（小时步长，如 `0.5`）折算小时数 `roundedHours`。

### 2.4 `--form-values` 序列化与 AppLink 规范

- `--form-values` 必须为扁平 `map[string]string`（所有顶层值均为 JSON 字符串）。
- 经典 OA 表单中 `TableField` 内嵌 `DDDateRangeField` 时，表字段值必须为二次 JSON 序列化字符串，示例：
  ```json
  {"明细":"[[{\"name\":\"[\\\"开始时间\\\",\\\"结束时间\\\"]\",\"value\":\"[\\\"2026-06-10 18:10\\\",\\\"2026-06-10 20:00\\\"]\"}]]","是否法定假日":"否","加班核算方式":"申请调休","加班原因":"完成版本发布"}
  ```
- 选填文本字段留空时从 `--form-values` 中省略。
- 官方 AppLink 模板：`https://applink.dingtalk.com/approval/create?corpId=<corpId>&processCode=<processCode>`，其中 `corpId` 从 `account.id`（`<corpId>:<userId>`）提取。
- Windows 外链打开须在 Rust 端严格校验 scheme 仅允许 `https://` 与 `dingtalk://`。

### 2.5 脱敏夹具清单（`spec/fixtures/overtime/`）

所有夹具均使用合成标识（`corp_demo`、`user_demo`、`PROC-DEMO-*`、`900101`）与合成日期（`2026-06-*`）：

- `rule-enterprise.json`：企业加班规则响应。
- `dept-self.json`：当前用户部门信息响应。
- `templates-empty.json` / `templates-search.json`：双路模板发现主路空响应与回退检索响应。
- `schema-classic.json` / `schema-degraded.json`：经典 OA 加班表单与降级表单 Schema。
- `forecast-ok.json` / `forecast-self-select.json`：审批流预演正常与必填自选审批人响应。
- `list-initiated.json` / `detail-applied.json`：合成的 `processInstanceList` 首页及 `TableField` 明细。
- `list-last.json`、`detail-multiple.json`、`detail-malformed.json` 覆盖末页重复、跨午夜三元组、同日多行及损坏的内层 JSON。
- `duration-cases.json`：起算门槛、晚餐扣除、跨午夜及步长取整跨平台用例集。

## 3. 我的审批（全量只读审批单视图）

工作台侧边栏提供与「加班申请」同级的只读页面「我的审批」（macOS `ApprovalsPanel` / Windows `ApprovalsPanel`），用于统一浏览当前账号的全部 OA 审批单。「加班申请」左侧栏保持纯粹的「候选加班日」列表。

### 3.1 只读命令契约

| 分类 | 命令 | 筛选能力 |
| --- | --- | --- |
| 我发起的 | `dws --profile <id> oa approval list-submitted --limit <n> --page <p> --format json` | `--query`、`--process-instance-status` |
| 待我审批 | `dws --profile <id> oa approval list-pending --limit <n> --page <p> --format json` | `--query` |
| 我已处理 | `dws --profile <id> oa approval list-executed --limit <n> --page <p> --format json` | `--query`、`--process-instance-status` |
| 抄送我的 | `dws --profile <id> oa approval list-cc --limit <n> --page <p> --format json` | `--query`、`--unread-only` |
| 审批详情 | `dws --profile <id> oa approval detail --instance-id <id> --format json` | 按选中实例按需拉取 |

### 3.2 安全与离线边界

1. **严格只读**：页面绝不调用 `approve`、`reject`、`revoke` 或 `create-instance`，仅支持查看详情、复制审批编号/实例编号与在钉钉中打开。
2. **外链校验**：仅允许打开 `https://`（域名须为 `dingtalk.com` 或 `*.dingtalk.com`）与 `dingtalk://` 非空目标链接，其余 scheme 或含控制/空白/引号字符的 URL 一律丢弃。
3. **无敏感持久化**：通用审批表单内容与审批人列表仅保留在当前会话内存中，不写入 SQLite。
4. **离线兜底**：在「我发起的」分类下网络不可用或接口失败时，自动提供只读的「本机保存的加班申请记录」月度回退视图，读取既有 SQLite `overtime_applications` / `overtime_submissions` 记录。
5. **共享夹具（`spec/fixtures/approvals/`）**：`list-submitted.json`、`list-executed.json`、`detail-complete.json`、`detail-refused.json` 覆盖字符串/整数毫秒时间戳、HTML `<br>` 预览转义、非法外链过滤、同实例多任务复合键、表格明细展开、签字/图片摘要及驳回结果解析。
