// Claude Code と Codex の PreToolUse フック。停止するプロセスを実行前に確定できない書き方を拒否し、エージェントに書き直させる。
// 対象は、pkill と killall、ほかのコマンドの出力をそのまま渡す kill（| xargs kill、kill $(…)）、プロセスグループや全プロセスに送る kill。
// macOS の pkill はパターンより後ろのオプションを解釈しないので、pkill -f x -u $USER は、ユーザー名を含むプロセスをすべて停止する。
// フックが読むのは Bash に渡すコマンドの文字列だけで、スクリプトの中やヒアドキュメントの本文（ssh host <<EOF など）から呼ぶ pkill は拒否できない。
import { readFileSync } from "node:fs";
import { SUBST, parse, text } from "./shell.mjs";

const KEYWORDS = new Set(["then", "do", "else", "elif", "if", "while", "until", "!", "{", "time"]);
// 引数に書いたコマンドを実行するコマンドと、値を取るオプション
const RUNNERS = new Map(Object.entries({
  command: "", builtin: "", nohup: "", exec: "a", sudo: "ughpCDRTU", env: "uCPS",
  timeout: "sk", nice: "n", caffeinate: "tw", xargs: "IJLnPRSsEd",
}));
const SHELLS = new Set(["sh", "bash", "zsh", "dash"]);
// 値を取る ssh のオプション
const SSH_VALUE = /^-[46AaCfGgKkMNnqsTtVvXxYy]*[BbcDEeFIiJLlmOoPpQRSWw]$/;
const base = (name) => name.replace(/^.*\//, "");
const assignment = (word) => /^[A-Za-z_]\w*=/.test(word);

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
  if (targets(args).some((target) => /^(?:0+$|-)/.test(target))) return "group";
  return null;
}

// 引用符の外のリダイレクト（2>/dev/null、<<< x、-1>/dev/null の > 以降）を除いた単語の並び
function withoutRedirects(words) {
  const kept = [];
  for (let n = 0; n < words.length; n += 1) {
    const at = words[n].findIndex(({ c, q }) => !q && (c === "<" || c === ">"));
    if (at < 0) { kept.push(text(words[n])); continue; }
    // 2> の 2 はファイルディスクリプターで、0&> の 0 は引数
    const head = text(words[n].slice(0, at));
    if (head.endsWith("&")) { if (head.length > 1) kept.push(head.slice(0, -1)); }
    else if (head && !/^\d+$/.test(head)) kept.push(head);
    if (/^[<>&|]*$/.test(text(words[n].slice(at)))) n += 1;    // 対象が次の単語にある
  }
  return kept;
}

// コマンド名の前に書ける予約語と代入を除く
function command(words) {
  let n = 0;
  while (n < words.length && (KEYWORDS.has(words[n]) || assignment(words[n]))) n += 1;
  return words.slice(n);
}

// piped は、xargs が渡す引数（ほかのコマンドの出力）で実行されること
function inspectWords(words, piped) {
  const [first = "", ...args] = command(words);
  const name = base(first);
  if (name === "pkill" || name === "killall") return { why: "pattern", target: name };
  if (name === "kill") {
    const why = unsafeKill(args, piped);
    return why && { why, target: "kill" };
  }
  if (RUNNERS.has(name)) {
    if (name === "command" && /^-[vV]+$/.test(args[0] ?? "")) return null;
    // オプションとその値、代入、timeout の秒数を除いた先頭が、実行されるコマンド
    const valued = RUNNERS.get(name);
    let n = 0;
    for (; n < args.length; n += 1) {
      if (/^-[A-Za-z]+$/.test(args[n]) && valued.includes(args[n].at(-1))) n += 1;
      else if (!args[n].startsWith("-") && !assignment(args[n]) && !(name === "timeout" && /^[\d.]+[smhd]?$/.test(args[n]))) break;
    }
    return inspectWords(args.slice(n), piped || name === "xargs");
  } else if (SHELLS.has(name)) {
    const n = args.findIndex((arg) => /^-[A-Za-z]*c[A-Za-z]*$/.test(arg));
    if (n >= 0 && args[n + 1] !== undefined) return inspect(args[n + 1], piped);
  } else if (name === "eval") {
    return inspect(args.join(" "), piped);
  } else if (name === "trap") {
    return inspect(args.find((arg) => !arg.startsWith("-")) ?? "", piped);
  } else if (name === "ssh") {
    // 接続先より後ろの引数は、空白でつないで接続先のシェルに渡される
    let n = 0;
    while (n < args.length && args[n].startsWith("-")) n += SSH_VALUE.test(args[n]) ? 2 : 1;
    return inspect(args.slice(n + 1).join(" "), piped);
  }
  return null;
}

function inspect(source, piped = false) {
  let parsed;
  try {
    parsed = parse(source);
  } catch {
    // 解釈できないコマンドは、文字の一致だけで判定する
    const m = /(?:^|[\s;&|(`/\\])(pkill|killall)(?=\s|$)/.exec(source);
    return m && { why: "pattern", target: m[1] };
  }
  for (const words of parsed) {
    const found = inspectWords(withoutRedirects(words), piped);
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
