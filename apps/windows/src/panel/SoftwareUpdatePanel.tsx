import { getVersion } from "@tauri-apps/api/app";
import { AlertTriangle, CheckCircle2, Download, ExternalLink, RefreshCw } from "lucide-react";
import { useEffect, useState } from "react";
import { version as previewVersion } from "../../src-tauri/tauri.conf.json";
import {
  installUpdate,
  isTauriRuntime,
  openExternalUrl,
  subscribeUpdateProgress,
  updateRuntimeInfo,
  type UpdateProgressEvent,
  type UpdateRuntimeInfo,
} from "../bridge/client";
import {
  BRAND_ICON_STYLE,
  BTN_PROMINENT,
  BTN_SECONDARY,
  DESKTOP_COLORS,
  DESKTOP_PALETTE,
  glassCardStyle,
  statusPillStyle,
} from "../skins/desktopTheme";
import {
  RELEASES_URL,
  checkForUpdate,
  formatBytes,
  formatEditionLabel,
  formatReleaseDate,
  parseReleaseNotes,
  type UpdateRelease,
} from "../updates";

type UpdateResult =
  | { kind: "idle" | "upToDate" | "failed" }
  | { kind: "available"; release: UpdateRelease };

interface Props {
  active: boolean;
  installing: boolean;
  setInstalling: (value: boolean) => void;
  embedded?: boolean;
}

function formatCheckedTime(date: Date): string {
  const hours = String(date.getHours()).padStart(2, "0");
  const minutes = String(date.getMinutes()).padStart(2, "0");
  return `${hours}:${minutes}`;
}

function progressSummary(progress: UpdateProgressEvent | null): {
  label: string;
  detail: string | null;
  ratio: number | null;
} {
  if (!progress || progress.phase === "checking") {
    return { label: "正在获取更新清单…", detail: null, ratio: null };
  }
  if (progress.phase === "downloading") {
    if (progress.totalBytes && progress.totalBytes > 0) {
      const ratio = Math.min(1, Math.max(0, progress.downloadedBytes / progress.totalBytes));
      const percent = Math.round(ratio * 100);
      return {
        label: "正在下载安装包…",
        detail: `${percent}% · ${formatBytes(progress.downloadedBytes)} / ${formatBytes(progress.totalBytes)}`,
        ratio,
      };
    }
    if (progress.downloadedBytes > 0) {
      return {
        label: "正在下载安装包…",
        detail: formatBytes(progress.downloadedBytes),
        ratio: null,
      };
    }
    return { label: "正在连接并准备下载…", detail: null, ratio: null };
  }
  if (progress.phase === "verifying") {
    return { label: "正在校验安装包签名与完整性…", detail: null, ratio: null };
  }
  return { label: "校验通过，正在启动安装程序…", detail: null, ratio: null };
}

