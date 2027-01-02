// 子の報告で本体の手番が再開するので、途中の Stop を cmux に渡すと、報告のたびに完了の通知が届く。
import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { accessSync, closeSync, constants, fstatSync, mkdirSync, openSync, readFileSync, readdirSync, readSync, statSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";

// Stop の完了通知を作らずに待機状態に戻す。Codex でも同じ状態になるかは実機で未確認。
const IDLE_EVENT = "SessionStart";
// フックの制限は 5 秒です。状態更新と通知に各 1.5 秒まで使い、元の Stop を渡す時間を残します。
const CMUX_TIMEOUT_MS = 1500;
const SUBAGENT_STALE_MS = 15 * 60_000;

/**
 * ほかのエージェントがコマンドとして実行した Codex（Claude Code の Bash からの `codex exec` など）か。
 * 端末の環境変数を引き継ぐので、その Stop は、外側のエージェントの端末の完了として届く。外側はまだ手番の途中なので、渡さない。
 */
export const isNested = (agent, env) => agent === "codex"
  // CLAUDE で始まる環境変数を取り除いてから Codex を起動するスクリプトがあるので、AI_AGENT も見る。
  && (env.CLAUDECODE === "1" || String(env.AI_AGENT ?? "").startsWith("claude-code"));

// 更新時刻が分からない場合は background_tasks の実行中という判定を維持します。
function claudeChildrenStale(transcript) {
  if (typeof transcript !== "string" || !transcript.endsWith(".jsonl")) return false;
  const dir = join(transcript.slice(0, -".jsonl".length), "subagents");
  let names;
  try {
    names = readdirSync(dir);
  } catch {
    return false;
  }
  let latest = null;
  for (const name of names) {
    if (!name.endsWith(".meta.json")) continue;
    try {
      const file = join(dir, name);
      const meta = JSON.parse(readFileSync(file, "utf8"));
      if (!meta || typeof meta !== "object" || Array.isArray(meta)) continue;
      if (meta.finished != null && meta.finished !== false) continue;
      const log = file.slice(0, -".meta.json".length) + ".jsonl";
      const { mtimeMs } = statSync(log, { throwIfNoEntry: false }) ?? statSync(file);
      if (latest === null || mtimeMs > latest) latest = mtimeMs;
    } catch {
      // 書きかけの記録があってもほかの子を調べます。
    }
  }
  return latest !== null && Date.now() - latest > SUBAGENT_STALE_MS;
}

export function shouldForward(agent, input, childRunning = false) {
  // 子自身のフックも親と同じ session_id で届く。子の終了は本体の終了ではない。
  if (typeof input?.agent_id === "string" && input.agent_id !== "") return false;
  if (agent === "codex") return !childRunning;
  // shell や monitor は終わらないことがある。完了後に本体が再開すると分かっている種類だけを数える。
  const tasks = input?.background_tasks;
  const pending = agent === "claude" && Array.isArray(tasks) && tasks.some(task =>
    task?.status === "running" && ["subagent", "workflow"].includes(task.type));
  return !pending || claudeChildrenStale(input.transcript_path);
}

// 同じ子が何度も手番を持つ。以前の手番の終了や、会話の本文にあるイベント名を拾わない。
export function turnRunning(tail) {
  const lines = tail.split("\n");
  for (let i = lines.length - 1; i >= 0; i--) {
    if (!lines[i]) continue;
    try {
      const { type, payload } = JSON.parse(lines[i]);
      if (type !== "event_msg") continue;
      if (payload?.type === "task_started") return true;
      if (payload?.type === "task_complete" || payload?.type === "turn_aborted") return false;
    } catch {
      return false; // 書きかけの行が完了の記録かもしれない
    }
  }
  return null; // 読んだ範囲には手番の境界が無い
}

function childLogs(session) {
  if (typeof session !== "string" || !/^[\w-]+$/.test(session)) return [];
  const home = process.env.CODEX_HOME || join(process.env.HOME, ".codex");
  const db = readdirSync(home).filter(name => /^state_\d+\.sqlite$/.test(name))
    .sort((a, b) => parseInt(b.slice(6), 10) - parseInt(a.slice(6), 10))[0];
  if (!db) return [];
  // open は再び指示できるという意味で、子が完了しても残る。親子関係の特定にだけ使う。
  const sql = `SELECT rollout_path FROM thread_spawn_edges JOIN threads ON id = child_thread_id
    WHERE parent_thread_id = '${session}' AND status = 'open' AND archived = 0`;
  const rows = execFileSync("sqlite3", ["-readonly", "-init", "/dev/null", "-json", join(home, db), sql],
    { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] });
  return rows ? JSON.parse(rows).map(row => row.rollout_path) : [];
}

