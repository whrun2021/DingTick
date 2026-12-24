export type ApprovalCategory = "submitted" | "pending" | "executed" | "cc";

export interface ApprovalListQuery {
  category: ApprovalCategory;
  page: number;
  limit: number;
  query?: string | null;
  status?: string | null;
  unreadOnly: boolean;
}

export interface ApprovalSummary {
  key: string;
  instanceId: string;
  taskId: string | null;
  activityId: string | null;
  title: string;
  status: string;
  result: string | null;
  originatorId: string;
  originatorName: string;
  createTimeMs: number | null;
  endTimeMs: number | null;
  previewLines: string[];
  url: string | null;
}

export interface ApprovalPage {
  items: ApprovalSummary[];
  hasMore: boolean;
  page: number;
}

export interface ApprovalFormField {
  id: string;
  label: string;
  value: string;
  componentType: string;
  groupTitle: string | null;
}

export interface ApprovalOperationRecord {
  id: string;
  showName: string;
  operationType: string;
  operationResult: string;
  remark: string | null;
  dateMs: number | null;
  userId: string | null;
  ccCount: number;
}

export interface ApprovalTaskItem {
  taskId: string;
  userId: string | null;
  status: string;
  result: string;
}

export interface ApprovalDetail {
  instanceId: string;
  businessId: string | null;
  processCode: string | null;
  title: string | null;
  status: string;
  result: string | null;
  originatorUserId: string | null;
  originatorDeptName: string | null;
  createTimeMs: number | null;
  finishTimeMs: number | null;
  formFields: ApprovalFormField[];
  operationRecords: ApprovalOperationRecord[];
  tasks: ApprovalTaskItem[];
}
