const repository = "whrun2021/DingTick";
export const RELEASES_URL = `https://github.com/${repository}/releases`;

export interface UpdateRelease {
  version: string;
  url: string;
  canInstall: boolean;
  publishedAt: string | null;
  notes: string;
  assetSize: number | null;
}

export interface ReleaseNoteLine {
  kind: "heading" | "bullet" | "text";
  text: string;
}

function versionComponents(version: string): number[] {
  const match = /^v?([0-9]+\.[0-9]+\.[0-9]+)$/.exec(version);
  if (!match) throw new Error("版本号格式无效");
  const components = match[1].split(".").map(Number);
  if (!components.every(Number.isSafeInteger)) throw new Error("版本号超出范围");
  return components;
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${Math.round(bytes)} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function formatReleaseDate(iso: string | null): string | null {
  if (!iso) return null;
  const parsed = Date.parse(iso);
  if (!Number.isFinite(parsed)) return null;
  return new Date(parsed).toISOString().slice(0, 10);
}

export function formatEditionLabel(info: { arch: string; bundledDws: boolean | null }): string {
  const normalized = info.arch === "x86_64" ? "x64" : info.arch === "aarch64" ? "arm64" : info.arch;
  const base = normalized ? `Windows ${normalized}` : "Windows";
  if (info.bundledDws === true) return `${base} · 内置 DWS`;
  if (info.bundledDws === false) return `${base} · 不含 DWS`;
  return base;
}

function cleanInlineMarkdown(input: string): string {
  return input
    .replace(/\[([^\]]+)\]\((?:https?:\/\/|mailto:|#)[^)]*\)/gi, "$1")
    .replace(/\*\*([^*]+)\*\*/g, "$1")
    .replace(/__([^_]+)__/g, "$1")
    .replace(/`([^`]+)`/g, "$1")
    .replace(/\s+/g, " ")
    .trim();
}

export function parseReleaseNotes(markdown: string): ReleaseNoteLine[] {
  const lines: ReleaseNoteLine[] = [];
  for (const raw of markdown.replace(/\r\n?/g, "\n").split("\n")) {
    const trimmed = raw.trim();
    if (!trimmed || /^[-*_]{3,}$/.test(trimmed) || trimmed.startsWith("```")) continue;
    const heading = /^#{1,6}\s+(.*)$/.exec(trimmed);
    if (heading) {
      const text = cleanInlineMarkdown(heading[1]);
      if (text) lines.push({ kind: "heading", text });
      continue;
    }
    const bullet = /^(?:[-*+]|\d+\.)\s+(.*)$/.exec(trimmed);
    if (bullet) {
      const text = cleanInlineMarkdown(bullet[1]);
      if (text) lines.push({ kind: "bullet", text });
      continue;
    }
    const text = cleanInlineMarkdown(trimmed);
    if (text) lines.push({ kind: "text", text });
  }
  return lines;
}

export async function checkForUpdate(currentVersion: string, edition?: string | null): Promise<UpdateRelease | null> {
  const current = versionComponents(currentVersion);
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 10_000);
  try {
    const response = await fetch(`https://api.github.com/repos/${repository}/releases/latest`, {
      cache: "no-cache",
      credentials: "omit",
      headers: { Accept: "application/vnd.github+json" },
      signal: controller.signal,
    });
    if (!response.ok) throw new Error(`GitHub Releases 请求失败 (${response.status})`);

    const {
      tag_name: tag,
      assets,
      published_at: publishedAt,
      body,
    }: {
      tag_name: unknown;
      published_at?: unknown;
      body?: unknown;
      assets?: { name: string; size?: unknown }[];
    } = await response.json();
    if (typeof tag !== "string") throw new Error("发布版本缺少标签");
    const latest = versionComponents(tag);
    for (const [index, component] of latest.entries()) {
      if (component === current[index]) continue;
      if (component < current[index]) return null;
      const version = latest.join(".");
      const names = new Set(assets?.map(asset => asset.name));
      const assetName = edition ? `DingTick-${tag}-windows-x64-${edition}-setup.exe` : null;
      const matchedAsset = assetName ? assets?.find(asset => asset.name === assetName) : undefined;
      const assetSize = typeof matchedAsset?.size === "number"
        && Number.isSafeInteger(matchedAsset.size)
        && matchedAsset.size > 0
        ? matchedAsset.size
        : null;
      return {
        version,
        url: `https://github.com/${repository}/releases/tag/${encodeURIComponent(tag)}`,
        canInstall: !!edition && tag === `v${version}`
          && names.has(`windows-x64-${edition}.json`)
          && !!assetName && names.has(assetName),
        publishedAt: typeof publishedAt === "string" ? publishedAt : null,
        notes: typeof body === "string" ? body : "",
        assetSize,
      };
    }
    return null;
  } finally {
    clearTimeout(timeout);
  }
}
