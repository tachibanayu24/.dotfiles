// Claude Code の PreToolUse フック。Claude in Chrome の最初の操作の前に、Chrome のプロファイルを確認させる。
// 仕事用と個人用のプロファイルがあり、取り違えると別のアカウントでページを開いたり書き込んだりしてしまう。
// セッションごとに、次の順で状態を進める。確認が済むまで、ほかのページの操作は拒否する。
//   未確認 → タブを指定して https://myaccount.google.com/ を開く → 同じタブを読む → 確認済み
// ブラウザを切り替えたら、未確認に戻す。確認は VALID_HOURS 時間で期限が切れる（再開したセッションは、別のブラウザにつながっていることがある）。
// 判定するのはツールの実行前なので、ページを開けたか、読めたかは確かめていない。フックが強制するのはアカウントを読むところまでで、話題に合うかどうかは Claude が判断する。
//
// 接続されている Chrome は複数のマシンとプロファイルにまたがり、一覧の名前（Browser 1 など）では区別できない。
// そこで、このマシンの Chrome の対応表（deviceId → Google アカウント）をマシンごとのファイルに持ち、拒否するときに選ぶ先として示す。
// 対応表に無いブラウザは、別のマシンの Chrome かもしれないので、アカウントを読んだあとも、このマシンのサーバー（localhost）以外の操作を拒否する。
// ブラウザの切り替えは、実行の前（PreToolUse）に「未確定」として記録し、成功したあと（PostToolUse）に確定する。未確定のあいだは、対応表に無いブラウザと同じに扱う。
// 対応表は、このスクリプトを直接実行して編集する。
//   node chrome-profile.mjs list | set <deviceId> <アカウント> | forget <deviceId>
import { mkdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";

const PREFIX = "mcp__claude-in-chrome__";
const ACCOUNT_HOST = "myaccount.google.com";
// プロファイルの確認そのものに必要なツール。確認の前でも許可する
const ALWAYS = new Set(["tabs_context_mcp", "tabs_create_mcp", "tabs_close_mcp", "list_connected_browsers"]);
const SWITCH = new Set(["select_browser", "switch_browser"]);
// アカウントのページを読んだとみなすツール
const READ = new Set(["get_page_text", "read_page", "find"]);
const VALID_HOURS = 12;
const BROWSERS = process.env.CHROME_PROFILE_BROWSERS ?? join(homedir(), ".config", "claude", "chrome-browsers.json");
// ブラウザを選んでいないセッションが使うブラウザ（最後に選ばれたもの）は、Claude Code がここに保存している
const CLAUDE_STATE = process.env.CHROME_PROFILE_CLAUDE_STATE ?? join(homedir(), ".claude.json");
// 本人が Chrome の画面で選んだブラウザ（switch_browser）。deviceId は分からないが、本人の選択なので対応表を求めない
const CHOSEN_BY_USER = "user";

const readJson = (file) => {
  try {
    return JSON.parse(readFileSync(file, "utf8"));
  } catch {
    return {};
  }
};
const browsers = () => readJson(BROWSERS);
const isLocalPage = (url) => {
  try {
    return ["localhost", "127.0.0.1", "[::1]"].includes(new URL(url).hostname);
  } catch {
    return false;
  }
};
// 拒否の理由に添える、選ぶ先の案内
const guide = (device) => {
  const known = Object.entries(browsers());
  const list = known.length
    ? `このマシンの Chrome（select_browser に渡す deviceId）:\n${known.map(([id, account]) => `- ${account}: ${id}`).join("\n")}`
    : "このマシンの Chrome の対応表は、まだ空です。";
  const current = device && device !== CHOSEN_BY_USER ? `\nいま使われるブラウザ: ${device}（${browsers()[device] ?? "対応表に無い"}）` : "";
  return `\n\n${list}${current}\n話題に合うアカウントのブラウザが対応表にあれば、select_browser でその deviceId を選んでください。`;
};
const UNKNOWN = "使うブラウザが分かりません（このツールは実行していません）。list_connected_browsers で一覧を表示し、このマシンの Chrome の対応表にあるブラウザを select_browser で選んでから、https://myaccount.google.com/ で Chrome のプロファイルを確認してください。";
const register = (device) => !device ? UNKNOWN : `このブラウザ（deviceId: ${device}）は、このマシンの Chrome の対応表に無く、別のマシンの Chrome かもしれません（このツールは実行していません）。対応表にあるブラウザを select_browser で選ぶか、このマシンの Chrome だと確かめて登録してください。確かめ方: 合言葉を書いたファイルだけを置いた一時ディレクトリで \`python3 -m http.server <空いているポート> --bind 127.0.0.1\` を起動し、http://127.0.0.1:<ポート>/<ファイル名> をtabId を付けた navigate でこのブラウザで開き、同じタブを読む。合言葉が読めたら、\`node ~/.claude/hooks/chrome-profile.mjs set ${device} <https://myaccount.google.com/ で読んだアカウント>\` を実行する。読めなければ別のマシンの Chrome なので、使わない。`;

const PENDING = "ブラウザの切り替えが成功したことを確認できていません（このツールは実行していません）。select_browser か switch_browser をもう一度実行し、切り替えたあとに https://myaccount.google.com/ で Chrome のプロファイルを確認してください。";
// 対応表に無いブラウザ。probing:<タブ> は、このマシンのサーバーを開いたタブ
const UNREGISTERED = /^(?:unregistered$|probing:)/;

// 対応表の編集（直接実行したとき）
const [command, id, account] = process.argv.slice(2);
if (command) {
  // 読めない対応表を、空の表で上書きしない
  let table = {};
  try {
    table = JSON.parse(readFileSync(BROWSERS, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") {
      console.error(`対応表を読めません: ${BROWSERS}（${error.message}）`);
      process.exit(1);
    }
  }
  if (command === "set" && id && account) table[id] = account;
  else if (command === "forget" && id) delete table[id];
  else if (command !== "list") {
    console.error("使い方: chrome-profile.mjs list | set <deviceId> <アカウント> | forget <deviceId>");
    process.exit(2);
  }
  if (command !== "list") {
    mkdirSync(dirname(BROWSERS), { recursive: true });
    writeFileSync(`${BROWSERS}.tmp`, `${JSON.stringify(table, null, 2)}\n`, { mode: 0o600 });
    renameSync(`${BROWSERS}.tmp`, BROWSERS);
  }
  for (const [one, who] of Object.entries(table)) console.log(`${who}\t${one}`);
  process.exit(0);
}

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
  const { session_id: session, tool_name: name = "", tool_input: input = {}, hook_event_name: event } = JSON.parse(readFileSync(0, "utf8"));
  if (name.startsWith(PREFIX) && /^[\w-]+$/.test(session ?? "")) {
    const tool = name.slice(PREFIX.length);
    const dir = process.env.CHROME_PROFILE_STATE_DIR ?? join(tmpdir(), "claude-chrome-profile");
    const file = join(dir, session);
    // 状態は「verified:<ブラウザ>」か「opened:<アカウントのページを開いたタブの id>」。ファイルが無いか、期限が切れていれば未確認
    const fresh = (path) => Date.now() - (statSync(path, { throwIfNoEntry: false })?.mtimeMs ?? 0) < VALID_HOURS * 3600 * 1000;
    let state = fresh(file) ? readFileSync(file, "utf8").trim() : "";
    const set = (next) => { mkdirSync(dir, { recursive: true }); writeFileSync(file, next); };
    // このセッションが使うブラウザ。選んでいなければ、最後に選ばれたブラウザ。分からなければ、対応表を求めない
    const deviceFile = `${file}.device`;
    const pendingFile = `${file}.pending`;
    const device = fresh(deviceFile) ? readFileSync(deviceFile, "utf8").trim() : readJson(CLAUDE_STATE).chromeExtension?.pairedDeviceId;
    const pending = fresh(pendingFile);
    // 使うブラウザが分からないときも、対応表に無いブラウザとして扱う
    const registered = () => !pending && (device === CHOSEN_BY_USER || (Boolean(device) && Object.hasOwn(browsers(), device)));
    // 確認済みの状態は「verified:<確認したときのブラウザ>」。ほかのセッションが最後に選ばれたブラウザを変えたら、未確認に戻す
    if (state.startsWith("verified:")) state = state.slice("verified:".length) === (device ?? "") ? "verified" : "";
    const verified = `verified:${device ?? ""}`;
    // 確認したあとに対応表から消されたブラウザは、対応表に無いブラウザに戻す
    if (state === "verified" && !registered()) set(state = "unregistered");
    const reads = READ.has(tool) || (tool === "computer" && input.action === "screenshot");
    const tab = input.tabId == null ? "" : String(input.tabId);
    // まとめて実行する操作の中の切り替えは、このフックからは個別に判定できない
    const switchesInside = tool === "browser_batch" && [...SWITCH].some((one) => JSON.stringify(input).includes(one));

    if (event === "PostToolUse") {
      // 切り替えに成功した。失敗したときは PostToolUse が呼ばれず、未確定のまま残る
      if (SWITCH.has(tool) && pending) renameSync(pendingFile, deviceFile);
    } else if (SWITCH.has(tool)) {
      rmSync(file, { force: true });
      mkdirSync(dir, { recursive: true });
      writeFileSync(pendingFile, tool === "select_browser" && typeof input.deviceId === "string" ? input.deviceId : CHOSEN_BY_USER);
    }
    else if (switchesInside) {
      deny("browser_batch の中ではブラウザを切り替えられません（このツールは実行していません）。switch_browser か select_browser を単独で呼び出し、切り替えたあとに https://myaccount.google.com/ で Chrome のプロファイルを確認してください。");
    } else if (state === "verified" || ALWAYS.has(tool)) { /* 許可する */ }
    else if (tool === "navigate" && isAccountPage(input.url ?? "") && tab) set(`opened:${tab}`);
    else if (tool === "navigate" && isAccountPage(input.url ?? "")) {
      deny("Chrome のプロファイルの確認では、タブを指定してください（このツールは実行していません）。tabs_context_mcp か tabs_create_mcp でタブの id を取得し、navigate に tabId を付けて https://myaccount.google.com/ を開いてください。" + guide(device));
    } else if (state.startsWith("opened:") && reads && tab === state.slice("opened:".length)) set(registered() ? verified : "unregistered");
    else if (UNREGISTERED.test(state) && registered()) set(verified);
    // このマシンの Chrome かどうかを確かめるための操作（このマシンのサーバーを開いて、そのタブを読む）だけを許可する
    else if (UNREGISTERED.test(state) && tool === "navigate" && isLocalPage(input.url ?? "") && tab) set(`probing:${tab}`);
    else if (state.startsWith("probing:") && reads && tab === state.slice("probing:".length)) { /* 許可する */ }
    else if (UNREGISTERED.test(state)) deny((pending ? PENDING : register(device)) + guide(device));
    else if (state.startsWith("opened:")) {
      deny(`Chrome のプロファイルを確認している途中です（このツールは実行していません）。https://myaccount.google.com/ を開いたタブ（tabId: ${state.slice("opened:".length)}）を、同じ tabId を付けた get_page_text かスクリーンショットで読み、ログインしている Google アカウントが話題（仕事か個人か）に合っていることを確認してください。合っていなければ操作せず、switch_browser でブラウザを切り替えてください。` + guide(device));
    } else {
      deny("Chrome のプロファイルをまだ確認していません（このツールは実行していません）。先に、tabId を付けた navigate で https://myaccount.google.com/ を開き、同じタブを読んで、ログインしている Google アカウントが話題（仕事か個人か）に合っていることを確認してください。合っていなければ操作せず、switch_browser でブラウザを切り替えてください。" + guide(device));
    }
  }
} catch {
  // 入力を解釈できないときは何もせず、ツールの実行を妨げない
}
