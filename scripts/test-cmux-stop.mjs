// 一時 HOME にインストールしたフィルターを、設定経由と cmux-tui の直接呼び出しの両方で実行する。
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { isDeepStrictEqual } from "node:util";

const files = { claude: "claude/settings.json", codex: "codex/hooks.json" };
const commands = {};
const home = mkdtempSync(join(tmpdir(), "cmux stop-"));
const bin = join(home, ".local/share/cmux-tui/bin/cmux-tui-hook");
const log = join(home, "log");
const codex = join(home, "codex");
const hook = join(home, ".claude/hooks/cmux-stop.mjs");
let count = 0;
let failed = 0;
function check(name, ok) {
  count++;
  if (!ok) { failed++; console.error(`NG ${name}`); }
}

for (const [agent, file] of Object.entries(files)) {
  const { hooks } = JSON.parse(readFileSync(join(process.argv[2] ?? ".", file), "utf8"));
  const cmux = event => (hooks[event] ?? []).flatMap(g => g.hooks).map(h => h.command)
    .filter(c => c.endsWith("#cmux-tui-journal-hook"));
  if (agent === "claude" || process.argv[2]) {
    check(`${agent} の PostToolUseFailure も生成されたとおりに取り込む`, cmux("PostToolUseFailure").length === 1);
  }
  if (agent === "claude" && !process.argv[2]) {
    check("Claude の異常終了は cmux に渡す", cmux("StopFailure").length === 1);
    check("ツールの失敗に対するほかのフックは残す", hooks.PostToolUseFailure?.some(g =>
      g.hooks.some(h => h.command.includes("agent-notifier-hook.mjs"))));
  }
  if (cmux("Stop").length !== 1) throw new Error(`${file} の cmux の Stop が 1 件ではありません`);
  commands[agent] = cmux("Stop")[0];
  check(`${agent} の設定は Stop を加工しない`, !commands[agent].includes("cmux_stop"));
}

const stop = { session_id: "parent", hook_event_name: "Stop" };
const task = type => ({ type, status: "running" });
const event = type => JSON.stringify({ type: "event_msg", payload: { type } }) + "\n";
const start = event("task_started");
const end = event("task_complete");
const abort = event("turn_aborted");

const remote = { CMUX_TUI_TERMINAL_ID: "term_abc", CMUX_TUI_SESSION_ID: "session_xyz",
  CMUX_TUI_SOCKET: join(home, "session socket") };
const cli = join(home, ".local/bin/cmux-tui");
const env = { HOME: home, CODEX_HOME: codex, CMUX_TUI_HOOK: bin, PATH: `${home}/.local/bin:/usr/bin:/bin` };
const read = path => existsSync(path) ? readFileSync(path, "utf8") : "";
function run(agent, name, input, forward, extra = {}, body = null, fallback = false) {
  const raw = typeof input === "string" ? input : JSON.stringify(input, null, 2) + "\n";
  const out = join(home, "notification");
  rmSync(log, { force: true });
  rmSync(out, { force: true });
  const r = spawnSync("/bin/sh", ["-c", commands[agent]], {
    input: raw, encoding: "utf8", env: { ...env, OUT: out, ...extra },
  });
  const calls = read(log).split("\0").filter(Boolean);
  const idle = body !== null || extra.FAIL_IDLE || extra.STALL === "SessionStart";
  if (idle) {
    const call = calls.shift() ?? "";
    const [args, ...lines] = call.split("\n");
    check(`${agent} の待機状態への遷移: ${name}`, args === `${agent} SessionStart` &&
      isDeepStrictEqual(JSON.parse(lines.join("\n")), { ...input, hook_event_name: "SessionStart" }));
  }
  const expected = forward && (!idle || fallback) ? [`${agent} Stop\n${raw}`] : [];
  check(`${agent} の Stop: ${name}`, r.status === 0 && r.stdout === "{}\n" && r.stderr === "" &&
    isDeepStrictEqual(calls, expected));
  const args = ["--socket", remote.CMUX_TUI_SOCKET, "notification", "create",
    "--title", agent === "claude" ? "Claude Code" : "Codex", "--body", body, "--terminal", "term_abc"];
  if (input.cwd) args.push("--subtitle", "Completed in my project");
  check(`${agent} の通知: ${name}`, read(out) === (body === null ? "" : args.join("\0") + "\0"));
}

