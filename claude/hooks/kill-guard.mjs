// Claude Code と Codex の PreToolUse フック。停止するプロセスを実行前に確定できない書き方を拒否し、エージェントに書き直させる。
// 対象は、pkill と killall、ほかのコマンドの出力をそのまま渡す kill（| xargs kill、kill $(…)）、プロセスグループや全プロセスに送る kill。
// macOS の pkill はパターンより後ろのオプションを解釈しないので、pkill -f x -u $USER は、ユーザー名を含むプロセスをすべて停止する。
// フックが読むのは Bash に渡すコマンドの文字列だけで、スクリプトの中から呼ぶ pkill は拒否できない。
import { readFileSync } from "node:fs";
import { SUBST, parse, text } from "./shell.mjs";

const KEYWORDS = new Set(["then", "do", "else", "elif", "if", "while", "until", "!", "{", "time"]);
// 引数に書いたコマンドを実行するコマンド
const RUNNERS = new Set(["command", "builtin", "exec", "sudo", "env", "nohup", "timeout", "nice", "caffeinate", "xargs"]);
// 引数の文字列をシェルのコマンドとして実行するコマンド
const SHELLS = new Set(["sh", "bash", "zsh", "ssh", "eval"]);
const base = (name) => name.replace(/^.*\//, "");

// kill の引数から、シグナルの指定を除いた送り先
function targets(args) {
  const rest = [...args];
  if (rest[0] === "-s" || rest[0] === "-n") rest.splice(0, 2);
  else if (/^-(?:\d+|[A-Za-z][A-Za-z0-9+-]*)$/.test(rest[0] ?? "")) rest.shift();
  if (rest[0] === "--") rest.shift();
  return rest;
}

function unsafeKill(args, piped) {
  if (piped) return "piped";
  if (args.some((arg) => arg.includes(SUBST))) return "substitution";
  if (targets(args).some((target) => /^(?:0|-\d+)$/.test(target))) return "group";
  return null;
}

function inspectWords(words, piped) {
  let n = 0;
  while (n < words.length && (KEYWORDS.has(words[n]) || /^[A-Za-z_]\w*=/.test(words[n]))) n += 1;
  const name = base(words[n] ?? "");
  const args = words.slice(n + 1);
  if (name === "pkill" || name === "killall") return { why: "pattern", target: name };
  if (name === "kill") {
    const why = unsafeKill(args, piped);
    return why && { why, target: "kill" };
  }
  if (RUNNERS.has(name)) {
    const at = args.findIndex((arg) => ["pkill", "killall", "kill"].includes(base(arg)));
    return at < 0 ? null : inspectWords(args.slice(at), piped || name === "xargs");
  }
  if (SHELLS.has(name)) {
    for (const arg of args) {
      const found = /\s/.test(arg) || name === "eval" ? inspect(arg) : null;
      if (found) return found;
    }
  }
  return null;
}

function inspect(command) {
  let parsed;
  try {
    parsed = parse(command);
  } catch {
    // 解釈できないコマンドは、文字の一致だけで判定する
    const m = /(?:^|[\s;&|(`/\\])(pkill|killall)(?=\s|$)/.exec(command);
    return m && { why: "pattern", target: m[1] };
  }
  for (const words of parsed) {
    const found = inspectWords(words.map(text), false);
    if (found) return found;
  }
  return null;
}

const HOW = "pgrep -fl や lsof で対象を表示し、自分が起動したプロセスであることを PID とコマンドで確かめてから、kill <PID> で 1 つずつ停止してください。";
const REASONS = {
  pattern: `名前やパターンに一致するプロセスをまとめて停止するコマンドで、ほかのセッションや本人のアプリを巻き込みます（macOS の pkill は、パターンより後ろに書いたオプションもパターンとして扱います）。${HOW}`,
  piped: `ほかのコマンドの出力を、確かめずに kill へ渡す形です。${HOW}`,
  substitution: `コマンド置換の結果を、確かめずに kill へ渡す形です。${HOW}`,
  group: `PID が 0 か負の数だと、プロセスグループや、権限のあるすべてのプロセスにシグナルを送ります。${HOW}`,
};

try {
  const { tool_input: input } = JSON.parse(readFileSync(0, "utf8"));
  const found = typeof input?.command === "string" ? inspect(input.command) : null;
  if (found) {
    console.log(JSON.stringify({
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: `'${found.target}' を書き直してください（コマンドは実行していません）。${REASONS[found.why]}`,
      },
    }));
  }
} catch {
  // 入力を読めないときは何も出力せず、本体の判断に任せる
}
