import {
  AlertTriangle,
  Check,
  ChevronLeft,
  ChevronRight,
  Copy,
  ExternalLink,
  FileText,
  HardDrive,
  RefreshCw,
  Search,
  X,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import {
  approvalStatusMeta,
  dedupeSummaries,
  formatApprovalTimestamp,
  groupFormFields,
  operationRecordMeta,
  type ApprovalTone,
} from "../approvals/logic";
import { getApprovalDetail, listApprovals, localOvertimeRecords, openExternalUrl } from "../bridge/client";
import {
  describeRecordSpan,
  localRecordStatusMeta,
  summarizeLocalRecords,
} from "../overtime/logic";
import {
  BRAND_ICON_STYLE,
  BTN_SECONDARY,
  BTN_TINTED_BLUE,
  BTN_WARNING,
  DESKTOP_COLORS,
  DESKTOP_PALETTE,
  OPTION_CLASS,
  SELECTED_PILL_STYLE,
  glassCardStyle,
  statusPillStyle,
} from "../skins/desktopTheme";
import type {
  ApprovalCategory,
  ApprovalDetail,
  ApprovalSummary,
} from "../types/approvals";
import type { AppliedOvertimeRecord } from "../types/overtime";

interface Props {
  accountId: string;
  today: string;
}

const CATEGORIES: Array<{ id: ApprovalCategory; title: string }> = [
  { id: "submitted", title: "我发起的" },
  { id: "pending", title: "待我审批" },
  { id: "executed", title: "我已处理" },
  { id: "cc", title: "抄送我的" },
];

function shiftMonth(monthKey: string, delta: number): string {
  const [y, m] = monthKey.split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 1 + delta, 1));
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}`;
}

function monthTitle(monthKey: string): string {
  const [y, m] = monthKey.split("-").map(Number);
  return `${y}年${m}月`;
}

function shortDate(day: string): string {
  const parts = day.split("-");
  return parts.length === 3 ? `${parts[1]}月${parts[2]}日` : day;
}

function weekdayLabel(day: string): string {
  const idx = (new Date(`${day}T00:00:00Z`).getUTCDay() + 6) % 7;
  return `周${"一二三四五六日"[idx] ?? ""}`;
}

function toneColor(tone: ApprovalTone): string | null {
  switch (tone) {
    case "brand":
      return DESKTOP_COLORS.brandBright;
    case "success":
      return DESKTOP_PALETTE.success;
    case "danger":
      return DESKTOP_COLORS.danger;
    case "warning":
      return DESKTOP_PALETTE.warning;
    case "muted":
      return null;
  }
}

export function ApprovalsPanel({ accountId, today }: Props) {
  const todayMonth = today.slice(0, 7);
  const referenceYear = today.slice(0, 4);

  const [category, setCategory] = useState<ApprovalCategory>("submitted");
  const [searchInput, setSearchInput] = useState("");
  const [committedQuery, setCommittedQuery] = useState("");
  const [statusFilter, setStatusFilter] = useState("");
  const [unreadOnly, setUnreadOnly] = useState(false);

  const [items, setItems] = useState<ApprovalSummary[]>([]);
  const [currentPage, setCurrentPage] = useState(1);
  const [hasMore, setHasMore] = useState(false);
  const [loadingList, setLoadingList] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const [listError, setListError] = useState<string | null>(null);
  const [loadMoreError, setLoadMoreError] = useState<string | null>(null);
  const [linkError, setLinkError] = useState<string | null>(null);
  const [composingSearch, setComposingSearch] = useState(false);
  const [listRevision, setListRevision] = useState(0);

  const [selectedKey, setSelectedKey] = useState<string | null>(null);
  const detailCacheRef = useRef(new Map<string, ApprovalDetail>());
  const [detailSnapshot, setDetailSnapshot] = useState<ApprovalDetail | null>(null);
  const [loadingDetail, setLoadingDetail] = useState(false);
  const [detailError, setDetailError] = useState<string | null>(null);
  const [detailRevision, setDetailRevision] = useState(0);

  const [localMonth, setLocalMonth] = useState(todayMonth);
  const [localRecords, setLocalRecords] = useState<AppliedOvertimeRecord[]>([]);
  const [localRecordsFailed, setLocalRecordsFailed] = useState(false);

  const [copiedTarget, setCopiedTarget] = useState<string | null>(null);
  const copyTimerRef = useRef<number | null>(null);
  const debounceTimerRef = useRef<number | null>(null);
  const listSeqRef = useRef(0);
  const detailSeqRef = useRef(0);
  const forceDetailRef = useRef(false);

  const supportsStatusFilter = category === "submitted" || category === "executed";
  const supportsUnreadOnly = category === "cc";
  const tabIndex = CATEGORIES.findIndex((c) => c.id === category);
  const selectedItem = items.find((item) => item.key === selectedKey) ?? null;
  const hasActiveFilter =
    Boolean(committedQuery) ||
    (supportsStatusFilter && Boolean(statusFilter)) ||
    (supportsUnreadOnly && unreadOnly);

  useEffect(() => {
    return () => {
      if (copyTimerRef.current !== null) window.clearTimeout(copyTimerRef.current);
      if (debounceTimerRef.current !== null) window.clearTimeout(debounceTimerRef.current);
    };
  }, []);

  useEffect(() => {
    if (debounceTimerRef.current !== null) window.clearTimeout(debounceTimerRef.current);
    if (composingSearch) return;
    const trimmed = searchInput.trim();
    if (trimmed === committedQuery) return;
    debounceTimerRef.current = window.setTimeout(() => {
      setCommittedQuery(trimmed);
      debounceTimerRef.current = null;
    }, 350);
    return () => {
      if (debounceTimerRef.current !== null) {
        window.clearTimeout(debounceTimerRef.current);
        debounceTimerRef.current = null;
      }
    };
  }, [searchInput, committedQuery, composingSearch]);

  const fetchListPage = async (page: number, append: boolean) => {
    const seq = ++listSeqRef.current;
    if (append) {
      setLoadingMore(true);
      setLoadMoreError(null);
    } else {
      setLoadingList(true);
      setLoadingMore(false);
      setItems([]);
      setHasMore(false);
      setCurrentPage(1);
      setListError(null);
      setLoadMoreError(null);
    }
    try {
      const result = await listApprovals(accountId, {
        category,
        page,
        limit: 20,
        query: committedQuery || null,
        status: supportsStatusFilter && statusFilter ? statusFilter : null,
        unreadOnly: supportsUnreadOnly && unreadOnly,
      });
      if (seq !== listSeqRef.current) return;
      setCurrentPage(result.page);
      setHasMore(result.hasMore);
      if (append) {
        setItems((prev) => dedupeSummaries(prev, result.items));
        setLoadMoreError(null);
      } else {
        setItems(result.items);
        setSelectedKey((prev) =>
          prev && result.items.some((item) => item.key === prev)
            ? prev
            : (result.items[0]?.key ?? null)
        );
        setListError(null);
      }
    } catch (err) {
      if (seq !== listSeqRef.current) return;
      const msg = typeof err === "string" ? err : "读取审批列表失败";
      if (append) {
        setLoadMoreError(msg);
      } else {
        setItems([]);
        setSelectedKey(null);
        setHasMore(false);
        setListError(msg);
      }
    } finally {
      if (seq === listSeqRef.current) {
        setLoadingList(false);
        setLoadingMore(false);
      }
    }
  };

  useEffect(() => {
    void fetchListPage(1, false);
    return () => {
      listSeqRef.current += 1;
    };
  }, [accountId, category, committedQuery, statusFilter, unreadOnly, listRevision]);

  const selectedInstanceId = selectedItem?.instanceId ?? null;
  useEffect(() => {
    setLinkError(null);
    if (!selectedInstanceId) {
      detailSeqRef.current += 1;
      setDetailSnapshot(null);
      setDetailError(null);
      setLoadingDetail(false);
      return;
    }
    const cached = detailCacheRef.current.get(selectedInstanceId);
    const force = forceDetailRef.current;
    forceDetailRef.current = false;
    if (cached && !force) {
      detailSeqRef.current += 1;
      setDetailSnapshot(cached);
      setDetailError(null);
      setLoadingDetail(false);
      return;
    }
    const seq = ++detailSeqRef.current;
    setDetailSnapshot(cached ?? null);
    setLoadingDetail(true);
    setDetailError(null);
    getApprovalDetail(accountId, selectedInstanceId)
      .then((detail) => {
        if (seq !== detailSeqRef.current) return;
        detailCacheRef.current.set(selectedInstanceId, detail);
        setDetailSnapshot(detail);
        setDetailError(null);
      })
      .catch((err) => {
        if (seq !== detailSeqRef.current) return;
        setDetailError(typeof err === "string" ? err : "读取审批详情失败");
      })
      .finally(() => {
        if (seq === detailSeqRef.current) setLoadingDetail(false);
      });
    return () => {
      detailSeqRef.current += 1;
    };
  }, [accountId, selectedInstanceId, detailRevision]);

  useEffect(() => {
    let cancelled = false;
    localOvertimeRecords(accountId, localMonth)
      .then((records) => {
        if (cancelled) return;
        setLocalRecords(records);
        setLocalRecordsFailed(false);
      })
      .catch(() => {
        if (cancelled) return;
        setLocalRecords([]);
        setLocalRecordsFailed(true);
      });
    return () => {
      cancelled = true;
    };
  }, [accountId, localMonth]);

  const copyText = async (text: string, target: string) => {
    try {
      await navigator.clipboard.writeText(text);
      if (copyTimerRef.current !== null) window.clearTimeout(copyTimerRef.current);
      setCopiedTarget(target);
      copyTimerRef.current = window.setTimeout(() => {
        setCopiedTarget((prev) => (prev === target ? null : prev));
        copyTimerRef.current = null;
      }, 1800);
    } catch {
      // Ignore clipboard failures in restricted environments.
    }
  };

  const handleRefresh = () => {
    detailCacheRef.current.clear();
    forceDetailRef.current = true;
    setListRevision((n) => n + 1);
    if (selectedInstanceId) setDetailRevision((n) => n + 1);
  };

  const handleRefreshDetail = () => {
    if (!selectedInstanceId) return;
    detailCacheRef.current.delete(selectedInstanceId);
    forceDetailRef.current = true;
    setDetailRevision((n) => n + 1);
  };

  const handleSelectCategory = (next: ApprovalCategory) => {
    if (next === category) return;
    listSeqRef.current += 1;
    setCategory(next);
    setItems([]);
    setHasMore(false);
    setCurrentPage(1);
    setSelectedKey(null);
    setDetailSnapshot(null);
    setDetailError(null);
    setListError(null);
    setLoadMoreError(null);
    setLinkError(null);
    if (next !== "submitted" && next !== "executed") setStatusFilter("");
    if (next !== "cc") setUnreadOnly(false);
  };

  const clearFilters = () => {
    if (debounceTimerRef.current !== null) window.clearTimeout(debounceTimerRef.current);
    setSearchInput("");
    setCommittedQuery("");
    setStatusFilter("");
    setUnreadOnly(false);
  };

  const renderStatusPill = (label: string, tone: ApprovalTone, onSelected = false) => {
    if (onSelected) {
      return (
        <span className="shrink-0 rounded-full border border-white/25 bg-white/20 px-1.5 py-0.5 text-[10.5px] font-semibold text-white">
          {label}
        </span>
      );
    }
    const color = toneColor(tone);
    if (!color) {
      return (
        <span className="shrink-0 rounded-full border border-white/[0.12] bg-white/[0.06] px-1.5 py-0.5 text-[10.5px] font-semibold text-slate-400">
          {label}
        </span>
      );
    }
    return (
      <span
        className="shrink-0 rounded-full border px-1.5 py-0.5 text-[10.5px] font-semibold"
        style={statusPillStyle(color)}
      >
        {label}
      </span>
    );
  };

  const emptyMessage = hasActiveFilter
    ? "没有找到符合筛选条件的审批单"
    : category === "submitted"
      ? "暂无我发起的审批单"
      : category === "pending"
        ? "太棒了，当前没有待我审批的单据"
        : category === "executed"
          ? "暂无我已处理的审批单"
          : "暂无抄送我的审批单";

  const localSummary = summarizeLocalRecords(localRecords);
  const activeDetail =
    selectedItem && detailSnapshot?.instanceId === selectedItem.instanceId
      ? detailSnapshot
      : null;
  const runningTasks = (activeDetail?.tasks ?? []).filter((t) => t.status === "RUNNING");

  return (
    <div className="h-full w-full overflow-hidden flex flex-col text-[13px] tabular-nums text-[#F8FAFC]">
      <div className="flex-1 min-h-0 flex flex-col px-3.5 pt-2.5 pb-3 gap-2.5">
        {/* Header */}
        <header className="flex items-center gap-2.5 shrink-0">
          <span
            className="grid h-[28px] w-[28px] shrink-0 place-items-center rounded-[8px] text-white"
            style={BRAND_ICON_STYLE}
          >
            <FileText size={14} aria-hidden="true" />
          </span>
          <h1 className="truncate text-[17px] font-bold leading-tight text-[#F8FAFC]">我的审批</h1>
          <span className="rounded-full border border-white/[0.12] bg-white/[0.06] px-2 py-0.5 text-[10.5px] font-semibold text-slate-300">
            只读
          </span>
          <div className="flex-1" />
          {loadingList && (
            <span role="status" className="text-xs text-slate-400">
              加载中…
            </span>
          )}
          <button
            type="button"
            disabled={loadingList || loadingMore}
            onClick={handleRefresh}
            className={BTN_SECONDARY + " px-2.5 py-1 rounded-[8px] text-xs flex items-center gap-1.5"}
          >
            <RefreshCw size={13} className={loadingList ? "animate-spin" : ""} />
            刷新
          </button>
        </header>

        {/* Toolbar */}
        <div className="flex items-center gap-2.5 h-[30px] shrink-0">
          <div
            role="tablist"
            aria-label="审批分类"
            className="relative grid grid-cols-4 shrink-0 rounded-[9px] border border-white/[0.10] bg-white/[0.04] p-0.5"
          >
            <span
              aria-hidden="true"
              className="segmented-tab-thumb pointer-events-none absolute top-0.5 bottom-0.5 left-0.5 w-[calc(25%-1px)] rounded-[7px] border border-[#0A84FF]/40 bg-[#0A84FF]/25"
              style={{ transform: `translateX(${Math.max(0, tabIndex) * 100}%)` }}
            />
            {CATEGORIES.map((tab) => {
              const selected = tab.id === category;
              return (
                <button
                  key={tab.id}
                  type="button"
                  role="tab"
                  aria-selected={selected}
                  onClick={() => handleSelectCategory(tab.id)}
                  className={`segmented-tab-option relative z-10 rounded-[7px] px-3 py-1 text-xs font-semibold whitespace-nowrap cursor-pointer ${
                    selected ? "text-[#60A5FA]" : "text-slate-300"
                  }`}
                >
                  {tab.title}
                </button>
              );
            })}
          </div>

          <div className="flex items-center gap-1.5 rounded-[8px] border border-white/[0.12] bg-white/[0.06] px-2.5 h-[30px] w-[250px] shrink-0">
            <Search size={13} className="shrink-0 text-slate-400" />
            <input
              type="text"
              value={searchInput}
              onChange={(e) => setSearchInput(e.target.value)}
              onCompositionStart={() => setComposingSearch(true)}
              onCompositionEnd={(e) => {
                setComposingSearch(false);
                setSearchInput(e.currentTarget.value);
              }}
              onBlur={() => setComposingSearch(false)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && !e.nativeEvent.isComposing && !composingSearch) {
                  if (debounceTimerRef.current !== null) window.clearTimeout(debounceTimerRef.current);
                  setCommittedQuery(searchInput.trim());
                }
              }}
              placeholder="搜索标题、发起人或关键词"
              aria-label="搜索审批单"
              className="min-w-0 flex-1 bg-transparent text-xs text-[#F8FAFC] placeholder:text-slate-400 outline-none select-text"
            />
            {searchInput && (
              <button
                type="button"
                aria-label="清除搜索"
                onClick={() => {
                  if (debounceTimerRef.current !== null) window.clearTimeout(debounceTimerRef.current);
                  setSearchInput("");
                  setCommittedQuery("");
                }}
                className="text-slate-400 hover:text-slate-200 cursor-pointer"
              >
                <X size={13} />
              </button>
            )}
          </div>

          {supportsStatusFilter && (
            <select
              aria-label="审批状态筛选"
              value={statusFilter}
              onChange={(e) => setStatusFilter(e.target.value)}
              className="h-[30px] shrink-0 rounded-[8px] border border-white/[0.12] bg-white/[0.06] px-2.5 text-xs text-[#F8FAFC] outline-none cursor-pointer focus:border-[#0A84FF]/60"
            >
              <option className={OPTION_CLASS} value="">全部状态</option>
              <option className={OPTION_CLASS} value="RUNNING">审批中</option>
              <option className={OPTION_CLASS} value="COMPLETED">已完成</option>
              <option className={OPTION_CLASS} value="TERMINATED">已撤销</option>
            </select>
          )}

          {supportsUnreadOnly && (
            <button
              type="button"
              aria-pressed={unreadOnly}
              onClick={() => setUnreadOnly((prev) => !prev)}
              className={`h-[30px] shrink-0 rounded-[8px] border px-2.5 text-xs font-medium transition cursor-pointer ${
                unreadOnly
                  ? "border-[#0A84FF]/45 bg-[#0A84FF]/18 text-[#60A5FA]"
                  : "border-white/[0.12] bg-white/[0.06] text-slate-300 hover:bg-white/[0.10]"
              }`}
            >
              {unreadOnly ? "仅看未读 ✓" : "仅看未读"}
            </button>
          )}
        </div>

        {/* Master-detail split */}
        <div className="grid min-h-0 flex-1 grid-cols-[clamp(320px,38%,410px)_minmax(0,1fr)] gap-3">
          {/* Left column: List + offline fallback */}
          <aside
            aria-label="审批单列表"
            className="min-h-0 min-w-0 flex flex-col rounded-[15px] p-3.5 gap-2.5"
            style={glassCardStyle()}
          >
            {listError ? (
              <>
                <div
                  className="flex items-center gap-2 rounded-[10px] p-2.5 text-xs text-[#FBBF24]"
                  style={glassCardStyle(DESKTOP_PALETTE.warning)}
                >
                  <AlertTriangle size={14} className="shrink-0" />
                  <span className="min-w-0 flex-1 break-words">{listError}</span>
                  <button
                    type="button"
                    onClick={() => void fetchListPage(1, false)}
                    className={BTN_WARNING + " rounded-[7px] px-2.5 py-1 text-[11px]"}
                  >
                    重试
                  </button>
                </div>

                {category === "submitted" && (
                  <div className="flex-1 min-h-0 flex flex-col gap-2 pt-1 border-t border-white/[0.08]">
                    <div className="flex items-center gap-1.5 shrink-0">
                      <HardDrive size={13} className="text-slate-400" />
                      <strong className="text-xs font-semibold text-[#F8FAFC] mr-auto">
                        本机保存的加班申请记录
                      </strong>
                      <button
                        type="button"
                        aria-label="上个月"
                        onClick={() => setLocalMonth(shiftMonth(localMonth, -1))}
                        className={BTN_SECONDARY + " w-6 h-6 rounded-[6px] grid place-items-center"}
                      >
                        <ChevronLeft size={12} />
                      </button>
                      <span className="text-[11px] font-medium text-slate-300">
                        {monthTitle(localMonth)}
                      </span>
                      <button
                        type="button"
                        aria-label="下个月"
                        disabled={localMonth >= todayMonth}
                        onClick={() => setLocalMonth(shiftMonth(localMonth, 1))}
                        className={BTN_SECONDARY + " w-6 h-6 rounded-[6px] grid place-items-center"}
                      >
                        <ChevronRight size={12} />
                      </button>
                    </div>
                    <p className="text-[10.5px] text-slate-400 shrink-0">
                      离线回退仅展示本机加班记录
                      {localRecords.length > 0 && localSummary.activeDurationLabel
                        ? ` · 有效 ${localSummary.activeCount} 笔 · ${localSummary.activeDurationLabel}`
                        : ""}
                    </p>
                    {localRecordsFailed || localRecords.length === 0 ? (
                      <div className="flex-1 grid place-items-center text-xs text-slate-400">
                        {localRecordsFailed ? "无法读取本地加班记录" : "本月暂无本地加班申请记录"}
                      </div>
                    ) : (
                      <div className="flex-1 min-h-0 overflow-y-auto dingtick-scroll flex flex-col gap-1.5 pr-0.5">
                        {localRecords.map((rec, idx) => {
                          const meta = localRecordStatusMeta(rec.status);
                          const span = describeRecordSpan(rec.startMs, rec.endMs);
                          const target = `local:${rec.instanceId}-${idx}`;
                          const isCopied = copiedTarget === target;
                          const color =
                            meta.tone === "warning"
                              ? DESKTOP_PALETTE.warning
                              : meta.tone === "success"
                                ? DESKTOP_PALETTE.success
                                : meta.tone === "muted"
                                  ? null
                                  : DESKTOP_COLORS.brandBright;
                          return (
                            <div
                              key={target}
                              className={`rounded-[9px] border border-white/[0.09] bg-white/[0.05] p-2.5 flex flex-col gap-1 ${
                                meta.inactive ? "opacity-60" : ""
                              }`}
                            >
                              <div className="flex items-center gap-1.5">
                                <span className="font-semibold text-xs text-[#F8FAFC]">
                                  {shortDate(rec.day)}
                                </span>
                                <span className="text-[11px] text-slate-400">
                                  {weekdayLabel(rec.day)}
                                </span>
                                <span
                                  className={`ml-auto text-[10px] font-semibold px-1.5 py-0.5 rounded-full border ${
                                    !color ? "border-white/[0.12] bg-white/[0.06] text-slate-400" : ""
                                  }`}
                                  style={color ? statusPillStyle(color) : undefined}
                                >
                                  {meta.label}
                                </span>
                              </div>
                              <div className="flex items-center justify-between text-[11px] text-slate-300">
                                <span>
                                  {span.timeRange}
                                  {span.isNextDay && (
                                    <span className="ml-1 rounded-full bg-[#0A84FF]/18 px-1.5 py-0 text-[9.5px] font-semibold text-[#60A5FA]">
                                      次日
                                    </span>
                                  )}
                                </span>
                                {span.elapsedLabel && (
                                  <span className="font-semibold text-[#F8FAFC]">{span.elapsedLabel}</span>
                                )}
                              </div>
                              {rec.instanceId && (
                                <div className="flex items-center gap-1.5">
                                  <span className="min-w-0 flex-1 truncate font-timer-mono text-[10px] text-slate-400 select-text">
                                    {rec.instanceId}
                                  </span>
                                  <button
                                    type="button"
                                    aria-label="复制实例编号"
                                    onClick={() => void copyText(rec.instanceId, target)}
                                    className="text-slate-400 hover:text-slate-200 cursor-pointer"
                                  >
                                    {isCopied ? <Check size={11} className="text-[#34D399]" /> : <Copy size={11} />}
                                  </button>
                                </div>
                              )}
                            </div>
                          );
                        })}
                      </div>
                    )}
                  </div>
                )}
              </>
            ) : loadingList && items.length === 0 ? (
              <div role="status" className="flex-1 flex flex-col items-center justify-center gap-2 text-xs text-slate-400">
                <RefreshCw size={18} className="animate-spin text-[#60A5FA]" />
                <span>正在读取审批单…</span>
              </div>
            ) : items.length === 0 ? (
              <div className="flex-1 flex flex-col items-center justify-center text-center gap-2 text-xs text-slate-400 px-4">
                <FileText size={26} />
                <span>{emptyMessage}</span>
                {hasActiveFilter && (
                  <button
                    type="button"
                    onClick={clearFilters}
                    className={BTN_SECONDARY + " rounded-[8px] px-2.5 py-1 text-[11.5px]"}
                  >
                    清除筛选
                  </button>
                )}
              </div>
            ) : (
              <div className="flex-1 min-h-0 overflow-y-auto dingtick-scroll flex flex-col gap-1.5 pr-0.5">
                {items.map((item) => {
                  const active = item.key === selectedKey;
                  const meta = approvalStatusMeta(item.status, item.result);
                  return (
                    <button
                      key={item.key}
                      type="button"
                      aria-pressed={active}
                      onClick={() => setSelectedKey(item.key)}
                      className={`w-full text-left p-2.5 rounded-[10px] border transition cursor-pointer ${
                        active
                          ? "text-white"
                          : "bg-white/[0.05] border-white/[0.09] text-[#F8FAFC] hover:bg-[#0A84FF]/15 hover:border-[#0A84FF]/28"
                      }`}
                      style={active ? SELECTED_PILL_STYLE : undefined}
                    >
                      <div className="flex items-start gap-2">
                        <span className="min-w-0 flex-1 truncate font-semibold text-[13px]">
                          {item.title}
                        </span>
                        {renderStatusPill(meta.label, meta.tone, active)}
                      </div>
                      <div
                        className={`mt-1 flex items-center gap-2 text-[11px] ${
                          active ? "text-white/85" : "text-slate-400"
                        }`}
                      >
                        {item.originatorName && <span className="truncate">{item.originatorName}</span>}
                        {item.createTimeMs !== null && (
                          <span className="shrink-0">
                            {formatApprovalTimestamp(item.createTimeMs, referenceYear)}
                          </span>
                        )}
                      </div>
                      {item.previewLines.length > 0 && (
                        <div className="mt-1 space-y-0.5">
                          {item.previewLines.slice(0, 2).map((line, idx) => (
                            <p
                              key={idx}
                              className={`truncate text-[11px] ${
                                active ? "text-white/80" : "text-slate-400"
                              }`}
                            >
                              {line}
                            </p>
                          ))}
                        </div>
                      )}
                    </button>
                  );
                })}

                {loadMoreError && (
                  <div
                    role="alert"
                    className="mt-1 flex items-center gap-2 rounded-[9px] p-2 text-xs text-[#FBBF24]"
                    style={glassCardStyle(DESKTOP_PALETTE.warning)}
                  >
                    <AlertTriangle size={13} className="shrink-0" />
                    <span className="min-w-0 flex-1 break-words">{loadMoreError}</span>
                    <button
                      type="button"
                      disabled={loadingMore || loadingList}
                      onClick={() => void fetchListPage(currentPage + 1, true)}
                      className={BTN_WARNING + " rounded-[7px] px-2 py-0.5 text-[11px]"}
                    >
                      重试
                    </button>
                  </div>
                )}

                {hasMore && (
                  <button
                    type="button"
                    disabled={loadingMore || loadingList}
                    onClick={() => void fetchListPage(currentPage + 1, true)}
                    className={BTN_SECONDARY + " mt-1 w-full rounded-[8px] py-1.5 text-xs"}
                  >
                    {loadingMore ? "加载中…" : "加载更多"}
                  </button>
                )}
              </div>
            )}
          </aside>

          {/* Right column: Detail */}
          <section
            aria-label="审批单详情"
            className="min-h-0 min-w-0 flex flex-col rounded-[15px] p-4 overflow-y-auto dingtick-scroll"
            style={glassCardStyle()}
          >
            {!selectedItem ? (
              <div className="flex-1 flex flex-col items-center justify-center gap-2 text-xs text-slate-400">
                <FileText size={30} />
                <span>选择左侧审批单查看表单详情与审批记录</span>
              </div>
            ) : (
              <div className="flex flex-col gap-3.5">
                {(() => {
                  const statusMeta = approvalStatusMeta(
                    activeDetail?.status ?? selectedItem.status,
                    activeDetail?.result ?? selectedItem.result
                  );
                  const copyVal = activeDetail?.businessId ?? selectedItem.instanceId;
                  const copyTarget = `detail:${selectedItem.instanceId}`;
                  const isCopied = copiedTarget === copyTarget;
                  return (
                    <div className="flex flex-col gap-2">
                      <div className="flex items-start gap-2">
                        <h2 className="min-w-0 flex-1 text-[16px] font-bold leading-snug text-[#F8FAFC] select-text break-words">
                          {activeDetail?.title ?? selectedItem.title}
                        </h2>
                        {renderStatusPill(statusMeta.label, statusMeta.tone)}
                      </div>

                      <div className="flex flex-wrap items-center gap-2">
                        <button
                          type="button"
                          onClick={() => void copyText(copyVal, copyTarget)}
                          className={BTN_SECONDARY + " px-2.5 py-1 rounded-[8px] text-xs inline-flex items-center gap-1.5"}
                        >
                          {isCopied ? <Check size={12} className="text-[#34D399]" /> : <Copy size={12} />}
                          {isCopied ? "已复制" : "复制单号"}
                        </button>
                        {selectedItem.url && (
                          <button
                            type="button"
                            onClick={() => {
                              setLinkError(null);
                              openExternalUrl(selectedItem.url!).catch((err) => {
                                setLinkError(typeof err === "string" ? err : "无法打开钉钉链接，请复制单号后在钉钉中查看。");
                              });
                            }}
                            className={BTN_TINTED_BLUE + " px-2.5 py-1 rounded-[8px] text-xs inline-flex items-center gap-1.5"}
                          >
                            <ExternalLink size={12} />
                            在钉钉中打开
                          </button>
                        )}
                        <button
                          type="button"
                          disabled={loadingDetail}
                          onClick={handleRefreshDetail}
                          className={BTN_SECONDARY + " px-2.5 py-1 rounded-[8px] text-xs inline-flex items-center gap-1.5"}
                        >
                          <RefreshCw size={12} className={loadingDetail ? "animate-spin" : ""} />
                          刷新详情
                        </button>
                      </div>
                      {linkError && (
                        <div
                          role="alert"
                          className="flex items-center gap-2 rounded-[9px] px-2.5 py-1.5 text-xs text-[#FBBF24]"
                          style={glassCardStyle(DESKTOP_PALETTE.warning)}
                        >
                          <AlertTriangle size={13} className="shrink-0" />
                          <span>{linkError}</span>
                        </div>
                      )}

                      <div className="grid grid-cols-[repeat(auto-fit,minmax(190px,1fr))] gap-1.5 pt-1 text-[11.5px]">
                        {[
                          ["发起人", selectedItem.originatorName || activeDetail?.originatorUserId || ""],
                          ["发起部门", activeDetail?.originatorDeptName ?? ""],
                          ["发起时间", formatApprovalTimestamp(activeDetail?.createTimeMs ?? selectedItem.createTimeMs, referenceYear)],
                          ["完成时间", formatApprovalTimestamp(activeDetail?.finishTimeMs ?? selectedItem.endTimeMs, referenceYear)],
                          ["审批编号", activeDetail?.businessId ?? ""],
                          ["实例编号", activeDetail?.instanceId ?? selectedItem.instanceId],
                        ]
                          .filter(([, value]) => Boolean(value))
                          .map(([label, value]) => (
                            <div key={label} className="flex items-baseline gap-1.5 min-w-0">
                              <span className="shrink-0 text-slate-400">{label}</span>
                              <span
                                title={value}
                                className={`truncate select-text text-slate-200 ${
                                  label.includes("编号") ? "font-timer-mono text-[11px]" : ""
                                }`}
                              >
                                {value}
                              </span>
                            </div>
                          ))}
                      </div>
                    </div>
                  );
                })()}

                <div className="border-t border-white/[0.08]" />

                {detailError && (
                  <div
                    className="flex items-center gap-2 rounded-[9px] p-2.5 text-xs text-[#FBBF24]"
                    style={glassCardStyle(DESKTOP_PALETTE.warning)}
                  >
                    <AlertTriangle size={13} className="shrink-0" />
                    <span className="min-w-0 flex-1 break-words">详情加载失败：{detailError}</span>
                    <button
                      type="button"
                      onClick={handleRefreshDetail}
                      className={BTN_WARNING + " rounded-[7px] px-2 py-0.5 text-[11px]"}
                    >
                      重试
                    </button>
                  </div>
                )}

                {loadingDetail && !activeDetail && (
                  <div role="status" className="flex items-center gap-2 text-xs text-slate-400">
                    <RefreshCw size={13} className="animate-spin text-[#60A5FA]" />
                    <span>正在加载完整表单与审批记录…</span>
                  </div>
                )}

                {activeDetail ? (
                  <>
                    <div className="flex flex-col gap-2">
                      <h3 className="text-[13.5px] font-semibold text-[#F8FAFC]">表单内容</h3>
                      {activeDetail.formFields.length === 0 ? (
                        <p className="text-xs text-slate-400">暂无可展示的表单字段</p>
                      ) : (
                        <div className="flex flex-col gap-2">
                          {groupFormFields(activeDetail.formFields).map((group, gi) => (
                            <div
                              key={gi}
                              className={
                                group.title
                                  ? "rounded-[10px] border border-white/[0.09] bg-white/[0.04] p-2.5 flex flex-col gap-1.5"
                                  : "flex flex-col gap-1.5"
                              }
                            >
                              {group.title && (
                                <div className="text-[11.5px] font-semibold text-[#60A5FA]">
                                  {group.title}
                                </div>
                              )}
                              {group.fields.map((field) => (
                                <div key={field.id} className="flex items-start gap-2.5 text-[12.5px]">
                                  <span className="w-[112px] shrink-0 text-[12px] text-slate-400">
                                    {field.label}
                                  </span>
                                  <span className="min-w-0 flex-1 whitespace-pre-wrap break-words text-[#F8FAFC] select-text">
                                    {field.value}
                                  </span>
                                </div>
                              ))}
                            </div>
                          ))}
                        </div>
                      )}
                    </div>

                    <div className="border-t border-white/[0.08]" />

                    <div className="flex flex-col gap-2.5">
                      <div className="flex items-center gap-2">
                        <h3 className="text-[13.5px] font-semibold text-[#F8FAFC]">审批记录</h3>
                        {runningTasks.length > 0 && (
                          <span
                            className="rounded-full border px-2 py-0.5 text-[10.5px] font-semibold"
                            style={statusPillStyle(DESKTOP_PALETTE.warning)}
                          >
                            当前待处理（{runningTasks.length} 人）
                          </span>
                        )}
                      </div>
                      {activeDetail.operationRecords.length === 0 ? (
                        <p className="text-xs text-slate-400">暂无审批操作记录</p>
                      ) : (
                        <div className="flex flex-col">
                          {activeDetail.operationRecords.map((rec, idx) => {
                            const actionMeta = operationRecordMeta(rec);
                            const dotColor = toneColor(actionMeta.tone) ?? "#94A3B8";
                            const isLast = idx === activeDetail.operationRecords.length - 1;
                            return (
                              <div key={rec.id} className="flex gap-2.5">
                                <div className="flex w-2.5 shrink-0 flex-col items-center">
                                  <span
                                    className="mt-1.5 h-2 w-2 shrink-0 rounded-full"
                                    style={{ backgroundColor: dotColor }}
                                  />
                                  {!isLast && <span className="mt-1 w-px flex-1 bg-white/[0.12]" />}
                                </div>
                                <div className={`min-w-0 flex-1 ${isLast ? "" : "pb-3"}`}>
                                  <div className="flex items-center gap-2">
                                    <span className="text-[12.5px] font-semibold text-[#F8FAFC]">
                                      {rec.showName}
                                    </span>
                                    {renderStatusPill(actionMeta.label, actionMeta.tone)}
                                    {rec.dateMs !== null && (
                                      <span className="ml-auto shrink-0 text-[11px] text-slate-400">
                                        {formatApprovalTimestamp(rec.dateMs, referenceYear)}
                                      </span>
                                    )}
                                  </div>
                                  {rec.remark && (
                                    <p className="mt-1 text-xs text-slate-300 whitespace-pre-wrap break-words select-text">
                                      {rec.remark}
                                    </p>
                                  )}
                                  {rec.ccCount > 0 && (
                                    <p className="mt-1 text-[11px] text-slate-400">抄送 {rec.ccCount} 人</p>
                                  )}
                                </div>
                              </div>
                            );
                          })}
                        </div>
                      )}
                    </div>
                  </>
                ) : selectedItem.previewLines.length > 0 ? (
                  <div className="flex flex-col gap-1.5">
                    <h3 className="text-[13px] font-semibold text-[#F8FAFC]">摘要预览</h3>
                    <div className="rounded-[9px] border border-white/[0.09] bg-white/[0.04] p-2.5 space-y-1 text-xs text-slate-300 select-text">
                      {selectedItem.previewLines.map((line, idx) => (
                        <p key={idx}>{line}</p>
                      ))}
                    </div>
                  </div>
                ) : null}
              </div>
            )}
          </section>
        </div>
      </div>
    </div>
  );
}