try {
  mkdirSync(join(home, ".local/bin"), { recursive: true });
  mkdirSync(join(home, ".local/share/cmux-tui/bin"), { recursive: true });
  mkdirSync(codex);
  symlinkSync(process.execPath, join(home, ".local/bin/node"));
  writeFileSync(cli, '#!/bin/sh\nprintf "%s\\0" "$@" >> "$OUT"\nexit "${FAIL_NOTIFY:-0}"\n', { mode: 0o700 });
  writeFileSync(bin, `#!/bin/sh
{ echo "$@"; cat; printf '\\0'; } >> "$HOME/log"
if [ "$2" = SessionStart ]; then exit "\${FAIL_IDLE:-0}"; fi
exit "\${HOOK_STATUS:-0}"
`, { mode: 0o700 });
  execFileSync("/bin/bash", ["install.sh", "--no-brew", "--headless"], { env });
  check("元のフックが .real に残る", existsSync(bin + ".real"));
  // プロセスを強制終了せずに、5 秒の制限内にタイムアウトした場合だけ例外を再現します。
  const timeoutStub = join(home, "timeout.cjs");
  writeFileSync(timeoutStub, `
const child = require("node:child_process");
const run = child.execFileSync;
let remaining = 5000;
child.execFileSync = (file, args, options) => {
  const result = run(file, args, options);
  remaining -= options.timeout || Infinity;
  if (args.includes(process.env.STALL) && remaining > 0) throw new Error("ETIMEDOUT");
  return result;
};
`);
  const slow = { ...remote, NODE_OPTIONS: `--require="${timeoutStub}"` };
  run("codex", "状態更新のタイムアウト時に元の Stop を渡す", { ...stop, session_id: "slow-idle" },
    true, { ...slow, STALL: "SessionStart" }, null, true);
  run("codex", "通知のタイムアウト時に元の Stop を渡す", { ...stop, session_id: "slow-notify" },
    true, { ...slow, STALL: "notification" }, "", true);
  const raw = ' {"session_id": "s"}\n\n';
  const spy = join(home, "spy");
  mkdirSync(spy);
  writeFileSync(join(spy, "node"), '#!/bin/sh\necho node >> "$HOME/log"\n', { mode: 0o700 });
  for (const event of ["PostToolUseFailure", "StopFailure", "SessionStart", "UserPromptSubmit", "PostToolUse"]) {
    rmSync(log, { force: true });
    const r = spawnSync(bin, ["claude", event, "extra"], { input: raw,
      env: { ...env, PATH: `${spy}:/bin`, HOOK_STATUS: "7", FAIL_IDLE: "7" } });
    const skip = event === "PostToolUseFailure";
    check(`${event} は Node.js を起動せずに処理する`, r.status === (skip ? 0 : 7) &&
      read(log) === (skip ? "" : `claude ${event} extra\n${raw}\0`));
  }
  for (const agent of ["claude", "codex"]) {
    const body = "完了しました。\n'$HOME' `date`";
    const done = { ...stop, cwd: "/work/my project/", last_assistant_message: body };
    run(agent, "最後の返信を 1 回だけ通知する", done, true, remote, body);
    rmSync(log, { force: true });
    const duplicate = join(home, "duplicate");
    const direct = spawnSync(bin, [agent, "Stop"], { input: JSON.stringify(done, null, 2) + "\n",
      env: { ...env, ...remote, OUT: duplicate } });
    check(`${agent} の別経路から届いた同じ Stop は再通知しない`,
      direct.status === 0 && !existsSync(duplicate) && !read(log).includes(`${agent} Stop\n`));
    run(agent, "状態の更新に失敗したら元の Stop を渡す", stop, true, { ...remote, FAIL_IDLE: "1" }, null, true);
    run(agent, "送信に失敗したら元の Stop を渡す", stop, true, { ...remote, FAIL_NOTIFY: "1" }, "", true);
    run(agent, "送信失敗後は再試行できる", stop, true, remote, "");
    run(agent, "端末 ID が無ければ通知しない", done, true, { ...remote, CMUX_TUI_TERMINAL_ID: "" });
    run(agent, "子自身の終了を通知しない", { ...done, agent_id: "child" }, false, remote);
    run(agent, "子自身の終了を渡さない", { ...stop, agent_id: "child" }, false);
    run(agent, "判定できなくても引数と標準入力をそのまま渡す", "{broken", true, remote);
    run(agent, "node が無くても渡す", stop, true, { PATH: "/bin" });
    run(agent, "cmux の外では何もしない", stop, false, { CMUX_TUI_HOOK: "" });
  }
  run("claude", "途中の終了を通知しない", { ...stop, background_tasks: [task("workflow")] }, false, remote);
  run("claude", "UTF-8 の途中で切らない", { ...stop, last_assistant_message: "あ".repeat(341) + "🐇" },
    true, remote, "あ".repeat(341));
  const transcript_path = join(home, "parent.jsonl");
  const record = entry => JSON.stringify(entry) + "\n";
  const reply = { ...stop, transcript_path };
  writeFileSync(transcript_path, record({ type: "assistant", message: { content: [{ type: "text", text: "前" }] } }) +
    record({ type: "assistant", message: { content: [{ type: "thinking", thinking: "思考" },
      { type: "text", text: "最後" }, { type: "tool_use", input: "引数" }] } }) + '{"type":');
  run("claude", "会話記録の最後のテキストを使う", reply, true, remote, "最後");
  run("claude", "入力の本文を優先する", { ...reply, last_assistant_message: "入力" }, true, remote, "入力");
  writeFileSync(transcript_path, start + record({ type: "response_item", payload: {
    type: "message", role: "assistant", content: [{ type: "output_text", text: "回答" }] } }) +
    record({ type: "response_item", payload: { type: "function_call_output", output: "ツールの出力" } }));
  run("codex", "ツールの出力を本文にしない", reply, true, remote, "回答");
  writeFileSync(transcript_path, start + record({ type: "event_msg", payload: { type: "agent_message", message: "返信" } }) + end);
  run("codex", "会話記録の agent_message を使う", reply, true, remote, "返信");
  writeFileSync(transcript_path, start + end + start);
  run("codex", "本文を取得できなくても完了は通知する", reply, true, remote, "");
  run("claude", "シェルと子が実行中なら渡さない", { ...stop, background_tasks: [task("shell"), task("subagent")] }, false);
  run("claude", "ワークフローの途中は渡さない", { ...stop, background_tasks: [task("workflow")] }, false);
  run("claude", "シェルだけが残った最後の終了は渡す", { ...stop, background_tasks: [task("shell")] }, true);

  const waiting = { ...reply, background_tasks: [task("subagent")] };
  const dir = join(home, "parent", "subagents");
  mkdirSync(dir, { recursive: true });
  const meta = join(dir, "agent-child.meta.json");
  writeFileSync(meta, "{}");
  utimesSync(meta, 1, 1);
  writeFileSync(join(dir, "agent-done.meta.json"), '{"finished":true}');
  run("claude", "会話記録が無ければ未完了の子のメタデータの更新時刻を使う", waiting, true);
  writeFileSync(meta, "{");
  run("claude", "未完了の記録が読めなければ途中の終了は渡さない", waiting, false);
  writeFileSync(join(dir, "agent-child.jsonl"), start);
  const stale = join(dir, "agent-stale.meta.json");
  writeFileSync(stale, "{}");
  utimesSync(stale, 1, 1);
  run("claude", "古い未完了の子とメタデータが書きかけの子がいれば Stop を渡さない", waiting, false);
  writeFileSync(meta, "null");
  run("claude", "古い未完了の子とメタデータが null の子がいれば Stop を渡さない", waiting, false);

  run("codex", "状態の DB が無ければ渡す", stop, true);
  const child = join(codex, "child.jsonl");
  const other = join(codex, "other.jsonl");
  const db = join(codex, "state_10.sqlite");
  const sql = query => execFileSync("sqlite3", ["-init", "/dev/null", db, query]);
  writeFileSync(join(codex, "state_9.sqlite"), "");
  sql(`CREATE TABLE thread_spawn_edges (parent_thread_id TEXT, child_thread_id TEXT, status TEXT);
       CREATE TABLE threads (id TEXT, rollout_path TEXT, archived INTEGER);
       INSERT INTO thread_spawn_edges VALUES ('parent','a','open'),('parent','b','open'),
         ('parent','c','closed'),('another','d','open'),('parent','e','open');
       INSERT INTO threads VALUES ('a','${child}',0),('b','${other}',0),('c','${other}',0),
         ('d','${other}',0),('e','${other}',1);`);
  writeFileSync(child, start + end);
  writeFileSync(other, start);
  run("codex", "1 件でも実行中なら渡さない", stop, false, remote);
  // 大きな会話を引き継いだ子が先に何件も終了していても、最後の子を見落とさない。
  const history = JSON.stringify({ type: "response_item", text: "あ".repeat(1_350_000) }) + "\n";
  writeFileSync(child, history + start + end);
  sql(`DELETE FROM thread_spawn_edges WHERE child_thread_id='b';
       ${Array.from({ length: 12 }, (_, i) => `
         INSERT INTO threads VALUES ('done${i}','${child}',0);
         INSERT INTO thread_spawn_edges VALUES ('parent','done${i}','open');`).join("")}
       INSERT INTO thread_spawn_edges VALUES ('parent','b','open');`);
  run("codex", "長い会話を引き継いだ子が多くても途中の終了は渡さない", stop, false);
  sql("UPDATE thread_spawn_edges SET status='closed' WHERE child_thread_id='b'");
  run("codex", "別の親、閉じた子、アーカイブされた子は数えない", stop, true);
  writeFileSync(child, start + end + start);
  run("codex", "子の次の手番が始まったら渡さない", stop, false);
  writeFileSync(child, start + JSON.stringify({ type: "response_item", text: "x".repeat(100_000) }) + "\n");
  run("codex", "直近の手番の開始が末尾から離れていても渡さない", stop, false);
  utimesSync(child, 1, 1);
  run("codex", "異常終了後に残った古い記録では抑えない", stop, true);
  writeFileSync(child, start + abort);
  run("codex", "子の手番が中断されたら渡す", stop, true);
  writeFileSync(child, start + end);
  run("codex", "全員が完了したあとは一度だけ渡す", stop, true);
  rmSync(child);
  run("codex", "子の会話記録が読めなければ渡す", stop, true);
  writeFileSync(db, "broken");
  run("codex", "DB が壊れていたら元の Stop を渡す", { ...stop, last_assistant_message: "完了" }, true, remote);
  rmSync(cli);
  run("claude", "cmux-tui が無ければ元の Stop を渡す", stop, true, remote);
  rmSync(hook);
  run("claude", "リンクが無くても渡す", stop, true);
} finally {
  rmSync(home, { recursive: true, force: true });
}

