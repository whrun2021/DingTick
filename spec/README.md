# DingTick 跨平台行为契约（Spec）

本目录定义 DingTick macOS 端（Swift 6 / SwiftUI）与 Windows 端（Tauri v2 Rust / React 19）共享的核心考勤逻辑、协议解析规则与脱敏测试夹具。双端核心库均直接读取 `spec/fixtures/` 断言一致行为。

## 1. 既有核心契约

- `spec/fixtures/timer-cases.json`：倒计时、弹性上班、加班计时与已打卡状态机契约。
- `spec/fixtures/overlay-cases.json`：全屏上下班提醒遮罩显示与关闭契约。
- `spec/fixtures/dws/`：`dws` CLI 账号列表、排班、午休时段、打卡记录与考勤统计响应解析契约。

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
3. **只读预演隔离**：若用户尚未填写「加班原因」，仅可在发送给只读 `forecast-process` 的临时请求中填充内部占位文本（`（预演占位）`），严禁写入 UI 输入框或正式提交 payload。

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

`dws v1.0.73` 按发起时间查询，从月初查到月末后 35 天与明天二者中的较早时间，每段不超过 120 天。按 `result.hasMore` 翻页，每段最多 5 页，每页 20 条。按实例去重并复核详情状态，保留 `formValueVOS` 中时间控件的每行区间。本地提交记录超出常规查询范围时，另查发起时间附近的历史。查到对应申请后更新回执，收到明确拒绝或已知实例明确撤销后解除保护。以北京时间起日归月，按分钟判断半开区间重叠，重叠禁止提交，同日分段需显式确认。历史状态为 `verifiedEmpty`、`verifiedWithRecords`、`partial` 或 `unknown`。编辑后必须重新预演，正式提交时从快照重建并校验表单。单次区间最多 31 天。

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