// 途中から読んだ先頭の行は JSON が欠けている可能性がある
function readTail(fd, size, limit) {
  const buffer = Buffer.alloc(Math.min(size, limit));
  if (readSync(fd, buffer, 0, buffer.length, size - buffer.length) !== buffer.length) return "";
  if (size <= limit) return buffer.toString("utf8");
  const offset = buffer.indexOf("\n") + 1;
  return offset ? buffer.toString("utf8", offset) : "";
}

function readTurn(fd, size) {
  // 完了した子は末尾だけで分かる。手番の開始が遠いときだけ、読む範囲を広げる。
  for (const limit of [64_000, 4_000_000]) {
    const running = turnRunning(readTail(fd, size, limit));
    if (running !== null || size <= limit) return running;
  }
  return null;
}

function hasRunningChild(session) {
  // 長い会話を引き継いだ子が多くても、Stop のたびに全員の履歴を読み直さない。
  const paths = childLogs(session);
  const deadline = performance.now() + 75;
  for (const path of paths) {
    if (performance.now() >= deadline) break;
    if (!path?.endsWith(".jsonl")) continue;
    let fd;
    try {
      fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
      const { size, mtimeMs } = fstatSync(fd);
      // 異常終了すると終了の記録が残らない。状態の一覧と同じく、15 分を超えて更新の無い子は除く。
      if (Date.now() - mtimeMs > SUBAGENT_STALE_MS) continue;
      if (readTurn(fd, size)) return true;
    } catch {
      // 記録の移動や削除で読めない子は数えない
    } finally {
      if (fd !== undefined) closeSync(fd);
    }
  }
  return false;
}

