import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import {
  beginConfirmedSubmit,
  syncDay,
  historyReview,
  draftRule,
  defaultSelectValues,
  manualDraft,
  updateRuleDefaults,
  hasEdits,
  submissionResult,
  parseBeijingDateTime,
  buildDingTalkAppLink,
  buildForecastKey,
  buildPrefilledDraft,
  calculateOvertimeDuration,
  describeRecordSpan,
  FORECAST_PLACEHOLDER_REASON,
  formatElapsedDuration,
  formatOvertimeSummary,
  invalidateSubmission,
  localRecordStatusMeta,
  requestSubmissionConfirmation,
  resolveOpenDingTalkUrl,
  serializeOvertimeFormValues,
  summarizeLocalRecords,
  type SubmissionState,
} from "../src/overtime/logic.ts";
import type {
  OvertimeCandidate,
  OvertimeDurationRule,
  OvertimeForecast,
  OvertimeFormSchema,
  OvertimeRule,
} from "../src/types/overtime.ts";

const fixturesDir = path.resolve(import.meta.dirname, "../../../spec/fixtures/overtime");

const context = {
  accountId: "corp_demo:user_demo",
  corpId: "corp_demo",
  deptId: "900101",
  generation: 1,
  month: "2026-06",
  history: { records: [], state: "verifiedEmpty", historyTruncated: false },
};
const classicSchema: OvertimeFormSchema = {
  processCode: "PROC-DEMO-OT-CLASSIC",
  name: "加班申请单",
  isFullSupport: true,
  degradedReasons: [],
  dateRange: {
    tableLabel: "明细",
    startLabel: "开始时间",
    endLabel: "结束时间",
    format: "yyyy-MM-dd HH:mm",
  },
  selectFields: [
    { id: "s1", label: "是否法定假日", required: true, options: ["否", "是"] },
    { id: "s2", label: "加班核算方式", required: true, options: ["申请调休", "申请加班费"] },
  ],
  reasonField: {
    id: "r1",
    label: "加班原因",
    placeholder: "请填写加班事由",
    required: true,
    isMultiline: true,
  },
  extraTextFields: [
    { id: "t1", label: "多人加班", placeholder: "选填", required: false, isMultiline: false },
  ],
};

const demoRule: OvertimeRule = {
  source: "enterprise",
  workDay: {
    enableAfterOffDuty: true,
    startTime: 30,
    skipTimeByFrames: [
      { startTime: "12:00", endTime: "13:00" },
      { startTime: "20:00", endTime: "20:30" },
    ],
    roundType: "floor",
    stepValue: 0.5,
    overtimeRedressBy: "vacation",
  },
  restDay: {
    enableAfterOffDuty: true,
    startTime: 30,
    skipTimeByFrames: [],
    roundType: "floor",
    stepValue: 0.5,
    overtimeRedressBy: "vacation",
  },
  holiday: {
    enableAfterOffDuty: true,
    startTime: 30,
    skipTimeByFrames: [],
    roundType: "floor",
    stepValue: 0.5,
    overtimeRedressBy: "money",
  },
};

test("shared duration-cases fixture matches TypeScript calculator", () => {
  const raw = JSON.parse(fs.readFileSync(path.join(fixturesDir, "duration-cases.json"), "utf8")) as {
    rule: OvertimeDurationRule;
    cases: {
      name: string;
      start: string;
      end: string;
      meetsThreshold: boolean;
      rawMinutes: number;
      skippedMinutes: number;
      effectiveMinutes: number;
      roundedHours: number;
    }[];
  };

  for (const item of raw.cases) {
    const bd = calculateOvertimeDuration(item.start, item.end, raw.rule);
    assert.ok(bd, item.name);
    assert.equal(bd.meetsThreshold, item.meetsThreshold, item.name);
    assert.equal(bd.rawMinutes, item.rawMinutes, item.name);
    assert.equal(bd.skippedMinutes, item.skippedMinutes, item.name);
    assert.equal(bd.effectiveMinutes, item.effectiveMinutes, item.name);
    assert.ok(Math.abs(bd.roundedHours - item.roundedHours) < 0.001, item.name);
  }
});