export function SoftwareUpdatePanel({ active, installing, setInstalling, embedded = false }: Props) {
  const palette = DESKTOP_PALETTE;
  const [version, setVersion] = useState<string | null | undefined>(isTauriRuntime ? undefined : previewVersion);
  const [runtimeInfo, setRuntimeInfo] = useState<UpdateRuntimeInfo | null>(null);
  const [checking, setChecking] = useState(false);
  const [result, setResult] = useState<UpdateResult>({ kind: "idle" });
  const [lastCheckedAt, setLastCheckedAt] = useState<string | null>(null);
  const [progress, setProgress] = useState<UpdateProgressEvent | null>(null);
  const [error, setError] = useState("");

  useEffect(() => {
    if (isTauriRuntime) {
      getVersion().then(setVersion, () => setVersion(null));
    }
    updateRuntimeInfo().then(setRuntimeInfo, () => {
      setRuntimeInfo({ arch: "x64", bundledDws: null, edition: null, updaterConfigured: false });
    });
  }, []);

  function openUrl(url: string) {
    setError("");
    openExternalUrl(url).catch(() => setError("无法打开下载页面，请重试。"));
  }

  async function check() {
    if (!version || checking || installing) return;
    setChecking(true);
    setError("");
    try {
      const info = runtimeInfo ?? (await updateRuntimeInfo());
      setRuntimeInfo(info);
      const release = await checkForUpdate(version, info.edition);
      setResult(release ? { kind: "available", release } : { kind: "upToDate" });
      setLastCheckedAt(formatCheckedTime(new Date()));
    } catch {
      setResult({ kind: "failed" });
    } finally {
      setChecking(false);
    }
  }

  async function install() {
    if (result.kind !== "available" || installing || checking || !result.release.canInstall) return;
    setError("");
    setProgress({ phase: "checking", downloadedBytes: 0, totalBytes: null });
    setInstalling(true);
    const stopListening = await subscribeUpdateProgress(event => {
      setProgress(prev => {
        if (!prev) return event;
        const rank = { checking: 0, downloading: 1, verifying: 2, installing: 3 };
        if (rank[event.phase] < rank[prev.phase]) return prev;
        return event;
      });
    });
    try {
      await installUpdate(result.release.version);
    } catch (reason) {
      setError(typeof reason === "string" && reason.trim() ? reason : "更新失败，请重试或手动下载。");
      setProgress(null);
    } finally {
      stopListening();
      setInstalling(false);
    }
  }

  const environmentLabel = runtimeInfo ? formatEditionLabel(runtimeInfo) : "正在读取运行环境…";
  const progressInfo = progressSummary(progress);

  const cardContent = (
    <div
      className={embedded ? "w-full rounded-[15px] p-4 text-[13px]" : "mt-1 w-full max-w-[600px] rounded-[15px] p-4 text-[13px]"}
      style={glassCardStyle()}
    >
      {embedded && (
        <div className="mb-3 flex items-center gap-2 text-[13.5px] font-semibold text-[#F8FAFC]">
          <Download size={14} className="text-[#60A5FA]" aria-hidden="true" />
          <span>版本与更新</span>
        </div>
      )}
      <div className="flex flex-wrap items-center justify-between gap-3">
          <div className="min-w-0">
            <p className="text-[15px] font-semibold text-[#F8FAFC]">
              {version ? `当前版本 ${version}` : version === undefined ? "正在读取版本…" : "当前版本未知"}
            </p>
            <p className="mt-0.5 text-xs text-slate-400">
              {environmentLabel}
              {lastCheckedAt ? ` · 上次检查 ${lastCheckedAt}` : ""}
            </p>
          </div>
          <button
            type="button"
            disabled={!version || checking || installing}
            onClick={check}
            className={`${BTN_SECONDARY} inline-flex items-center gap-1.5 rounded-[8px] px-3 py-1.5 text-xs`}
          >
            <RefreshCw size={13} className={checking ? "motion-safe:animate-spin" : ""} aria-hidden="true" />
            {checking ? "正在检查…" : "检查更新"}
          </button>
        </div>

        <div className="mt-3.5 border-t border-white/[0.08] pt-3.5">
          {checking && result.kind !== "idle" && (
            <div role="status" className="mb-3 flex items-center gap-1.5 text-xs text-slate-300/85">
              <RefreshCw size={12} className="motion-safe:animate-spin" aria-hidden="true" />
              <span>正在检查最新版本…</span>
            </div>
          )}

          {result.kind === "idle" && (
            <div className="flex flex-wrap items-center justify-between gap-3">
              <p role="status" className="text-[13px] text-slate-300/85">
                {checking ? "正在联系 GitHub Releases 检查更新…" : "将自动匹配当前系统架构与 DWS 版本。"}
              </p>
              <button
                type="button"
                disabled={installing}
                onClick={() => openUrl(RELEASES_URL)}
                className={`${BTN_SECONDARY} inline-flex items-center gap-1 rounded-[8px] px-2.5 py-1.5 text-xs`}
              >
                发布页
                <ExternalLink size={12} aria-hidden="true" />
              </button>
            </div>
          )}

          {result.kind === "upToDate" && (
            <div className="flex flex-wrap items-center justify-between gap-3">
              <p role="status" className="flex items-center gap-2 text-[13px] font-medium text-[#F8FAFC]">
                <CheckCircle2 size={15} className="shrink-0" style={{ color: palette.success }} aria-hidden="true" />
                <span>已是最新版本</span>
              </p>
              <button
                type="button"
                disabled={installing}
                onClick={() => openUrl(RELEASES_URL)}
                className={`${BTN_SECONDARY} inline-flex items-center gap-1 rounded-[8px] px-2.5 py-1.5 text-xs`}
              >
                发布页
                <ExternalLink size={12} aria-hidden="true" />
              </button>
            </div>
          )}

          {result.kind === "failed" && (
            <div
              className="flex flex-wrap items-center justify-between gap-3 rounded-[11px] px-3 py-2.5"
              style={glassCardStyle(palette.warning)}
            >
              <p role="alert" className="flex items-center gap-2 text-[12.5px]" style={{ color: palette.warning }}>
                <AlertTriangle size={15} className="shrink-0" aria-hidden="true" />
                <span>检查更新失败，请检查网络或代理设置后重试。</span>
              </p>
              <button
                type="button"
                disabled={installing}
                onClick={() => openUrl(RELEASES_URL)}
                className={`${BTN_SECONDARY} inline-flex items-center gap-1 rounded-[8px] px-2.5 py-1 text-xs`}
              >
                前往发布页
                <ExternalLink size={12} aria-hidden="true" />
              </button>
            </div>
          )}

          {result.kind === "available" && (() => {
            const release = result.release;
            const releaseDate = formatReleaseDate(release.publishedAt);
            const metaParts = [
              releaseDate,
              release.assetSize != null ? formatBytes(release.assetSize) : null,
            ].filter((part): part is string => Boolean(part));
            const noteLines = parseReleaseNotes(release.notes);

            return (
              <div>
                <div className="flex flex-wrap items-center justify-between gap-3">
                  <div className="min-w-0">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="text-[14px] font-semibold text-[#F8FAFC]">发现新版本</span>
                      <span
                        className="rounded-full px-2 py-0.5 text-[11px] font-semibold leading-tight"
                        style={statusPillStyle(DESKTOP_COLORS.brandBright)}
                      >
                        v{release.version}
                      </span>
                    </div>
                    {metaParts.length > 0 && (
                      <p className="mt-1 text-[11.5px] text-slate-400">{metaParts.join(" · ")}</p>
                    )}
                  </div>

                  {!installing && (
                    <div className="flex items-center gap-2">
                      {release.canInstall ? (
                        <>
                          <button
                            type="button"
                            disabled={checking}
                            onClick={() => openUrl(release.url)}
                            className={`${BTN_SECONDARY} inline-flex items-center gap-1 rounded-[8px] px-2.5 py-1.5 text-xs`}
                          >
                            手动下载
                            <ExternalLink size={12} aria-hidden="true" />
                          </button>
                          <button
                            type="button"
                            disabled={checking}
                            onClick={install}
                            className={`${BTN_PROMINENT} rounded-[8px] px-3 py-1.5 text-xs`}
                          >
                            更新并重启
                          </button>
                        </>
                      ) : (
                        <button
                          type="button"
                          onClick={() => openUrl(release.url)}
                          className={`${BTN_PROMINENT} inline-flex items-center gap-1 rounded-[8px] px-3 py-1.5 text-xs`}
                        >
                          前往发布页手动下载
                          <ExternalLink size={12} aria-hidden="true" />
                        </button>
                      )}
                    </div>
                  )}
                </div>

                {!installing && !release.canInstall && (
                  <p className="mt-2.5 rounded-[10px] border border-white/[0.08] bg-white/[0.035] px-3 py-2 text-[12px] text-slate-300/85">
                    {runtimeInfo && !runtimeInfo.updaterConfigured
                      ? "当前安装包未启用在线更新签名校验，请前往发布页手动下载对应版本。"
                      : "未在本次发布中匹配到适合当前架构与 DWS 版本的在线更新包，请前往发布页手动下载。"}
                  </p>
                )}

                {installing && (
                  <div className="mt-3 rounded-[11px] border border-white/[0.09] bg-white/[0.04] p-3">
                    <div role="status" className="flex flex-wrap items-center justify-between gap-2 text-xs">
                      <span className="font-medium text-[#F8FAFC]">{progressInfo.label}</span>
                      {progressInfo.detail && (
                        <span className="text-slate-300/90">{progressInfo.detail}</span>
                      )}
                    </div>
                    <div className="mt-2 h-1.5 w-full overflow-hidden rounded-full bg-white/[0.10]">
                      {progressInfo.ratio != null ? (
                        <div
                          className="h-full w-full origin-left rounded-full bg-gradient-to-r from-[#0A84FF] to-[#60A5FA] transition-transform duration-150 ease-out"
                          style={{ transform: `scaleX(${progressInfo.ratio})` }}
                        />
                      ) : (
                        <div className="update-indeterminate h-full rounded-full bg-gradient-to-r from-[#0A84FF] to-[#60A5FA]" />
                      )}
                    </div>
                    <p className="mt-2 text-[11.5px] text-slate-400">
                      更新期间请勿关闭窗口，完成后将自动重启。
                    </p>
                  </div>
                )}

                {noteLines.length > 0 && (
                  <div className="mt-3.5">
                    <p className="mb-1.5 text-[11.5px] font-semibold text-slate-400">更新说明</p>
                    <div className="dingtick-scroll max-h-56 space-y-1 overflow-auto rounded-[10px] border border-white/[0.08] bg-black/20 px-3 py-2.5 text-[12.5px] leading-relaxed text-slate-200/90 select-text">
                      {noteLines.map((line, index) => {
                        if (line.kind === "heading") {
                          return (
                            <p key={index} className="pt-1 text-[12px] font-semibold text-[#F8FAFC] first:pt-0">
                              {line.text}
                            </p>
                          );
                        }
                        if (line.kind === "bullet") {
                          return (
                            <p key={index} className="flex gap-2">
                              <span aria-hidden="true" className="text-[#60A5FA]">•</span>
                              <span>{line.text}</span>
                            </p>
                          );
                        }
                        return <p key={index}>{line.text}</p>;
                      })}
                    </div>
                  </div>
                )}
              </div>
            );
          })()}

          {error && (
            <div
              role="alert"
              className="mt-3 flex items-center gap-2 rounded-[11px] px-3 py-2 text-[12.5px]"
              style={{ ...glassCardStyle(palette.warning), color: palette.warning }}
            >
              <AlertTriangle size={14} className="shrink-0" aria-hidden="true" />
              <span>{error}</span>
            </div>
          )}
      </div>
    </div>
  );

  if (embedded) return cardContent;

  return (
    <section
      hidden={!active}
      aria-labelledby="software-update-title"
      className="flex h-full flex-col gap-2.5 overflow-auto px-3.5 pt-2.5 pb-3 tabular-nums"
    >
      <header className="flex shrink-0 items-center gap-2.5">
        <span
          className="grid h-[28px] w-[28px] shrink-0 place-items-center rounded-[8px] text-white"
          style={BRAND_ICON_STYLE}
        >
          <Download size={14} aria-hidden="true" />
        </span>
        <h1 id="software-update-title" className="min-w-0 flex-1 truncate text-[17px] font-bold leading-tight text-[#F8FAFC]">
          软件更新
        </h1>
      </header>
      {cardContent}
    </section>
  );
}
