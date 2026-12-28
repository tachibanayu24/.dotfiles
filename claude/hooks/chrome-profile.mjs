// Claude Code の PreToolUse フック。Claude in Chrome の最初の操作の前に、Chrome のプロファイルを確認させる。
// 仕事用と個人用のプロファイルがあり、取り違えると別のアカウントでページを開いたり書き込んだりしてしまう。
// セッションごとに、次の順で状態を進める。確認が済むまで、ほかのページの操作は拒否する。
//   未確認 → タブを指定して https://myaccount.google.com/ を開く → 同じタブを読む → 確認済み
// ブラウザを切り替えたら、未確認に戻す。確認は VALID_HOURS 時間で期限が切れる（再開したセッションは、別のブラウザにつながっていることがある）。
// 判定するのはツールの実行前なので、ページを開けたか、読めたかは確かめていない。フックが強制するのはアカウントを読むところまでで、話題に合うかどうかは Claude が判断する。
import { mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const PREFIX = "mcp__claude-in-chrome__";
const ACCOUNT_HOST = "myaccount.google.com";
// プロファイルの確認そのものに必要なツール。確認の前でも許可する
const ALWAYS = new Set(["tabs_context_mcp", "tabs_create_mcp", "tabs_close_mcp", "list_connected_browsers"]);
const SWITCH = new Set(["select_browser", "switch_browser"]);
// アカウントのページを読んだとみなすツール
const READ = new Set(["get_page_text", "read_page", "find"]);
const VALID_HOURS = 12;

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
    // 状態は「verified」か「opened:<アカウントのページを開いたタブの id>」。ファイルが無いか、期限が切れていれば未確認
    const fresh = Date.now() - (statSync(file, { throwIfNoEntry: false })?.mtimeMs ?? 0) < VALID_HOURS * 3600 * 1000;
    const state = fresh ? readFileSync(file, "utf8").trim() : "";
    const set = (next) => { mkdirSync(dir, { recursive: true }); writeFileSync(file, next); };
    const reads = READ.has(tool) || (tool === "computer" && input.action === "screenshot");
    const tab = input.tabId == null ? "" : String(input.tabId);
    // まとめて実行する操作の中の切り替えは、このフックからは個別に判定できない
    const switchesInside = tool === "browser_batch" && [...SWITCH].some((one) => JSON.stringify(input).includes(one));

    if (SWITCH.has(tool)) rmSync(file, { force: true });
    else if (switchesInside) {
      deny("browser_batch の中ではブラウザを切り替えられません（このツールは実行していません）。switch_browser か select_browser を単独で呼び出し、切り替えたあとに https://myaccount.google.com/ で Chrome のプロファイルを確認してください。");
    } else if (state === "verified" || ALWAYS.has(tool)) { /* 許可する */ }
    else if (tool === "navigate" && isAccountPage(input.url ?? "") && tab) set(`opened:${tab}`);
    else if (tool === "navigate" && isAccountPage(input.url ?? "")) {
      deny("Chrome のプロファイルの確認では、タブを指定してください（このツールは実行していません）。tabs_context_mcp か tabs_create_mcp でタブの id を取得し、navigate に tabId を付けて https://myaccount.google.com/ を開いてください。");
    } else if (state.startsWith("opened:") && reads && tab === state.slice("opened:".length)) set("verified");
    else if (state.startsWith("opened:")) {
      deny(`Chrome のプロファイルを確認している途中です（このツールは実行していません）。https://myaccount.google.com/ を開いたタブ（tabId: ${state.slice("opened:".length)}）を、同じ tabId を付けた get_page_text かスクリーンショットで読み、ログインしている Google アカウントが話題（仕事か個人か）に合っていることを確認してください。合っていなければ操作せず、switch_browser でブラウザを切り替えてください。`);
    } else {
      deny("Chrome のプロファイルをまだ確認していません（このツールは実行していません）。先に、tabId を付けた navigate で https://myaccount.google.com/ を開き、同じタブを読んで、ログインしている Google アカウントが話題（仕事か個人か）に合っていることを確認してください。合っていなければ操作せず、switch_browser でブラウザを切り替えてください。");
    }
  }
} catch {
  // 入力を解釈できないときは何もせず、ツールの実行を妨げない
}