test("prefilled draft keeps reason blank, serializes TableField string, and blocks empty reason", () => {
  const bd = calculateOvertimeDuration("2026-06-10 18:05", "2026-06-10 19:45", demoRule.workDay)!;
  const candidate: OvertimeCandidate = {
    day: "2026-06-10",
    startMs: 0,
    endMs: 0,
    startText: "2026-06-10 18:05",
    endText: "2026-06-10 19:45",
    isOvernight: false,
    isLiveOngoing: false,
    breakdown: bd,
    appliedRecord: null,
  };

  const draft = buildPrefilledDraft(candidate, classicSchema, demoRule);
  assert.equal(draft.reason, "");
  assert.equal(draft.selectValues["是否法定假日"], "否");
  assert.equal(draft.selectValues["加班核算方式"], "申请调休");

  // Submission blocks empty reason
  const blocked = serializeOvertimeFormValues(draft, classicSchema, false);
  assert.equal(blocked.ok, false);

  // Forecast uses internal placeholder without polluting draft.reason
  const forecastPayload = serializeOvertimeFormValues(draft, classicSchema, true);
  assert.equal(forecastPayload.ok, true);
  assert.equal(draft.reason, "");
  if (forecastPayload.ok) {
    const parsed = JSON.parse(forecastPayload.json) as Record<string, string>;
    assert.equal(parsed["加班原因"], FORECAST_PLACEHOLDER_REASON);
    assert.equal(parsed["多人加班"], undefined);
    assert.equal(typeof parsed["明细"], "string");
    const table = JSON.parse(parsed["明细"]) as { name: string; value: string }[][];
    assert.equal(table[0][0].name, '["开始时间","结束时间"]');
    assert.equal(table[0][0].value, '["2026-06-10 18:05","2026-06-10 19:45"]');
  }

  // With user reason filled, submit payload passes cleanly
  const filled = { ...draft, reason: "版本发布支持" };
  const submitPayload = serializeOvertimeFormValues(filled, classicSchema, false);
  assert.equal(submitPayload.ok, true);
  if (submitPayload.ok) {
    const parsed = JSON.parse(submitPayload.json) as Record<string, string>;
    assert.equal(parsed["加班原因"], "版本发布支持");
  }
});

test("secondary confirmation state machine enforces confirmation, blocks self-select, and prevents double submit", () => {
  const forecastOk: OvertimeForecast = {
    success: true,
    hasRequiredSelfSelect: false,
    nodes: [
      {
        activityId: "a1",
        name: "直接主管",
        kind: "approval",
        targetSelect: false,
        required: true,
        actors: ["李主管"],
      },
    ],
  };
  const forecastSelfSelect: OvertimeForecast = {
    success: true,
    hasRequiredSelfSelect: true,
    nodes: [
      {
        activityId: "a2",
        name: "自选审批人",
        kind: "approval",
        targetSelect: true,
        required: true,
        actors: [],
      },
    ],
  };

  const draft = {
    day: "2026-06-12",
    startText: "2026-06-12 18:20",
    endText: "2026-06-12 21:10",
    selectValues: { 是否法定假日: "否", 加班核算方式: "申请调休" },
    extraTextValues: {},
    reason: "紧急需求联调",
  };

  let state: SubmissionState = { kind: "idle" };
  // Cannot submit without confirmation
  assert.equal(beginConfirmedSubmit(state).ok, false);

  // Required self-select blocks confirmation
  const selfBlocked = requestSubmissionConfirmation(
    state,
    draft,
    classicSchema,
    forecastSelfSelect,
    demoRule.workDay,
    context
  );
  assert.equal(selfBlocked.ok, false);

  // Confirm -> invalidate on edit -> must reconfirm
  const confirmed1 = requestSubmissionConfirmation(
    state,
    draft,
    classicSchema,
    forecastOk,
    demoRule.workDay,
    context
  );
  assert.equal(confirmed1.ok, true);
  if (confirmed1.ok) state = confirmed1.next;
  state = invalidateSubmission(state);
  assert.equal(state.kind, "idle");
  assert.equal(beginConfirmedSubmit(state).ok, false);

  // Reconfirm -> beginSubmit -> blocks double submit
  const confirmed2 = requestSubmissionConfirmation(
    state,
    draft,
    classicSchema,
    forecastOk,
    demoRule.workDay,
    context
  );
  assert.equal(confirmed2.ok, true);
  if (confirmed2.ok) state = confirmed2.next;
  const began = beginConfirmedSubmit(state);
  assert.equal(began.ok, true);
  if (began.ok) {
    state = began.next;
    assert.equal(state.kind, "submitting");
    assert.ok(!began.confirmation.formValuesJson.includes(FORECAST_PLACEHOLDER_REASON));
  }
  assert.equal(beginConfirmedSubmit(state).ok, false);
});

