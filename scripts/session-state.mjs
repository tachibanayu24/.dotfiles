// agent-board の代わりに、このリポジトリの Stop フックで手番終了後の状態を判定します。
import { mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { shouldForward } from "../claude/hooks/cmux-stop.mjs";

const now = 1_800_000_000;
Date.now = () => now * 1000;
const root = mkdtempSync(join(tmpdir(), "session-state-"));

function phase({ turn, background, recordAgeSeconds }, index) {
  const path = join(root, String(index));
  if (recordAgeSeconds) {
    const dir = join(path, "subagents");
    mkdirSync(dir, { recursive: true });
    recordAgeSeconds.forEach((age, i) => {
      const base = join(dir, `agent-${i}`);
      writeFileSync(base + ".meta.json", "{}");
      writeFileSync(base + ".jsonl", "");
      utimesSync(base + ".jsonl", now - age, now - age);
    });
  }
  // 本体が実行中か返事待ちなら Stop は届きません。
  if (turn === "running") return "busy";
  if (turn === "waiting") return "waiting";
  const background_tasks = background.map(type => ({ type, status: "running" }));
  return shouldForward("claude", { transcript_path: path + ".jsonl", background_tasks }) ? "idle" : "busy";
}

try {
  console.log(JSON.stringify(JSON.parse(readFileSync(0, "utf8")).map(phase)));
} finally {
  rmSync(root, { recursive: true, force: true });
}
