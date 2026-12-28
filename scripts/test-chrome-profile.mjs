// claude/hooks/chrome-profile.mjs のテスト。フックとして起動し、プロファイルの確認が済むまで操作を拒否することを確認する
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const HOOK = fileURLToPath(new URL("../claude/hooks/chrome-profile.mjs", import.meta.url));
const dir = mkdtempSync(join(tmpdir(), "chrome-profile-test-"));
const P = "mcp__claude-in-chrome__";
let failed = 0;
let count = 0;

const raw = (input) => spawnSync(process.execPath, [HOOK], { input, encoding: "utf8", env: { ...process.env, CHROME_PROFILE_STATE_DIR: dir } });
const call = (session, tool, input = {}) => raw(JSON.stringify({ session_id: session, tool_name: tool === "Bash" || tool.startsWith("mcp__") ? tool : P + tool, tool_input: input }));
const expect = (name, r, denied) => {
  count += 1;
  const out = r.stdout ? JSON.parse(r.stdout).hookSpecificOutput : null;
  const ok = r.status === 0 && (denied ? out?.permissionDecision === "deny" && out.permissionDecisionReason.includes("myaccount.google.com") : r.stdout === "");
  if (ok) return;
  failed += 1;
  console.error(`NG ${name}\n   exit=${r.status} out=${r.stdout} err=${r.stderr}`);
};
const denied = (name, r) => expect(`拒否するはず: ${name}`, r, true);
const allowed = (name, r) => expect(`許可するはず: ${name}`, r, false);

// 確認の前は、ページの操作を拒否する
denied("確認前の navigate", call("s1", "navigate", { url: "https://example.com/" }));
denied("確認前の get_page_text", call("s1", "get_page_text", { tabId: 1 }));
denied("確認前のクリック", call("s1", "computer", { action: "left_click" }));
denied("確認前の javascript_tool", call("s1", "javascript_tool", { text: "1" }));
denied("アカウントのページに見せかけた URL", call("s1", "navigate", { url: "https://myaccount.google.com.example.com/" }));
denied("クエリにだけホスト名がある URL", call("s1", "navigate", { url: "https://example.com/?u=myaccount.google.com" }));
// 確認に必要なツールは、確認の前でも許可する
allowed("tabs_context_mcp", call("s1", "tabs_context_mcp", { createIfEmpty: true }));
allowed("tabs_create_mcp", call("s1", "tabs_create_mcp"));
allowed("list_connected_browsers", call("s1", "list_connected_browsers"));
// アカウントのページを開いただけでは、確認済みにしない
allowed("アカウントのページを開く", call("s1", "navigate", { url: "https://myaccount.google.com/" }));
denied("読む前のほかのページ", call("s1", "navigate", { url: "https://example.com/" }));
denied("読む前のクリック", call("s1", "computer", { action: "left_click" }));
allowed("アカウントのページを読む", call("s1", "get_page_text", { tabId: 1 }));
// 確認が済んだら、すべて許可する
allowed("確認後の navigate", call("s1", "navigate", { url: "https://example.com/" }));
allowed("確認後のクリック", call("s1", "computer", { action: "left_click" }));
// スクリーンショットで読んでもよい。スキームの無い URL も受け付ける
allowed("スキームの無い URL", call("s2", "navigate", { url: "myaccount.google.com" }));
allowed("スクリーンショットで読む", call("s2", "computer", { action: "screenshot" }));
allowed("確認後の操作", call("s2", "form_input", { ref: "x" }));
// セッションごとに確認する
denied("別のセッション", call("s3", "navigate", { url: "https://example.com/" }));
// ブラウザを切り替えたら、もう一度確認させる
allowed("switch_browser", call("s1", "switch_browser"));
denied("切り替えたあとの操作", call("s1", "navigate", { url: "https://example.com/" }));
// Chrome 以外のツールと、解釈できない入力には何もしない
allowed("Bash", call("s4", "Bash", { command: "ls" }));
allowed("ほかの MCP", call("s4", "mcp__other__navigate", { url: "https://example.com/" }));
for (const input of ["", "not json", "{}", JSON.stringify({ tool_name: P + "navigate" }), JSON.stringify({ session_id: "../x", tool_name: P + "navigate" })]) {
  allowed(`解釈できない入力: ${input}`, raw(input));
}

rmSync(dir, { recursive: true, force: true });
if (failed) process.exit(1);
console.log(`Chrome のプロファイルの確認: ${count} 件`);