test("AppLink construction, unsafe submitUrl filtering, and summary formatting", () => {
  const link = buildDingTalkAppLink("corp_demo", "PROC-DEMO-OT-CLASSIC");
  assert.equal(
    link,
    "https://applink.dingtalk.com/approval/create?corpId=corp_demo&processCode=PROC-DEMO-OT-CLASSIC"
  );
  assert.equal(
    resolveOpenDingTalkUrl("corp_demo:user_demo", {
      processCode: "PROC-DEMO-OT-CLASSIC",
      name: "加班",
      source: "oaSearch",
      submitUrl: "javascript:alert(1)",
    }),
    link
  );

  const bd = calculateOvertimeDuration("2026-06-12 18:20", "2026-06-12 21:10", demoRule.workDay)!;
  const summary = formatOvertimeSummary(
    {
      day: "2026-06-12",
      startText: "2026-06-12 18:20",
      endText: "2026-06-12 21:10",
      selectValues: { 是否法定假日: "否", 加班核算方式: "申请调休" },
      extraTextValues: {},
      reason: "",
    },
    classicSchema,
    bd,
    "加班申请单"
  );
  assert.ok(summary.includes("2026-06-12 18:20 至 2026-06-12 21:10"));
  assert.ok(summary.includes("有效 140 分钟（折算 2.0h）"));
  assert.ok(summary.includes("加班原因：（待填写）"));
});

test("skip frames ignore zero-width frames and handle pre-midnight overnight overlap", () => {
  const rule: OvertimeDurationRule = {
    enableAfterOffDuty: true,
    startTime: 30,
    skipTimeByFrames: [
      { startTime: "20:00", endTime: "20:00" },
      { startTime: "23:30", endTime: "00:30" },
    ],
    roundType: "floor",
    stepValue: 0.5,
    overtimeRedressBy: "vacation",
  };
  const bd = calculateOvertimeDuration("2026-06-19 00:10", "2026-06-19 01:30", rule);
  assert.ok(bd);
  assert.equal(bd.rawMinutes, 80);
  assert.equal(bd.skippedMinutes, 20);
  assert.equal(bd.effectiveMinutes, 60);
  assert.ok(Math.abs(bd.roundedHours - 1.0) < 0.001);
});

test("minute boundaries, day synchronization, holiday selection and dirty draft", () => {
  const draft = syncDay({
    day: "old",
    startText: "2026-06-10 22:00:45",
    endText: "2026-06-10 22:00:59",
    selectValues: { 是否法定假日: "是" },
    reason: "",
    extraTextValues: { 多人加班: "合成组" },
  });
  assert.equal(draft.day, "2026-06-10");
  assert.equal(syncDay({ ...draft, startText: "2026-07-01 00:01" }).day, "2026-07-01");
  assert.equal(calculateOvertimeDuration(draft.startText, draft.endText, demoRule.workDay), null);
  assert.equal(draftRule(draft, demoRule), demoRule.holiday);
  assert.ok(hasEdits(draft, { ...draft, extraTextValues: {} }));
  assert.equal(
    calculateOvertimeDuration("2026-06-01 15:00", "2026-06-14 15:00", {
      ...demoRule.workDay,
      skipTimeByFrames: [{ startTime: "16:00", endTime: "17:00" }],
    })?.skippedMinutes,
    780
  );
});

