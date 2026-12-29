// claude/hooks/chrome-profile.mjs のテスト。フックとして起動し、プロファイルの確認が済むまで操作を拒否することを確認する
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const HOOK = fileURLToPath(new URL("../claude/hooks/chrome-profile.mjs", import.meta.url));
const dir = mkdtempSync(join(tmpdir(), "chrome-profile-test-"));
const P = "mcp__claude-in-chrome__";
let failed = 0;
let count = 0;

// 対応表と Claude Code の状態は、テスト用のファイルを読ませる（本物を読むと、テストを実行するマシンの状態で結果が変わる）
const BROWSERS = join(dir, "browsers.json");
const CLAUDE_STATE = join(dir, "claude.json");
const env = { ...process.env, CHROME_PROFILE_STATE_DIR: dir, CHROME_PROFILE_BROWSERS: BROWSERS, CHROME_PROFILE_CLAUDE_STATE: CLAUDE_STATE };
const raw = (input) => spawnSync(process.execPath, [HOOK], { input, encoding: "utf8", env });
const table = (...args) => spawnSync(process.execPath, [HOOK, ...args], { encoding: "utf8", env });
const reason = (r) => JSON.parse(r.stdout).hookSpecificOutput.permissionDecisionReason;
const check = (name, ok) => { count += 1; if (!ok) { failed += 1; console.error(`NG ${name}`); } };
// 切り替えは、実行の前と、成功したあとの 2 回フックが呼ばれる
const done = (session, tool, input = {}) => raw(JSON.stringify({ hook_event_name: "PostToolUse", session_id: session, tool_name: P + tool, tool_input: input }));
const switched = (session, tool, input = {}) => { const r = call(session, tool, input); done(session, tool, input); return r; };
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

