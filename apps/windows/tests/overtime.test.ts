import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import test from "node:test";
import {
  beginConfirmedSubmit,
  buildDingTalkAppLink,
  buildPrefilledDraft,
  calculateOvertimeDuration,
  FORECAST_PLACEHOLDER_REASON,
  formatOvertimeSummary,
  invalidateSubmission,
  requestSubmissionConfirmation,
  resolveOpenDingTalkUrl,
  serializeOvertimeFormValues,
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
    demoRule.workDay
  );
  assert.equal(selfBlocked.ok, false);

  // Confirm -> invalidate on edit -> must reconfirm
  const confirmed1 = requestSubmissionConfirmation(
    state,
    draft,
    classicSchema,
    forecastOk,
    demoRule.workDay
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
    demoRule.workDay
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
