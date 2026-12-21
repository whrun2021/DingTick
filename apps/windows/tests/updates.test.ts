import assert from "node:assert/strict";
import test from "node:test";
import {
  RELEASES_URL,
  checkForUpdate,
  formatBytes,
  formatEditionLabel,
  formatReleaseDate,
  parseReleaseNotes,
} from "../src/updates.ts";

test("RELEASES_URL points to DingTick GitHub releases", () => {
  assert.equal(RELEASES_URL, "https://github.com/whrun2021/DingTick/releases");
});

test("formatBytes formats bytes, kilobytes, and megabytes", () => {
  assert.equal(formatBytes(0), "0 B");
  assert.equal(formatBytes(-12), "0 B");
  assert.equal(formatBytes(512), "512 B");
  assert.equal(formatBytes(2048), "2 KB");
  assert.equal(formatBytes(512 * 1024), "512 KB");
  assert.equal(formatBytes(19.5 * 1024 * 1024), "19.5 MB");
});

test("formatReleaseDate normalizes ISO timestamps to YYYY-MM-DD", () => {
  assert.equal(formatReleaseDate(null), null);
  assert.equal(formatReleaseDate(""), null);
  assert.equal(formatReleaseDate("invalid"), null);
  assert.equal(formatReleaseDate("2026-12-21T10:30:00Z"), "2026-12-21");
  assert.equal(formatReleaseDate("2026-12-21T10:30:00.123Z"), "2026-12-21");
});

test("formatEditionLabel maps arch and DWS bundling state", () => {
  assert.equal(formatEditionLabel({ arch: "x86_64", bundledDws: true }), "Windows x64 · 内置 DWS");
  assert.equal(formatEditionLabel({ arch: "x64", bundledDws: false }), "Windows x64 · 不含 DWS");
  assert.equal(formatEditionLabel({ arch: "aarch64", bundledDws: null }), "Windows arm64");
  assert.equal(formatEditionLabel({ arch: "", bundledDws: null }), "Windows");
});

test("parseReleaseNotes sanitizes markdown into structured plain text lines", () => {
  const input = [
    "## 更新内容",
    "- **新增** [软件更新](https://example.com) 进度条",
    "* 修复 `dws.exe` 匹配问题",
    "1. 优化 __无障碍__ 提示",
    "---",
    "```bash",
    "```",
    "纯文本说明",
  ].join("\n");

  assert.deepEqual(parseReleaseNotes(input), [
    { kind: "heading", text: "更新内容" },
    { kind: "bullet", text: "新增 软件更新 进度条" },
    { kind: "bullet", text: "修复 dws.exe 匹配问题" },
    { kind: "bullet", text: "优化 无障碍 提示" },
    { kind: "text", text: "纯文本说明" },
  ]);
});

test("checkForUpdate parses release metadata and computes canInstall", async () => {
  const originalFetch = globalThis.fetch;
  try {
    globalThis.fetch = async () =>
      new Response(
        JSON.stringify({
          tag_name: "v0.8.0",
          published_at: "2026-12-21T08:00:00Z",
          body: "## 亮点\n- 支持实时下载进度",
          assets: [
            { name: "windows-x64-with-dws.json", size: 420 },
            { name: "DingTick-v0.8.0-windows-x64-with-dws-setup.exe", size: 20_447_232 },
          ],
        }),
        { status: 200, headers: { "Content-Type": "application/json" } }
      );

    const matched = await checkForUpdate("0.7.0", "with-dws");
    assert.deepEqual(matched, {
      version: "0.8.0",
      url: "https://github.com/whrun2021/DingTick/releases/tag/v0.8.0",
      canInstall: true,
      publishedAt: "2026-12-21T08:00:00Z",
      notes: "## 亮点\n- 支持实时下载进度",
      assetSize: 20_447_232,
    });

    const missingEdition = await checkForUpdate("0.7.0", "without-dws");
    assert.equal(missingEdition?.canInstall, false);
    assert.equal(missingEdition?.assetSize, null);
    assert.equal(missingEdition?.publishedAt, "2026-12-21T08:00:00Z");

    const upToDate = await checkForUpdate("0.8.0", "with-dws");
    assert.equal(upToDate, null);

    const ahead = await checkForUpdate("0.9.0", "with-dws");
    assert.equal(ahead, null);
  } finally {
    globalThis.fetch = originalFetch;
  }
});