function transcriptTail(path) {
  if (typeof path !== "string" || !path.endsWith(".jsonl")) return "";
  let fd;
  try {
    fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
    const stat = fstatSync(fd);
    return stat.isFile() ? readTail(fd, stat.size, 256_000) : "";
  } catch {
    return "";
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

function text(value) {
  return typeof value === "string" ? value.replaceAll("\0", "").trim() : "";
}

export function lastReply(agent, tail) {
  const lines = tail.split("\n");
  for (let i = lines.length - 1; i >= 0; i--) {
    if (!lines[i]) continue;
    let entry;
    try {
      entry = JSON.parse(lines[i]);
    } catch {
      continue; // 書きかけの行
    }
    const { type, message, payload } = entry ?? {};
    let content;
    if (agent === "claude") {
      if (type === "user") break;
      if (type !== "assistant") continue;
      content = message?.content;
    } else if (type === "event_msg") {
      if (payload?.type === "task_started" || payload?.type === "user_message") break;
      if (payload?.type === "task_complete" && text(payload.last_agent_message)) return text(payload.last_agent_message);
      if (payload?.type === "agent_message" && text(payload.message)) return text(payload.message);
      continue;
    } else {
      if (type !== "response_item" || payload?.type !== "message") continue;
      if (payload.role === "user") break;
      if (payload.role !== "assistant") continue;
      content = payload.content;
    }
    const reply = Array.isArray(content) ? content
      .filter(block => block?.type === "text" || block?.type === "output_text")
      .map(block => text(block.text)).filter(Boolean).join("\n") : text(content);
    if (reply) return reply;
  }
  return "";
}

export function notificationArgs(agent, input, env, tail = "") {
  const terminal = env.CMUX_TUI_TERMINAL_ID;
  if (!terminal) return null;
  const route = env.CMUX_TUI_SOCKET ? ["--socket", env.CMUX_TUI_SOCKET] : ["--session", "cmux"];
  const title = agent === "claude" ? "Claude Code" : "Codex";
  const reply = text(input?.last_assistant_message) || lastReply(agent, tail);
  // 1 KiB の境界が UTF-8 の文字の途中なら、その文字を含めない。
  const body = new TextDecoder().decode(Buffer.from(reply).subarray(0, 1024), { stream: true });
  const args = [...route, "notification", "create", "--title", title, "--body", body, "--terminal", terminal];
  const dir = basename(text(input?.cwd));
  if (dir) args.push("--subtitle", `Completed in ${dir}`);
  return args;
}

/**
 * cmux-tui の実行ファイル。cmux に同梱のもの、PATH にあるもの、`~/.local/bin` の順に探す（cmux/sync-hooks.py の find_cmux_tui と同じ順）。
 */
export function findCmuxTui(env, executable = isExecutable) {
  const bundled = env.CMUX_BUNDLED_CLI_PATH ? [join(dirname(env.CMUX_BUNDLED_CLI_PATH), "cmux-tui")] : [];
  const onPath = (env.PATH ?? "").split(":").filter(Boolean).map((dir) => join(dir, "cmux-tui"));
  const home = env.HOME ? [join(env.HOME, ".local/bin/cmux-tui")] : [];
  return [...bundled, ...onPath, ...home].find(executable) ?? null;
}

function isExecutable(path) {
  try {
    accessSync(path, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

// 同じ Stop が設定と起動時のフックの両方から届く。本文は保存せず、直前に送信できた 1 件だけを覚える。
function notify(cli, args, input) {
  const cache = join(process.env.HOME, ".cache", "cmux-tui-last-stop");
  const key = createHash("sha256").update(JSON.stringify([args, input])).digest("hex");
  try {
    const [sentAt, previous] = readFileSync(cache, "utf8").split(" ");
    const age = Date.now() - Number(sentAt);
    if (key === previous && age >= 0 && age < 5000) return;
  } catch {
    // 初回やキャッシュを読み取れないときは送る。
  }
  execFileSync(cli, args, { stdio: "ignore", timeout: CMUX_TIMEOUT_MS });
  try {
    mkdirSync(dirname(cache), { recursive: true });
    writeFileSync(cache, `${Date.now()} ${key}`, { mode: 0o600, flag: constants.O_WRONLY | constants.O_CREAT | constants.O_TRUNC | constants.O_NOFOLLOW });
  } catch {
    // 同時に届いた場合と同様、重複の除去はデーモンに任せる。
  }
}

function main(hook, agent, event) {
  const raw = readFileSync(0);
  if (isNested(agent, process.env)) return;
  try {
    const input = JSON.parse(raw);
    const running = agent === "codex" && !input.agent_id && hasRunningChild(input.session_id);
    if (!shouldForward(agent, input, running)) return;
    const tail = text(input.last_assistant_message) ? "" : transcriptTail(input.transcript_path);
    const args = notificationArgs(agent, input, process.env, tail);
    const cli = findCmuxTui(process.env);
    if (args && cli && text(input.session_id)) {
      execFileSync(hook, [agent, IDLE_EVENT], {
        timeout: CMUX_TIMEOUT_MS,
        input: JSON.stringify({ ...input, hook_event_name: IDLE_EVENT }), stdio: ["pipe", "ignore", "ignore"],
      });
      notify(cli, args, input);
      return;
    }
  } catch {
    // 判定、状態の更新、通知のいずれかに失敗したら、元の Stop でデーモンに通知させる。
  }
  spawnSync(hook, [agent, event], { input: raw, stdio: ["pipe", "ignore", "ignore"] });
}

if (process.argv[4] === "Stop") main(...process.argv.slice(2));