test("snapshot isolation, blocked forecasts, overlap and incomplete history", () => {
  const draft = {
    day: "",
    startText: "2026-06-10 18:20",
    endText: "2026-06-10 21:10",
    selectValues: { 是否法定假日: "否", 加班核算方式: "申请调休" },
    extraTextValues: { 多人加班: "合成组" },
    reason: 'a"b\\c',
  };
  const forecast = { success: true, nodes: [], hasRequiredSelfSelect: false };
  const row = {
    day: "2026-06-10",
    startMs: parseBeijingDateTime(draft.endText),
    endMs: parseBeijingDateTime("2026-06-11 01:00"),
  };
  const history = { state: "partial", historyTruncated: true, records: [row] };
  const check = (f, ctx) =>
    requestSubmissionConfirmation({ kind: "idle" }, draft, classicSchema, f, demoRule.workDay, ctx, 42);
  for (const f of [null, { ...forecast, success: false }, { ...forecast, hasRequiredSelfSelect: true }])
    assert.equal(check(f, context).ok, false);
  const result = check(forecast, { ...context, history });
  assert.ok(result.ok);
  assert.match(historyReview(history, syncDay(draft)).warning, /截断.*未能完整核验.*\n同日/);
  draft.reason = "changed";
  draft.endText = "2026-06-10 21:11";
  assert.equal(check(forecast, { ...context, history }).ok, false);
  assert.equal(result.next.confirmation.draft.reason, 'a"b\\c');
  assert.equal(result.next.confirmation.draftVersion, 42);
  assert.match(result.next.confirmation.summaryText, /合成组/);
  assert.equal(
    serializeOvertimeFormValues({ ...draft, selectValues: { 是否法定假日: "非法" } }, classicSchema, false)
      .ok,
    false
  );
});

test("dirty state compares every field with the selected candidate and clears on revert", () => {
  const initial = {
    day: "2026-06-10",
    startText: "2026-06-10 18:20",
    endText: "2026-06-10 21:10",
    selectValues: { 是否法定假日: "否", 加班核算方式: "申请调休" },
    extraTextValues: {},
    reason: "",
  };
  for (const patch of [
    { startText: "2026-06-10 18:35" },
    { endText: "2026-06-10 21:25" },
    { selectValues: { ...initial.selectValues, 是否法定假日: "是" } },
    { reason: "合成原因" },
    { extraTextValues: { 多人加班: "合成组" } },
  ]) {
    assert.ok(hasEdits({ ...initial, ...patch }, initial));
  }
  const reverted = {
    ...initial,
    extraTextValues: { 多人加班: "" },
    selectValues: { 加班核算方式: "申请调休", 是否法定假日: "否" },
  };
  assert.equal(hasEdits(reverted, initial), false);
});

test("native rejections stay editable and only the explicit uncertain outcome locks retries", async () => {
  for (const message of ["PermissionDenied", "校验失败", "业务拒绝", "正在提交"]) {
    assert.deepEqual(await submissionResult(Promise.reject(message)), { status: "failed", message });
  }
  for (const receipt of [{ status: "pending_verification" }, { status: "submitted", instanceId: "synthetic" }]) {
    assert.deepEqual(await submissionResult(Promise.resolve(receipt)), receipt);
  }
});

test("rule defaults follow the day unless the user chose a compensation option", () => {
  const day = "2026-06-10";
  const extra = { id: "unknown", label: "项目", required: true, options: ["甲", "乙"] };
  const schema = { ...classicSchema, selectFields: [...classicSchema.selectFields, extra] };
  const selectValues = defaultSelectValues(schema, demoRule.workDay);
  assert.equal(selectValues["项目"], undefined);
  const draft = { day, startText: day + " 18:00", endText: day + " 20:00", reason: "模拟", selectValues, extraTextValues: {} };
  assert.equal(serializeOvertimeFormValues(draft, schema, false).ok, false);
  assert.equal(draftRule(draft, demoRule, [day]), demoRule.restDay);
  draft.selectValues["是否法定假日"] = "是";
  const active = draftRule(draft, demoRule, [day]);
  assert.equal(active, demoRule.holiday);
  assert.equal(updateRuleDefaults(draft, schema, active, new Set()).selectValues["加班核算方式"], "申请加班费");
  const kept = updateRuleDefaults(draft, schema, active, new Set(["加班核算方式"]));
  assert.equal(kept.selectValues["加班核算方式"], "申请调休");
  assert.equal(kept.needsReview, true);
});

