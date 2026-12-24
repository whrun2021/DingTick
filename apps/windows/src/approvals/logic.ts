import { formatBeijingDateTime } from "../overtime/logic.ts";
import type {
  ApprovalFormField,
  ApprovalOperationRecord,
  ApprovalSummary,
} from "../types/approvals";

export type ApprovalTone = "brand" | "success" | "danger" | "warning" | "muted";

export interface ApprovalStatusMeta {
  label: string;
  tone: ApprovalTone;
}

export function approvalStatusMeta(status: string, result?: string | null): ApprovalStatusMeta {
  const normalizedStatus = status.toUpperCase();
  const normalizedResult = (result ?? "").toLowerCase();
  if (normalizedStatus === "COMPLETED") {
    if (normalizedResult === "refuse") return { label: "已拒绝", tone: "danger" };
    if (normalizedResult === "agree" || !normalizedResult) return { label: "已通过", tone: "success" };
    return { label: "已完成", tone: "success" };
  }
  switch (normalizedStatus) {
    case "RUNNING":
      return { label: "审批中", tone: "brand" };
    case "NEW":
      return { label: "待处理", tone: "warning" };
    case "TERMINATED":
      return { label: "已撤销", tone: "muted" };
    case "CANCELED":
      return { label: "已取消", tone: "muted" };
    default:
      return { label: "处理中", tone: "brand" };
  }
}

export function operationActionMeta(
  operationType: string,
  operationResult: string,
  ccCount: number
): ApprovalStatusMeta {
  const result = operationResult.toUpperCase();
  const opType = operationType.toUpperCase();
  if (result === "AGREE") return { label: "同意", tone: "success" };
  if (result === "REFUSE") return { label: "拒绝", tone: "danger" };
  if (opType === "START_PROCESS_INSTANCE") return { label: "发起", tone: "brand" };
  if (opType === "PROCESS_CC") return { label: ccCount > 0 ? "抄送" : "抄送节点", tone: "muted" };
  if (opType === "TERMINATE_PROCESS_INSTANCE") return { label: "撤销", tone: "muted" };
  return { label: "记录", tone: "brand" };
}

export function formatApprovalTimestamp(ms: number | null | undefined, referenceYear?: string): string {
  if (ms === null || ms === undefined || !Number.isFinite(ms)) return "";
  const formatted = formatBeijingDateTime(ms);
  if (referenceYear && formatted.startsWith(referenceYear)) {
    return formatted.slice(5);
  }
  return formatted;
}

export function dedupeSummaries(
  existing: ApprovalSummary[],
  incoming: ApprovalSummary[]
): ApprovalSummary[] {
  const seen = new Set(existing.map((item) => item.key));
  const merged = [...existing];
  for (const item of incoming) {
    if (seen.has(item.key)) continue;
    seen.add(item.key);
    merged.push(item);
  }
  return merged;
}

export function groupFormFields(
  fields: ApprovalFormField[]
): Array<{ title: string | null; fields: ApprovalFormField[] }> {
  const groups: Array<{ title: string | null; fields: ApprovalFormField[] }> = [];
  for (const field of fields) {
    const last = groups[groups.length - 1];
    if (last && last.title === field.groupTitle) {
      last.fields.push(field);
    } else {
      groups.push({ title: field.groupTitle, fields: [field] });
    }
  }
  return groups;
}

export function operationRecordMeta(record: ApprovalOperationRecord): ApprovalStatusMeta {
  return operationActionMeta(record.operationType, record.operationResult, record.ccCount);
}
