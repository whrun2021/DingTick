use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use super::clock;
use super::model::DingTalkError;
use super::response::has_business_error;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ApprovalCategory {
    Submitted,
    Pending,
    Executed,
    Cc,
}

impl ApprovalCategory {
    pub fn cli_subcommand(self) -> &'static str {
        match self {
            Self::Submitted => "list-submitted",
            Self::Pending => "list-pending",
            Self::Executed => "list-executed",
            Self::Cc => "list-cc",
        }
    }

    pub fn supports_status_filter(self) -> bool {
        matches!(self, Self::Submitted | Self::Executed)
    }

    pub fn supports_unread_only(self) -> bool {
        matches!(self, Self::Cc)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApprovalListQuery {
    pub category: ApprovalCategory,
    pub page: u32,
    pub limit: u32,
    pub query: Option<String>,
    pub status: Option<String>,
    pub unread_only: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalSummary {
    pub key: String,
    pub instance_id: String,
    pub task_id: Option<String>,
    pub activity_id: Option<String>,
    pub title: String,
    pub status: String,
    pub result: Option<String>,
    pub originator_id: String,
    pub originator_name: String,
    pub create_time_ms: Option<i64>,
    pub end_time_ms: Option<i64>,
    pub preview_lines: Vec<String>,
    pub url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalPage {
    pub items: Vec<ApprovalSummary>,
    pub has_more: bool,
    pub page: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalFormField {
    pub id: String,
    pub label: String,
    pub value: String,
    pub component_type: String,
    pub group_title: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalOperationRecord {
    pub id: String,
    pub show_name: String,
    pub operation_type: String,
    pub operation_result: String,
    pub remark: Option<String>,
    pub date_ms: Option<i64>,
    pub user_id: Option<String>,
    pub cc_count: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalTaskItem {
    pub task_id: String,
    pub user_id: Option<String>,
    pub status: String,
    pub result: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalDetail {
    pub instance_id: String,
    pub business_id: Option<String>,
    pub process_code: Option<String>,
    pub title: Option<String>,
    pub status: String,
    pub result: Option<String>,
    pub originator_user_id: Option<String>,
    pub originator_dept_name: Option<String>,
    pub create_time_ms: Option<i64>,
    pub finish_time_ms: Option<i64>,
    pub form_fields: Vec<ApprovalFormField>,
    pub operation_records: Vec<ApprovalOperationRecord>,
    pub tasks: Vec<ApprovalTaskItem>,
}

pub fn build_list_args(account_id: &str, query: &ApprovalListQuery) -> Vec<String> {
    let limit = query.limit.clamp(1, 100);
    let page = query.page.max(1);
    let mut args = vec![
        "--profile".to_string(),
        account_id.to_string(),
        "oa".to_string(),
        "approval".to_string(),
        query.category.cli_subcommand().to_string(),
        "--limit".to_string(),
        limit.to_string(),
        "--page".to_string(),
        page.to_string(),
    ];
    if let Some(q) = query.query.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        args.push("--query".to_string());
        args.push(q.to_string());
    }
    if query.category.supports_status_filter() {
        if let Some(st) = query.status.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            args.push("--process-instance-status".to_string());
            args.push(st.to_string());
        }
    }
    if query.category.supports_unread_only() && query.unread_only {
        args.push("--unread-only".to_string());
    }
    args.push("--format".to_string());
    args.push("json".to_string());
    args
}

pub fn sanitize_approval_url(raw: Option<&str>) -> Option<String> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() || trimmed.len() > 2048 {
        return None;
    }
    if trimmed
        .chars()
        .any(|c| c.is_control() || c.is_whitespace() || matches!(c, '"' | '\'' | '<' | '>' | '`' | '\\'))
    {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if let Some(rest) = lower.strip_prefix("dingtalk://") {
        let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
        if authority.is_empty() || authority.contains('@') {
            return None;
        }
        return Some(trimmed.to_string());
    }
    let rest = lower.strip_prefix("https://")?;
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() || authority.contains('@') {
        return None;
    }
    let host = authority.split(':').next().unwrap_or("");
    if host == "dingtalk.com" || host.ends_with(".dingtalk.com") {
        Some(trimmed.to_string())
    } else {
        None
    }
}

pub fn parse_preview_lines(raw: Option<&str>) -> Vec<String> {
    let Some(raw) = raw.filter(|s| !s.is_empty()) else {
        return Vec::new();
    };
    let normalized = raw.replace("\r\n", "\n").replace('\r', "\n");
    let with_breaks = replace_br_tags(&normalized);
    let mut lines = Vec::new();
    for segment in with_breaks.split('\n') {
        let stripped = strip_html_tags(segment);
        let decoded = decode_html_entities(&stripped);
        let trimmed = decoded.trim();
        if !trimmed.is_empty() {
            lines.push(trimmed.to_string());
            if lines.len() >= 8 {
                break;
            }
        }
    }
    lines
}

pub fn parse_approval_page(data: &[u8], page: u32) -> Result<ApprovalPage, DingTalkError> {
    let root: Value = serde_json::from_slice(data).map_err(|_| DingTalkError::UnexpectedResponse)?;
    let obj = root.as_object().ok_or(DingTalkError::UnexpectedResponse)?;
    if has_business_error(data) {
        return Err(DingTalkError::UnexpectedResponse);
    }

    let (raw_list, has_more) = if let Some(container) = obj
        .get("result")
        .or_else(|| obj.get("data"))
        .and_then(Value::as_object)
    {
        let list = container
            .get("values")
            .or_else(|| container.get("list"))
            .or_else(|| container.get("items"))
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let more = container
            .get("hasMore")
            .and_then(parse_bool)
            .unwrap_or(false);
        (list, more)
    } else if let Some(direct) = obj.get("result").and_then(Value::as_array) {
        (direct.clone(), false)
    } else {
        return Err(DingTalkError::UnexpectedResponse);
    };

    let mut items = Vec::with_capacity(raw_list.len());
    for entry in raw_list {
        let Some(row) = entry.as_object() else {
            continue;
        };
        let Some(instance_id) =
            non_empty_str(row.get("processInstanceId").or_else(|| row.get("instanceId")).or_else(|| row.get("id")))
        else {
            continue;
        };
        let task_id = non_empty_str(row.get("taskId"));
        let activity_id = non_empty_str(row.get("activityId"));
        let key = match &task_id {
            Some(tid) => format!("{instance_id}:{tid}"),
            None => instance_id.clone(),
        };
        let originator_id =
            non_empty_str(row.get("originatorId").or_else(|| row.get("originatorUserId")))
                .unwrap_or_default();
        let originator_name =
            non_empty_str(row.get("originatorName")).unwrap_or_else(|| originator_id.clone());
        let title = non_empty_str(row.get("title").or_else(|| row.get("processInstanceTitle")))
            .unwrap_or_else(|| "审批单".to_string());
        let status = non_empty_str(row.get("status").or_else(|| row.get("processInstanceStatus")))
            .unwrap_or_else(|| "UNKNOWN".to_string())
            .to_ascii_uppercase();
        let result = non_empty_str(row.get("processInstanceResult").or_else(|| row.get("result")))
            .map(|s| s.to_ascii_lowercase());
        let create_time_ms =
            parse_epoch_ms(row.get("processCreateTime").or_else(|| row.get("createTime")));
        let end_time_ms = parse_epoch_ms(
            row.get("processEndTime")
                .or_else(|| row.get("finishTime"))
                .or_else(|| row.get("endTime")),
        );
        let preview_raw =
            non_empty_str(row.get("formMassage").or_else(|| row.get("formMessage")));
        let preview_lines = parse_preview_lines(preview_raw.as_deref());
        let url_raw = non_empty_str(row.get("url"));
        let url = sanitize_approval_url(url_raw.as_deref());

        items.push(ApprovalSummary {
            key,
            instance_id,
            task_id,
            activity_id,
            title,
            status,
            result,
            originator_id,
            originator_name,
            create_time_ms,
            end_time_ms,
            preview_lines,
            url,
        });
    }

    Ok(ApprovalPage {
        items,
        has_more,
        page: page.max(1),
    })
}

pub fn parse_approval_detail(
    data: &[u8],
    fallback_instance_id: &str,
) -> Result<ApprovalDetail, DingTalkError> {
    let root: Value = serde_json::from_slice(data).map_err(|_| DingTalkError::UnexpectedResponse)?;
    let root_obj = root.as_object().ok_or(DingTalkError::UnexpectedResponse)?;
    if has_business_error(data) {
        return Err(DingTalkError::UnexpectedResponse);
    }
    let result_val = root_obj.get("result");
    let data_val = root_obj.get("data");
    if matches!(result_val, Some(Value::Null))
        || (result_val.is_none() && matches!(data_val, Some(Value::Null)))
    {
        return Err(DingTalkError::UnexpectedResponse);
    }
    let obj = result_val
        .or(data_val)
        .and_then(Value::as_object)
        .unwrap_or(root_obj);
    let has_known_key = [
        "status",
        "processInstanceStatus",
        "processInstanceId",
        "instanceId",
        "businessId",
        "formValueVOS",
        "formComponentValues",
        "form_component_values",
        "operationRecords",
        "tasks",
    ]
    .iter()
    .any(|k| obj.get(*k).is_some_and(|v| !v.is_null()));
    if !has_known_key {
        return Err(DingTalkError::UnexpectedResponse);
    }

    let instance_id = non_empty_str(obj.get("processInstanceId").or_else(|| obj.get("instanceId")))
        .unwrap_or_else(|| fallback_instance_id.to_string());
    let raw_title = non_empty_str(obj.get("processInstanceTitle").or_else(|| obj.get("title")));
    let title = raw_title.filter(|t| t != &instance_id);
    let status = non_empty_str(obj.get("status").or_else(|| obj.get("processInstanceStatus")))
        .unwrap_or_else(|| "UNKNOWN".to_string())
        .to_ascii_uppercase();
    let result = non_empty_str(obj.get("processInstanceResult").or_else(|| obj.get("result")))
        .map(|s| s.to_ascii_lowercase());

    let mut form_fields = Vec::new();
    if let Some(raw_fields) = obj
        .get("formValueVOS")
        .or_else(|| obj.get("formComponentValues"))
        .or_else(|| obj.get("form_component_values"))
        .map(decode_json_value)
    {
        if let Some(arr) = raw_fields.as_array() {
            for (idx, entry) in arr.iter().enumerate() {
                if let Some(field) = entry.as_object() {
                    append_form_field(field, &idx.to_string(), None, &mut form_fields, 0);
                }
            }
        }
    }

    let mut operation_records = Vec::new();
    if let Some(raw_ops) = obj.get("operationRecords").and_then(Value::as_array) {
        for (idx, entry) in raw_ops.iter().enumerate() {
            let Some(op) = entry.as_object() else {
                continue;
            };
            let op_type = non_empty_str(op.get("type").or_else(|| op.get("operationType")))
                .unwrap_or_default()
                .to_ascii_uppercase();
            let op_result = non_empty_str(op.get("result").or_else(|| op.get("operationResult")))
                .unwrap_or_else(|| "NONE".to_string())
                .to_ascii_uppercase();
            let date_ms = parse_epoch_ms(op.get("date").or_else(|| op.get("operationTime")));
            let show_name = non_empty_str(op.get("showName"))
                .unwrap_or_else(|| fallback_operation_title(&op_type).to_string());
            let remark = non_empty_str(op.get("remark"));
            let user_id = non_empty_str(op.get("userId"));
            let cc_count = op
                .get("ccUserIds")
                .and_then(Value::as_array)
                .map(|arr| arr.iter().filter(|v| non_empty_str(Some(v)).is_some()).count())
                .unwrap_or(0);
            operation_records.push(ApprovalOperationRecord {
                id: format!("{idx}-{op_type}-{}", date_ms.unwrap_or(0)),
                show_name,
                operation_type: op_type,
                operation_result: op_result,
                remark,
                date_ms,
                user_id,
                cc_count,
            });
        }
    }

    let mut tasks = Vec::new();
    if let Some(raw_tasks) = obj.get("tasks").and_then(Value::as_array) {
        for entry in raw_tasks {
            let Some(task) = entry.as_object() else {
                continue;
            };
            let Some(task_id) = non_empty_str(task.get("taskId").or_else(|| task.get("id"))) else {
                continue;
            };
            let user_id = non_empty_str(task.get("userId"));
            let task_status = non_empty_str(task.get("taskStatus").or_else(|| task.get("status")))
                .unwrap_or_else(|| "UNKNOWN".to_string())
                .to_ascii_uppercase();
            let task_result = non_empty_str(task.get("taskResult").or_else(|| task.get("result")))
                .unwrap_or_else(|| "NONE".to_string())
                .to_ascii_uppercase();
            tasks.push(ApprovalTaskItem {
                task_id,
                user_id,
                status: task_status,
                result: task_result,
            });
        }
    }

    Ok(ApprovalDetail {
        instance_id,
        business_id: non_empty_str(obj.get("businessId")),
        process_code: non_empty_str(obj.get("processCode")),
        title,
        status,
        result,
        originator_user_id: non_empty_str(
            obj.get("originatorUserid")
                .or_else(|| obj.get("originatorUserId")),
        ),
        originator_dept_name: non_empty_str(obj.get("originatorDeptName")),
        create_time_ms: parse_epoch_ms(obj.get("createTime").or_else(|| obj.get("processCreateTime"))),
        finish_time_ms: parse_epoch_ms(obj.get("finishTime").or_else(|| obj.get("processEndTime"))),
        form_fields,
        operation_records,
        tasks,
    })
}

fn is_untyped_table_field_value(raw: Option<&Value>) -> bool {
    let Some(raw) = raw else { return false };
    let decoded = decode_json_value(raw);
    let Some(rows) = decoded.as_array() else { return false };
    !rows.is_empty()
        && rows.iter().all(|row| {
            row.as_object()
                .and_then(|o| o.get("rowValue"))
                .map(|rv| decode_json_value(rv).is_array())
                .unwrap_or(false)
                || row
                    .as_array()
                    .map(|cells| !cells.is_empty() && cells.iter().all(Value::is_object))
                    .unwrap_or(false)
        })
}

fn append_form_field(
    field: &Map<String, Value>,
    index_path: &str,
    group_title: Option<&str>,
    output: &mut Vec<ApprovalFormField>,
    depth: usize,
) {
    if depth >= 12 {
        return;
    }
    let component_type = non_empty_str(
        field
            .get("componentType")
            .or_else(|| field.get("componentName"))
            .or_else(|| field.get("component_type"))
            .or_else(|| field.get("key")),
    )
    .unwrap_or_default();
    let raw_label = field.get("name").or_else(|| field.get("label"));
    let label = format_field_label(raw_label);
    let raw_value = field.get("value");

    if component_type == "TableField"
        || component_type.starts_with("TableField-")
        || component_type.starts_with("TableField_")
        || (component_type.is_empty() && is_untyped_table_field_value(raw_value))
    {
        let table_title = if label.is_empty() { "明细" } else { label.as_str() };
        if let Some(decoded) = raw_value.map(decode_json_value) {
            if let Some(rows) = decoded.as_array() {
                for (row_idx, row_entry) in rows.iter().enumerate() {
                    let row_group = if rows.len() > 1 {
                        format!("{table_title} {}", row_idx + 1)
                    } else {
                        table_title.to_string()
                    };
                    let decoded_row_value = row_entry
                        .as_object()
                        .and_then(|o| o.get("rowValue"))
                        .map(decode_json_value);
                    let cells = decoded_row_value
                        .as_ref()
                        .and_then(Value::as_array)
                        .or_else(|| row_entry.as_array());
                    if let Some(cells) = cells {
                        for (cell_idx, cell_entry) in cells.iter().enumerate() {
                            if let Some(cell) = cell_entry.as_object() {
                                append_form_field(
                                    cell,
                                    &format!("{index_path}-{row_idx}-{cell_idx}"),
                                    Some(&row_group),
                                    output,
                                    depth + 1,
                                );
                            }
                        }
                    }
                }
            }
        }
        return;
    }

    let formatted = format_field_value(raw_value, &component_type, raw_label);
    if formatted.is_empty() {
        return;
    }
    let final_label = if label.is_empty() {
        "字段".to_string()
    } else {
        label
    };
    output.push(ApprovalFormField {
        id: format!("{index_path}-{component_type}-{final_label}"),
        label: final_label,
        value: formatted,
        component_type,
        group_title: group_title.map(ToOwned::to_owned),
    });
}

fn format_field_label(raw: Option<&Value>) -> String {
    let Some(raw) = raw else {
        return String::new();
    };
    let decoded = decode_json_value(raw);
    if let Some(arr) = decoded.as_array() {
        return arr
            .iter()
            .filter_map(|v| non_empty_str(Some(v)))
            .collect::<Vec<_>>()
            .join(" / ");
    }
    non_empty_str(Some(&decoded)).unwrap_or_default()
}

fn format_field_value(
    raw: Option<&Value>,
    component_type: &str,
    raw_label: Option<&Value>,
) -> String {
    let Some(raw) = raw.filter(|v| !v.is_null()) else {
        return String::new();
    };
    let type_lower = component_type.to_ascii_lowercase();
    let decoded = decode_json_value(raw);

    if type_lower.contains("signature") {
        return if non_empty_str(Some(raw)).is_some() {
            "已签字".to_string()
        } else {
            String::new()
        };
    }

    let is_date_range = component_type == "DDDateRangeField"
        || component_type.starts_with("DDDateRangeField-")
        || component_type.starts_with("DDDateRangeField_")
        || raw_label
            .map(decode_json_value)
            .and_then(|v| v.as_array().cloned())
            .map(|arr| {
                let parts: Vec<_> = arr.iter().filter_map(|x| non_empty_str(Some(x))).collect();
                parts.len() == 2 && parts[0] == "开始时间" && parts[1] == "结束时间"
            })
            .unwrap_or(false);

    if is_date_range {
        if let Some(arr) = decoded.as_array() {
            let parts: Vec<_> = arr.iter().filter_map(|x| non_empty_str(Some(x))).collect();
            if parts.len() >= 2 {
                return format!("{} – {}", parts[0], parts[1]);
            }
            return parts.first().cloned().unwrap_or_default();
        }
    }

    if type_lower.contains("photo") || type_lower.contains("image") {
        if let Some(arr) = decoded.as_array() {
            let count = arr.iter().filter(|x| non_empty_str(Some(x)).is_some()).count();
            return if count > 0 {
                format!("共 {count} 项图片")
            } else {
                String::new()
            };
        }
        return if non_empty_str(Some(&decoded)).is_some() {
            "共 1 项图片".to_string()
        } else {
            String::new()
        };
    }

    if type_lower.contains("attachment") {
        if let Some(arr) = decoded.as_array() {
            let valid: Vec<_> = arr.iter().filter(|x| !x.is_null()).collect();
            if valid.is_empty() {
                return String::new();
            }
            let names: Vec<_> = valid
                .iter()
                .filter_map(|entry| {
                    entry.as_object().and_then(|obj| {
                        non_empty_str(obj.get("fileName").or_else(|| obj.get("name")))
                    })
                })
                .collect();
            if !names.is_empty() && names.len() <= 3 && names.len() == valid.len() {
                return names.join("、");
            }
            return format!("共 {} 项附件", valid.len());
        }
        return if non_empty_str(Some(&decoded)).is_some() {
            "共 1 项附件".to_string()
        } else {
            String::new()
        };
    }

    if let Some(arr) = decoded.as_array() {
        let parts: Vec<_> = arr
            .iter()
            .filter_map(|item| {
                if let Some(s) = non_empty_str(Some(item)) {
                    return Some(s);
                }
                item.as_object().and_then(|obj| {
                    non_empty_str(
                        obj.get("label")
                            .or_else(|| obj.get("name"))
                            .or_else(|| obj.get("title"))
                            .or_else(|| obj.get("value")),
                    )
                })
            })
            .collect();
        return parts.join("、");
    }

    if let Some(obj) = decoded.as_object() {
        return non_empty_str(
            obj.get("label")
                .or_else(|| obj.get("name"))
                .or_else(|| obj.get("title"))
                .or_else(|| obj.get("value")),
        )
        .unwrap_or_default();
    }

    let Some(text) = non_empty_str(Some(&decoded)) else {
        return String::new();
    };
    if matches!(text.as_str(), "null" | "[]" | "{}") {
        String::new()
    } else {
        text
    }
}

fn fallback_operation_title(op_type: &str) -> &'static str {
    match op_type {
        "START_PROCESS_INSTANCE" => "发起申请",
        "EXECUTE_TASK_NORMAL" => "审批处理",
        "PROCESS_CC" => "抄送",
        "TERMINATE_PROCESS_INSTANCE" => "撤销审批",
        "ADD_REMARK" => "添加评论",
        "REDIRECT_TASK" => "转交审批",
        _ => "流程节点",
    }
}

fn decode_json_value(raw: &Value) -> Value {
    if let Some(s) = raw.as_str() {
        let trimmed = s.trim();
        if trimmed.len() < 4_000_000 && (trimmed.starts_with('[') || trimmed.starts_with('{')) {
            if let Ok(parsed) = serde_json::from_str::<Value>(trimmed) {
                return parsed;
            }
        }
    }
    raw.clone()
}

fn replace_br_tags(input: &str) -> String {
    let lower = input.to_ascii_lowercase();
    let bytes = input.as_bytes();
    let lower_bytes = lower.as_bytes();
    let mut out = String::with_capacity(input.len());
    let mut i = 0;
    while i < bytes.len() {
        if lower_bytes[i..].starts_with(b"<br") {
            let mut j = i + 3;
            while j < lower_bytes.len() && lower_bytes[j].is_ascii_whitespace() {
                j += 1;
            }
            if j < lower_bytes.len() && lower_bytes[j] == b'/' {
                j += 1;
            }
            if j < lower_bytes.len() && lower_bytes[j] == b'>' {
                out.push('\n');
                i = j + 1;
                continue;
            }
        }
        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn strip_html_tags(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(lt) = rest.find('<') {
        out.push_str(&rest[..lt]);
        let after_lt = &rest[lt + 1..];
        if let Some(gt) = after_lt.find('>') {
            rest = &after_lt[gt + 1..];
        } else {
            out.push_str(&rest[lt..]);
            rest = "";
            break;
        }
    }
    out.push_str(rest);
    out
}

fn decode_html_entities(input: &str) -> String {
    input
        .replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&amp;", "&")
}

fn non_empty_str(raw: Option<&Value>) -> Option<String> {
    match raw? {
        Value::String(s) => {
            let trimmed = s.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        }
        Value::Number(n) => Some(n.to_string()),
        Value::Bool(b) => Some(if *b { "true" } else { "false" }.to_string()),
        _ => None,
    }
}

fn parse_bool(raw: &Value) -> Option<bool> {
    match raw {
        Value::Bool(b) => Some(*b),
        Value::String(s) => match s.trim().to_ascii_lowercase().as_str() {
            "true" => Some(true),
            "false" => Some(false),
            _ => None,
        },
        _ => None,
    }
}

fn normalize_epoch_ms(value: i64) -> Option<i64> {
    if value <= 0 {
        return None;
    }
    if value < 10_000_000_000 {
        value.checked_mul(1000)
    } else {
        Some(value)
    }
}

fn parse_epoch_ms(raw: Option<&Value>) -> Option<i64> {
    match raw? {
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                normalize_epoch_ms(i)
            } else {
                let v = n.as_f64()?;
                if v.is_finite() && v >= 1.0 && v <= i64::MAX as f64 {
                    normalize_epoch_ms(v.round() as i64)
                } else {
                    None
                }
            }
        }
        Value::String(s) => {
            let trimmed = s.trim();
            if trimmed.is_empty() {
                return None;
            }
            if let Ok(i) = trimmed.parse::<i64>() {
                return normalize_epoch_ms(i);
            }
            clock::parse_absolute(trimmed).and_then(normalize_epoch_ms)
        }
        _ => None,
    }
}