test("a daily estimate retains actual times and explains ineligible or missing records", () => {
  const day = "2026-06-10";
  const at = (hm: string) => parseBeijingDateTime(day + " " + hm);
  const hint = { day, startMs: at("09:00"), overtimeStartMs: at("18:00"), endMs: at("18:25"), status: "已完成" };
  const short = manualDraft(day, hint, classicSchema, demoRule.workDay);
  assert.equal(short.draft.startText, day + " 18:00");
  assert.equal(short.draft.endText, day + " 18:25");
  assert.match(short.message, /25.*30/);
  const deducted = manualDraft(day, { ...hint, overtimeStartMs: at("20:00"), endMs: at("20:30") }, classicSchema, demoRule.workDay);
  assert.match(deducted.message, /为零/);
  const missing = manualDraft(day, undefined, null, demoRule.workDay);
  assert.match(missing.message, /未取得考勤/);
  assert.equal(missing.draft.startText.trim(), day);
});

test("overlap suppresses the unrelated split-period prompt", () => {
  const day = "2026-06-10";
  const startText = day + " 18:00", endText = day + " 21:00";
  const record = { day, startMs: parseBeijingDateTime(startText)!, endMs: parseBeijingDateTime(endText)!, status: "SUBMITTED", title: null, instanceId: "example" };
  const review = historyReview({ state: "verifiedWithRecords", records: [record], historyTruncated: false },
    { day, startText, endText, reason: "", selectValues: {}, extraTextValues: {} });
  assert.match(review.conflict, /重叠/);
  assert.equal(review.warning, "");
});

test("forecast payload and key only depend on routing-sensitive fields", () => {
  const schema: OvertimeFormSchema = {
    ...classicSchema,
    selectFields: [
      ...classicSchema.selectFields,
      { id: "opt_s1", label: "可选分类", required: false, options: ["甲", "乙"] },
    ],
    extraTextFields: [
      ...classicSchema.extraTextFields,
      { id: "req_t1", label: "必填补充文本", placeholder: null, required: true, isMultiline: false },
    ],
  };
  const draftA = {
    day: "2026-06-10",
    startText: "2026-06-10 18:05:12",
    endText: "2026-06-10 19:45:59",
    selectValues: { 是否法定假日: "否", 加班核算方式: "申请调休", 可选分类: "甲" },
    extraTextValues: { 多人加班: "合成组", 必填补充文本: "补充A" },
    reason: "合成原因A",
  };
  const draftB = {
    ...draftA,
    startText: "2026-06-10 18:05:45",
    endText: "2026-06-10 19:45:01",
    selectValues: { 是否法定假日: "否", 加班核算方式: "申请调休", 可选分类: "甲" },
    extraTextValues: { 多人加班: "另一组", 必填补充文本: "补充B" },
    reason: "合成原因B",
  };

  const payload = serializeOvertimeFormValues(draftA, schema, true);
  assert.equal(payload.ok, true);
  if (payload.ok) {
    const parsed = JSON.parse(payload.json) as Record<string, string>;
    assert.equal(parsed["加班原因"], FORECAST_PLACEHOLDER_REASON);
    assert.equal(parsed["可选分类"], "甲");
    assert.equal(parsed["多人加班"], undefined);
    assert.equal(parsed["必填补充文本"], undefined);
    assert.equal(parsed["是否法定假日"], "否");
    assert.equal(parsed["加班核算方式"], "申请调休");
  }

  const keyA = buildForecastKey("corp_demo:user_demo", "900101", draftA, schema);
  const keyB = buildForecastKey("corp_demo:user_demo", "900101", draftB, schema);
  assert.ok(keyA);
  assert.equal(keyA, keyB);

  assert.notEqual(
    buildForecastKey(
      "corp_demo:user_demo",
      "900101",
      { ...draftB, selectValues: { ...draftB.selectValues, 可选分类: "乙" } },
      schema
    ),
    keyA
  );

  assert.notEqual(
    buildForecastKey("corp_demo:user_demo", "900101", { ...draftB, endText: "2026-06-10 19:46" }, schema),
    keyA
  );
  assert.notEqual(
    buildForecastKey(
      "corp_demo:user_demo",
      "900101",
      { ...draftB, selectValues: { ...draftB.selectValues, 是否法定假日: "是" } },
      schema
    ),
    keyA
  );
  assert.notEqual(buildForecastKey("corp_demo:user_demo", "900102", draftB, schema), keyA);
  assert.notEqual(
    buildForecastKey("corp_demo:user_demo", "900101", draftB, { ...schema, processCode: "PROC-OTHER" }),
    keyA
  );
  assert.notEqual(buildForecastKey("other:user_demo", "900101", draftB, schema), keyA);
  assert.equal(buildForecastKey("corp_demo:user_demo", "-1", draftB, schema), null);
  assert.equal(
    buildForecastKey("corp_demo:user_demo", "900101", draftB, { ...schema, isFullSupport: false }),
    null
  );
});