// 最後に選ばれたブラウザが、対応表にある状態から始める
writeFileSync(BROWSERS, JSON.stringify({ "here-first": "first@example.com" }));
writeFileSync(CLAUDE_STATE, JSON.stringify({ chromeExtension: { pairedDeviceId: "here-first" } }));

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
allowed("アカウントのページを開く", call("s1", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
denied("読む前のほかのページ", call("s1", "navigate", { url: "https://example.com/" }));
denied("読む前のクリック", call("s1", "computer", { action: "left_click" }));
denied("別のタブを読んでも、確認済みにしない", call("s1", "get_page_text", { tabId: 2 }));
denied("タブを指定しないスクリーンショットでは、確認済みにしない", call("s1", "computer", { action: "screenshot" }));
denied("別のタブを読んだあとの操作", call("s1", "computer", { action: "left_click", tabId: 2 }));
allowed("アカウントのページを読む", call("s1", "get_page_text", { tabId: 1 }));
// 確認が済んだら、すべて許可する
allowed("確認後の navigate", call("s1", "navigate", { url: "https://example.com/" }));
allowed("確認後のクリック", call("s1", "computer", { action: "left_click" }));
// スクリーンショットで読んでもよい。スキームの無い URL も受け付ける
allowed("スキームの無い URL", call("s2", "navigate", { url: "myaccount.google.com", tabId: 7 }));
allowed("スクリーンショットで読む", call("s2", "computer", { action: "screenshot", tabId: 7 }));
allowed("確認後の操作", call("s2", "form_input", { ref: "x" }));
// 開いたタブが分からないと、読んだページがアカウントのページかを判定できない
denied("タブを指定せずにアカウントのページを開く", call("s5", "navigate", { url: "https://myaccount.google.com/" }));
// 確認後でも、まとめて実行する操作の中でブラウザを切り替えさせない（切り替えたあとの操作が、確認なしで実行される）
denied("browser_batch の中の switch_browser", call("s2", "browser_batch", { actions: [{ name: "switch_browser" }, { name: "navigate", input: { url: "https://example.com/" } }] }));
denied("browser_batch の中の select_browser", call("s2", "browser_batch", { actions: [{ name: "select_browser", input: { id: "x" } }] }));
allowed("切り替えを含まない browser_batch", call("s2", "browser_batch", { actions: [{ name: "navigate", input: { url: "https://example.com/" } }] }));
// 確認には期限がある（再開したセッションが、別のブラウザにつながったまま確認済みにならない）
utimesSync(join(dir, "s2"), new Date(Date.now() - 13 * 3600 * 1000), new Date(Date.now() - 13 * 3600 * 1000));
denied("期限が切れたあとの操作", call("s2", "navigate", { url: "https://example.com/" }));
// セッションごとに確認する
denied("別のセッション", call("s3", "navigate", { url: "https://example.com/" }));
// ブラウザを切り替えたら、もう一度確認させる
allowed("switch_browser", switched("s1", "switch_browser"));
denied("切り替えたあとの操作", call("s1", "navigate", { url: "https://example.com/" }));
// Chrome 以外のツールと、解釈できない入力には何もしない
allowed("Bash", call("s4", "Bash", { command: "ls" }));
allowed("ほかの MCP", call("s4", "mcp__other__navigate", { url: "https://example.com/" }));
for (const input of ["", "not json", "{}", JSON.stringify({ tool_name: P + "navigate" }), JSON.stringify({ session_id: "../x", tool_name: P + "navigate" })]) {
  allowed(`解釈できない入力: ${input}`, raw(input));
}

// このマシンの Chrome の対応表。拒否するときに、選ぶ先を示す
check("set の終了コード", table("set", "here-work", "work@example.com").status === 0);
table("set", "here-home", "home@example.com");
check("対応表のファイルの内容", JSON.parse(readFileSync(BROWSERS, "utf8"))["here-work"] === "work@example.com");
check("list の出力", table("list").stdout.includes("home@example.com\there-home"));
check("引数の誤りは終了コード 2", table("set", "only-id").status === 2);
let r = call("m1", "navigate", { url: "https://example.com/" });
denied("対応表があるときの確認前の操作", r);
check("拒否の理由に、対応表の deviceId が出る", reason(r).includes("- work@example.com: here-work"));
// 対応表にあるブラウザは、アカウントを読めば確認済みになる
allowed("対応表にあるブラウザを選ぶ", switched("m1", "select_browser", { deviceId: "here-work" }));
allowed("アカウントのページを開く", call("m1", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m1", "get_page_text", { tabId: 1 }));
allowed("対応表にあるブラウザでの操作", call("m1", "navigate", { url: "https://example.com/" }));
// 対応表に無いブラウザは、別のマシンの Chrome かもしれない。アカウントを読んだあとも、このマシンのサーバー以外の操作を拒否する
allowed("対応表に無いブラウザを選ぶ", switched("m2", "select_browser", { deviceId: "elsewhere" }));
allowed("アカウントのページを開く", call("m2", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m2", "get_page_text", { tabId: 1 }));
r = call("m2", "navigate", { url: "https://example.com/" });
denied("対応表に無いブラウザでの操作", r);
check("拒否の理由に、登録のコマンドが出る", reason(r).includes("chrome-profile.mjs set elsewhere"));
denied("対応表に無いブラウザでのクリック", call("m2", "computer", { action: "left_click", tabId: 1 }));
denied("localhost に見せかけた URL", call("m2", "navigate", { url: "https://localhost.example.com/", tabId: 1 }));
denied("このマシンのサーバーを開く前に読む", call("m2", "get_page_text", { tabId: 1 }));
denied("タブを指定せずにこのマシンのサーバーを開く", call("m2", "navigate", { url: "http://127.0.0.1:8123/word.txt" }));
allowed("このマシンのサーバーを開く", call("m2", "navigate", { url: "http://127.0.0.1:8123/word.txt", tabId: 3 }));
denied("別のタブを読む", call("m2", "get_page_text", { tabId: 1 }));
allowed("開いたページを読む", call("m2", "get_page_text", { tabId: 3 }));
denied("読んだあとのほかの操作", call("m2", "computer", { action: "left_click", tabId: 3 }));
table("set", "elsewhere", "other@example.com");
allowed("登録したあとの操作", call("m2", "navigate", { url: "https://example.com/" }));
check("forget で対応表から消える", !table("forget", "elsewhere").stdout.includes("elsewhere"));
denied("確認したあとに対応表から消されたブラウザ", call("m2", "navigate", { url: "https://example.com/" }));
// 切り替えに失敗すると PostToolUse が呼ばれない。成功を確認できるまで、対応表にあるブラウザとして扱わない
allowed("失敗する select_browser", call("m4", "select_browser", { deviceId: "here-work" }));
allowed("アカウントのページを開く", call("m4", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m4", "get_page_text", { tabId: 1 }));
r = call("m4", "navigate", { url: "https://example.com/" });
denied("切り替えを確認できていないときの操作", r);
check("拒否の理由が、切り替えのやり直しを求める", reason(r).includes("成功したことを確認できていません"));
allowed("やり直した select_browser", switched("m4", "select_browser", { deviceId: "here-work" }));
allowed("アカウントのページを開く", call("m4", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m4", "get_page_text", { tabId: 1 }));
allowed("切り替えを確認できたあとの操作", call("m4", "navigate", { url: "https://example.com/" }));
// 選んだブラウザの記録にも期限がある（期限のあとは、最後に選ばれたブラウザで判定する）
utimesSync(join(dir, "m4.device"), new Date(Date.now() - 13 * 3600 * 1000), new Date(Date.now() - 13 * 3600 * 1000));
writeFileSync(CLAUDE_STATE, JSON.stringify({ chromeExtension: { pairedDeviceId: "elsewhere" } }));
denied("選んだブラウザの記録の期限が切れた", call("m4", "navigate", { url: "https://example.com/" }));
// ブラウザを選んでいないセッションは、最後に選ばれたブラウザ（Claude Code の状態）で判定する
writeFileSync(CLAUDE_STATE, JSON.stringify({ chromeExtension: { pairedDeviceId: "elsewhere" } }));
allowed("アカウントのページを開く", call("m3", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m3", "get_page_text", { tabId: 1 }));
denied("最後に選ばれたブラウザが対応表に無い", call("m3", "navigate", { url: "https://example.com/" }));
// 本人が Chrome の画面で選んだブラウザ（switch_browser）には、対応表を求めない
allowed("switch_browser", switched("m3", "switch_browser"));
allowed("アカウントのページを開く", call("m3", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m3", "get_page_text", { tabId: 1 }));
allowed("本人が選んだブラウザでの操作", call("m3", "navigate", { url: "https://example.com/" }));

// ほかのセッションが最後に選ばれたブラウザを変えたら、どちらも対応表にあっても、もう一度確認させる
writeFileSync(CLAUDE_STATE, JSON.stringify({ chromeExtension: { pairedDeviceId: "here-work" } }));
allowed("アカウントのページを開く", call("m5", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m5", "get_page_text", { tabId: 1 }));
allowed("確認後の操作", call("m5", "navigate", { url: "https://example.com/" }));
writeFileSync(CLAUDE_STATE, JSON.stringify({ chromeExtension: { pairedDeviceId: "here-home" } }));
denied("最後に選ばれたブラウザが変わったあとの操作", call("m5", "navigate", { url: "https://example.com/" }));
// 使うブラウザが分からないときは、選ばせる
writeFileSync(CLAUDE_STATE, "{}");
allowed("アカウントのページを開く", call("m6", "navigate", { url: "https://myaccount.google.com/", tabId: 1 }));
allowed("アカウントのページを読む", call("m6", "get_page_text", { tabId: 1 }));
r = call("m6", "navigate", { url: "https://example.com/" });
denied("使うブラウザが分からないときの操作", r);
check("拒否の理由が、ブラウザの選択を求める", reason(r).includes("使うブラウザが分かりません"));
// 読めない対応表を、空の表で上書きしない
writeFileSync(BROWSERS, "{ broken");
check("読めない対応表の set は失敗する", table("set", "x", "x@example.com").status === 1);
check("読めない対応表はそのまま残る", readFileSync(BROWSERS, "utf8") === "{ broken");

rmSync(dir, { recursive: true, force: true });
if (failed) process.exit(1);
console.log(`Chrome のプロファイルの確認: ${count} 件`);
