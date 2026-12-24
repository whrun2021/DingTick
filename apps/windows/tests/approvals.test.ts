import assert from "node:assert/strict";
import test from "node:test";
import {
  approvalStatusMeta,
  dedupeSummaries,
  formatApprovalTimestamp,
  operationActionMeta,
} from "../src/approvals/logic.ts";
import { parseBeijingDateTime } from "../src/overtime/logic.ts";
import type { ApprovalSummary } from "../src/types/approvals.ts";

test("approvalStatusMeta maps terminal and active approval states", () => {
  assert.deepEqual(approvalStatusMeta("COMPLETED", "refuse"), { label: "已拒绝", tone: "danger" });
  assert.deepEqual(approvalStatusMeta("COMPLETED", "agree"), { label: "已通过", tone: "success" });
  assert.deepEqual(approvalStatusMeta("COMPLETED", null), { label: "已通过", tone: "success" });
  assert.deepEqual(approvalStatusMeta("TERMINATED"), { label: "已撤销", tone: "muted" });
  assert.deepEqual(approvalStatusMeta("RUNNING"), { label: "审批中", tone: "brand" });
  assert.deepEqual(approvalStatusMeta("NEW"), { label: "待处理", tone: "warning" });
});

test("operationActionMeta and formatApprovalTimestamp match Beijing UTC+8", () => {
  assert.deepEqual(operationActionMeta("START_PROCESS_INSTANCE", "NONE", 0), { label: "发起", tone: "brand" });
  assert.deepEqual(operationActionMeta("EXECUTE_TASK_NORMAL", "AGREE", 0), { label: "同意", tone: "success" });
  assert.deepEqual(operationActionMeta("EXECUTE_TASK_NORMAL", "REFUSE", 0), { label: "拒绝", tone: "danger" });
  assert.deepEqual(operationActionMeta("PROCESS_CC", "NONE", 2), { label: "抄送", tone: "muted" });
  assert.deepEqual(operationActionMeta("PROCESS_CC", "NONE", 0), { label: "抄送节点", tone: "muted" });

  const ms = parseBeijingDateTime("2026-12-22 18:30")!;
  assert.equal(formatApprovalTimestamp(ms, "2026"), "12-22 18:30");
  assert.equal(formatApprovalTimestamp(ms, "2027"), "2026-12-22 18:30");
  assert.equal(formatApprovalTimestamp(null, "2026"), "");
});

test("dedupeSummaries preserves order and drops duplicate composite keys", () => {
  const mk = (key: string, instanceId: string): ApprovalSummary => ({
    key,
    instanceId,
    taskId: null,
    activityId: null,
    title: key,
    status: "COMPLETED",
    result: "agree",
    originatorId: "u1",
    originatorName: "张演示",
    createTimeMs: null,
    endTimeMs: null,
    previewLines: [],
    url: null,
  });

  const merged = dedupeSummaries(
    [mk("A:1", "A"), mk("B", "B")],
    [mk("B", "B"), mk("A:2", "A"), mk("C", "C")]
  );
  assert.deepEqual(
    merged.map((item) => item.key),
    ["A:1", "B", "A:2", "C"]
  );
});