test("local record status metadata, duration formatting, span description, and summary", () => {
  assert.deepEqual(localRecordStatusMeta("PENDING"), { label: "待核实", tone: "warning", inactive: false });
  assert.deepEqual(localRecordStatusMeta("sending"), { label: "待核实", tone: "warning", inactive: false });
  assert.deepEqual(localRecordStatusMeta("SUBMITTED"), { label: "已提交", tone: "brand", inactive: false });
  assert.deepEqual(localRecordStatusMeta("RUNNING"), { label: "审批中", tone: "brand", inactive: false });
  assert.deepEqual(localRecordStatusMeta("new"), { label: "审批中", tone: "brand", inactive: false });
  assert.deepEqual(localRecordStatusMeta("COMPLETED"), { label: "已通过", tone: "success", inactive: false });
  assert.deepEqual(localRecordStatusMeta("INACTIVE"), { label: "已失效", tone: "muted", inactive: true });
  assert.deepEqual(localRecordStatusMeta("OTHER"), { label: "已申请", tone: "brand", inactive: false });

  assert.equal(formatElapsedDuration(0), "");
  assert.equal(formatElapsedDuration(45), "45m");
  assert.equal(formatElapsedDuration(60), "1h");
  assert.equal(formatElapsedDuration(90), "1h 30m");
  assert.equal(formatElapsedDuration(120), "2h");
  assert.equal(formatElapsedDuration(135), "2h 15m");

  const sameDay = describeRecordSpan(
    parseBeijingDateTime("2026-12-22 18:30")!,
    parseBeijingDateTime("2026-12-22 20:30")!
  );
  assert.deepEqual(sameDay, {
    startDay: "2026-12-22",
    timeRange: "18:30–20:30",
    isNextDay: false,
    elapsedMinutes: 120,
    elapsedLabel: "2h",
  });

  const overnight = describeRecordSpan(
    parseBeijingDateTime("2026-12-22 22:00")!,
    parseBeijingDateTime("2026-12-23 01:30")!
  );
  assert.deepEqual(overnight, {
    startDay: "2026-12-22",
    timeRange: "22:00–01:30",
    isNextDay: true,
    elapsedMinutes: 210,
    elapsedLabel: "3h 30m",
  });

  const multiDay = describeRecordSpan(
    parseBeijingDateTime("2026-12-22 18:30")!,
    parseBeijingDateTime("2026-12-24 09:00")!
  );
  assert.deepEqual(multiDay, {
    startDay: "2026-12-22",
    timeRange: "18:30–12-24 09:00",
    isNextDay: false,
    elapsedMinutes: 2310,
    elapsedLabel: "38h 30m",
  });

  const summary = summarizeLocalRecords([
    {
      day: "2026-12-22",
      startMs: parseBeijingDateTime("2026-12-22 18:30")!,
      endMs: parseBeijingDateTime("2026-12-22 20:00")!,
      instanceId: "inst-1",
      status: "COMPLETED",
      title: null,
    },
    {
      day: "2026-12-21",
      startMs: parseBeijingDateTime("2026-12-21 19:00")!,
      endMs: parseBeijingDateTime("2026-12-21 20:00")!,
      instanceId: "inst-2",
      status: "INACTIVE",
      title: null,
    },
    {
      day: "2026-12-20",
      startMs: parseBeijingDateTime("2026-12-20 18:30")!,
      endMs: parseBeijingDateTime("2026-12-20 19:15")!,
      instanceId: "inst-3",
      status: "RUNNING",
      title: null,
    },
  ]);
  assert.deepEqual(summary, {
    totalCount: 3,
    activeCount: 2,
    inactiveCount: 1,
    activeMinutes: 135,
    activeDurationLabel: "2h 15m",
  });
});