if (!process.argv[2]) {
  const { shouldForward, turnRunning, lastReply, notificationArgs } = await import("../claude/hooks/cmux-stop.mjs");
  check("端末 ID が無いときは通知を作らない", notificationArgs("codex", stop, {}) === null);
  const full = "🐇".repeat(256);
  const args = notificationArgs("claude", { last_assistant_message: full + "続き" }, { CMUX_TUI_TERMINAL_ID: "term_a" });
  check("本文は 1 KiB まで使う", args[args.indexOf("--body") + 1] === full);
  check("ソケットが無いときは cmux セッションに送る", args[0] === "--session" && args[1] === "cmux");
  check("Claude の前の手番の返信を使わない", lastReply("claude",
    '{"type":"assistant","message":{"content":"前"}}\n{"type":"user","message":{"content":"次"}}') === "");
  check("Codex の前の手番の返信を使わない", lastReply("codex",
    '{"type":"event_msg","payload":{"type":"agent_message","message":"前"}}\n' + end + start) === "");
  check("Codex の完了イベントの返信を使う", lastReply("codex",
    '{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"完了"}}') === "完了");
  const forward = tasks => shouldForward("claude", { ...stop, background_tasks: tasks });
  check("実行中の作業が無い", forward([]));
  check("サブエージェントが実行中", !forward([task("subagent")]));
  check("ワークフローが実行中", !forward([task("workflow")]));
  check("シェルだけが実行中", forward([task("shell")]));
  check("シェルとサブエージェントが実行中", !forward([task("shell"), task("subagent")]));
  check("完了した作業や不明な種類は数えない", forward([{ type: "subagent", status: "completed" }, task("monitor"), task("unknown")]));
  check("壊れた一覧では抑えない", forward({}) && forward([null]));
  check("空の agent_id は本体", shouldForward("codex", { agent_id: "" }));
  check("子自身の Stop は本体に数えない", !shouldForward("claude", { agent_id: "a" }));
  check("Codex の子が実行中", !shouldForward("codex", stop, true));
  check("次の手番は前の手番の中断と区別する", turnRunning(start + abort + start));
  check("完了した手番は数えない", !turnRunning(start + end));
  check("中断した手番は数えない", !turnRunning(start + abort));
  check("会話に含まれる開始の文字列は数えない", !turnRunning('{"type":"response_item","payload":{"type":"task_started"}}\n'));
  check("書きかけの末尾で完了を見落としても抑えない", !turnRunning(start + '{"type":'));
}

