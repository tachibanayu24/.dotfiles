// Claude Code の PreToolUse フック。Claude in Chrome の最初の操作の前に、Chrome のプロファイルを確認させる。
// 仕事用と個人用のプロファイルがあり、取り違えると別のアカウントでページを開いたり書き込んだりしてしまう。
// セッションごとに、次の順で状態を進める。確認が済むまで、ほかのページの操作は拒否する。
//   未確認 → https://myaccount.google.com/ を開く → そのページを読む → 確認済み
// ブラウザを切り替えたら、未確認に戻す。フックが強制するのはアカウントを読むところまでで、話題に合うかどうかは Claude が判断する。
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const PREFIX = "mcp__claude-in-chrome__";
const ACCOUNT_HOST = "myaccount.google.com";
// プロファイルの確認そのものに必要なツール。確認の前でも許可する
const ALWAYS = new Set(["tabs_context_mcp", "tabs_create_mcp", "tabs_close_mcp", "list_connected_browsers"]);
const SWITCH = new Set(["select_browser", "switch_browser"]);
// アカウントのページを読んだとみなすツール
const READ = new Set(["get_page_text", "read_page", "find"]);

const isAccountPage = (url) => {
  try {
    return new URL(/^[a-z]+:\/\//i.test(url) ? url : `https://${url}`).hostname === ACCOUNT_HOST;
  } catch {
    return false;
  }
};

const deny = (reason) => console.log(JSON.stringify({
  hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason },
}));

try {
  const { session_id: session, tool_name: name = "", tool_input: input = {} } = JSON.parse(readFileSync(0, "utf8"));
  if (name.startsWith(PREFIX) && /^[\w-]+$/.test(session ?? "")) {
    const tool = name.slice(PREFIX.length);
    const dir = process.env.CHROME_PROFILE_STATE_DIR ?? join(tmpdir(), "claude-chrome-profile");
    const file = join(dir, session);
    const state = existsSync(file) ? readFileSync(file, "utf8").trim() : "";
    const set = (next) => { mkdirSync(dir, { recursive: true }); writeFileSync(file, next); };
    const reads = READ.has(tool) || (tool === "computer" && input.action === "screenshot");

    if (SWITCH.has(tool)) rmSync(file, { force: true });
    else if (state === "verified" || ALWAYS.has(tool)) { /* 許可する */ }
    else if (tool === "navigate" && isAccountPage(input.url ?? "")) set("opened");
    else if (state === "opened" && reads) set("verified");
    else if (state === "opened") {
      deny("Chrome のプロファイルを確認している途中です（このツールは実行していません）。開いた https://myaccount.google.com/ のページを get_page_text かスクリーンショットで読み、ログインしている Google アカウントが話題（仕事か個人か）に合っていることを確認してください。合っていなければ操作せず、switch_browser でブラウザを切り替えてください。");
    } else {
      deny("Chrome のプロファイルをまだ確認していません（このツールは実行していません）。先に navigate で https://myaccount.google.com/ を開き、ログインしている Google アカウントを読んで、話題（仕事か個人か）に合っていることを確認してください。合っていなければ操作せず、switch_browser でブラウザを切り替えてください。確認はセッションで 1 回です。");
    }
  }
} catch {
  // 入力を解釈できないときは何もせず、ツールの実行を妨げない
}