{
  const { findCmuxTui } = await import(resolve(import.meta.dirname, "../claude/hooks/cmux-stop.mjs"));
  const only = (...found) => (path) => found.includes(path);
  const env = { CMUX_BUNDLED_CLI_PATH: "/app/bin/cmux", PATH: "/usr/bin:/opt/bin", HOME: "/home/me" };
  check("同梱の cmux-tui を最初に使う", findCmuxTui(env, only("/app/bin/cmux-tui", "/opt/bin/cmux-tui")) === "/app/bin/cmux-tui");
  check("同梱のものが無ければ PATH から探す", findCmuxTui(env, only("/opt/bin/cmux-tui", "/home/me/.local/bin/cmux-tui")) === "/opt/bin/cmux-tui");
  check("PATH にも無ければ ~/.local/bin を使う", findCmuxTui(env, only("/home/me/.local/bin/cmux-tui")) === "/home/me/.local/bin/cmux-tui");
  check("どこにも無ければ null", findCmuxTui(env, only()) === null);
}

{
  const { isNested } = await import(resolve(import.meta.dirname, "../claude/hooks/cmux-stop.mjs"));
  check("Claude Code が実行した Codex の Stop は渡さない", isNested("codex", { CLAUDECODE: "1" }));
  check("端末で直接起動した Codex の Stop は渡す", !isNested("codex", {}));
  check("CLAUDE で始まる環境変数が取り除かれていても、Claude Code が実行した Codex と分かる",
    isNested("codex", { AI_AGENT: "claude-code_2-1-358_agent" }));
  check("ほかのエージェントの AI_AGENT は、入れ子として扱わない", !isNested("codex", { AI_AGENT: "codex" }));
  check("Claude Code 自身の Stop は、入れ子として扱わない", !isNested("claude", { CLAUDECODE: "1" }));
}

console.log(`cmux の Stop: ${count} 件`);
if (failed) process.exitCode = 1;
