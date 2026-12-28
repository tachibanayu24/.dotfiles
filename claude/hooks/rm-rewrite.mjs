// Claude Code の PreToolUse フック。Claude Code 本体が yolo モードでも本人に確認を求める書き方を拒否し、Claude に書き直させる。
// 対象は、削除対象を実行前に確定できない rm と、zsh 固有の ${(フラグ)…} 展開。
// こうした rm の確認は、長いコマンドの中では内容を読まれずに承認される。
// 安全装置ではない。解釈できないコマンドには何も出力せず（許可も拒否もせず）、本体の確認に任せる。
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const PREFIXES = new Set(["then", "do", "else", "elif", "if", "while", "until", "!", "{", "time", "command", "builtin", "exec", "sudo", "env"]);
const SUBST = "\u0000"; // コマンド置換の結果が入る場所

// シェルの文字列を単純コマンドの配列に変換する。単語は { c: 文字, q: "" | "'" | '"' } の配列。
// コマンドの op は、直前のコマンドとの区切り（"&&"、";" など。先頭は空）
function parse(src) {
  const commands = [];
  let words = [];
  let word = null;
  let heredocs = [];
  let op = "";
  let i = 0;
  const add = (c, q) => (word ??= []).push({ c, q });
  const endWord = () => { if (word) words.push(word); word = null; };
  const endCommand = (separator) => {
    endWord();
    if (words.length) {
      commands.push(Object.assign(words, { op }));
      words = [];
      op = "";
    }
    op += separator;
  };
  const substitution = (q) => {
    const backtick = src[i] === "`";
    const start = i + (backtick ? 1 : 2);
    let end = start;
    if (backtick) {
      while (end < src.length && src[end] !== "`") end += src[end] === "\\" ? 2 : 1;
    } else {
      let quote = "";
      for (let depth = 1; end < src.length; end += 1) {
        const c = src[end];
        if (c === "\\" && quote !== "'") end += 1;
        else if (quote) { if (c === quote) quote = ""; }
        else if (c === "'" || c === '"') quote = c;
        else if (c === "(") depth += 1;
        else if (c === ")" && (depth -= 1) === 0) break;
      }
    }
    // コマンド置換はサブシェルで実行されるので、( ) と同じ区切りで囲む
    const inner = parse(src.slice(start, end));
    if (inner.length) {
      inner[0].op = `(${inner[0].op}`;
      commands.push(...inner);
      op += ")";
    }
    add(SUBST, q);
    i = end + 1;
  };

  while (i < src.length) {
    const c = src[i];
    if (c === "\\") {
      if (src[i + 1] !== "\n") add(src[i + 1] ?? "", "'");
      i += 2;
    } else if (c === "'") {
      const end = src.indexOf("'", i + 1);
      if (end < 0) throw new Error("unterminated quote");
      word ??= [];
      for (const x of src.slice(i + 1, end)) add(x, "'");
      i = end + 1;
    } else if (c === '"') {
      word ??= [];
      i += 1;
      while (src[i] !== '"') {
        if (i >= src.length) throw new Error("unterminated quote");
        if (src[i] === "\\") { add(src[i + 1] ?? "", "'"); i += 2; }
        else if (src[i] === "`" || src.startsWith("$(", i)) substitution('"');
        else { add(src[i], '"'); i += 1; }
      }
      i += 1;
    } else if (c === "`" || src.startsWith("$(", i)) {
      substitution("");
    } else if (src.startsWith("${", i)) {
      const end = src.indexOf("}", i);
      if (end < 0) throw new Error("unterminated expansion");
      for (const x of src.slice(i, end + 1)) add(x, "");
      i = end + 1;
    } else if (c === "#" && !word) {
      while (i < src.length && src[i] !== "\n") i += 1;
    } else if (src.startsWith("<<", i) && src[i + 2] !== "<") {
      endWord();
      const m = /^<<(-?)[ \t]*(?:'([^']*)'|"([^"]*)"|\\?([^\s;&|<>()]+))/.exec(src.slice(i));
      if (!m) throw new Error("unknown heredoc");
      heredocs.push({ tabs: m[1] === "-", end: m[2] ?? m[3] ?? m[4] });
      i += m[0].length;
    } else if (c === "\n") {
      endCommand("\n");
      i += 1;
      for (const { tabs, end } of heredocs) {
        while (i < src.length) {
          const next = src.indexOf("\n", i);
          const line = src.slice(i, next < 0 ? src.length : next);
          i = next < 0 ? src.length : next + 1;
          if ((tabs ? line.replace(/^\t+/, "") : line) === end) break;
        }
      }
      heredocs = [];
    } else if ((c === "&" && (/[<>]/.test(src[i - 1] ?? "") || src[i + 1] === ">")) || (c === "|" && src[i - 1] === ">")) {
      add(c, "");    // 2>&1、&>、>| はリダイレクトで、コマンドの区切りではない
      i += 1;
    } else if (";&|()".includes(c)) {
      endCommand(c);
      i += 1;
    } else if (/\s/.test(c)) {
      endWord();
      i += 1;
    } else {
      add(c, "");
      i += 1;
    }
  }
  endCommand("");
  return commands;
}

const text = (word) => word.map((x) => x.c).join("");

// rm の引数を展開するシェルに残っている代入を、先頭のコマンドから順に追跡する。
// サブシェルとコマンド置換（( ) の中）、バックグラウンド（& の前）、パイプ（| の前後）の代入は、外のシェルには残らない
class Assignments {
  values = new Map();
  outer = [];                // ( の外側の状態
  list = this.values;        // 直前の ; や改行の時点の値。& で区切られたら、この時点に戻す
  pipeline = this.values;    // 直前の && や || も含めた区切りの時点の値。| で区切られたら、この時点に戻す
  piped = false;
  ran = false;

  separate(op) {
    for (const [mark] of op.matchAll(/&&|\|\||\|&|[;&|()\n]/g)) {
      const pipe = mark === "|" || mark === "|&";
      if (pipe) this.values = this.pipeline;
      else if (mark === "&") this.values = this.list;
      else if (mark === "(") this.outer.push([this.values, this.list, this.pipeline, this.piped]);
      else if (mark === ")" && this.outer.length) {
        [this.values, this.list, this.pipeline, this.piped] = this.outer.pop();
        continue;
      }
      this.piped = pipe;
      if (!pipe) this.pipeline = this.values;
      if (!pipe && mark !== "&&" && mark !== "||") this.list = this.values;
    }
  }

  // 本体が値を追跡するのは、コマンドより前に並んだ代入だけなので、何かを実行した後の代入は値が分からないものとして扱う
  set(name, value) {
    this.values = new Map(this.values).set(name, this.ran || this.piped ? null : value);
  }
}

// 先頭の代入とキーワードを除き、コマンド名と引数に分ける。rm の引数を展開する時点の代入を assigned に入れる
function split(words, state) {
  state.separate(words.op);
  const own = [];
  let n = 0;
  for (; n < words.length; n += 1) {
    const t = text(words[n]);
    const m = /^([A-Za-z_]\w*)=(.*)$/s.exec(t);
    if (m) own.push([m[1], m[2]]);
    else if (!PREFIXES.has(t)) break;
  }
  const name = n < words.length ? text(words[n]) : "";
  const args = words.slice(n + 1);
  // D=x command の形の代入は、そのコマンドの環境変数になるだけで、同じ行の $D の展開には使われない
  if (!name) for (const [key, value] of own) state.set(key, value);
  else state.ran = true;
  if (["unset", "read"].includes(name)) for (const arg of args) state.set(text(arg), null);
  if (name === "for" && args.length) state.set(text(args[0]), null);
  return { op: words.op, name, args, assigned: state.values };
}

// 引用符の中の * や $ を、展開されない文字として "_" に置き換えた文字列
const active = (word) =>
  word.map(({ c, q }) => (("*?[".includes(c) && q) || (c === "$" && q === "'") ? "_" : c)).join("");

function unsafeTarget(target, movesDirectory, assigned) {
  if (movesDirectory && !/^[/~$\u0000]/.test(target) && /\/\*\/?$/.test(target)) return "cd";
  // 変数が空なら / の直下を指す形。${VAR:?} と、同じコマンドで値を直接代入した変数は除く
  const m = /^\$(?:(\w+)|\{(\w+)\})\/([^/]*)\/?$/.exec(target);
  if (m && (m[3] === "" || /[*?[$]/.test(m[3]))) {
    const value = assigned.get(m[1] ?? m[2]);
    if (!value || /[$\u0000]/.test(value) || (value.startsWith("/") && resolve(value) === "/")) return "variable";
  }
  return null;
}

// cd /絶対パス && … && rm の形。行き先が作業ディレクトリの中なら、本体も確認を求めない
function followsKnownDirectory([first, ...rest], cwd) {
  return Boolean(cwd) && first.name === "cd" && first.op === "" && first.args.length === 1 &&
    /^\/[^$*?[\u0000]*$/.test(active(first.args[0])) &&
    `${resolve(text(first.args[0]))}/`.startsWith(`${resolve(cwd)}/`) &&
    rest.every(({ op }) => op.replaceAll("\n", "") === "&&");
}

function inspect(command, cwd) {
  const state = new Assignments();
  const parsed = parse(command);
  for (const word of parsed.flat()) {
    const m = /\$\{\([^)]*\)/.exec(active(word));
    if (m) return { why: "zshFlags", target: `${m[0]}…}` };
  }
  const commands = parsed.map((words) => split(words, state));
  const moves = commands.filter(({ name }) => ["cd", "pushd", "popd"].includes(name)).length;
  for (const [n, { name, args, assigned }] of commands.entries()) {
    if (!/^(?:.*\/)?(?:rm|rmdir)$/.test(name)) continue;
    const movesDirectory = moves > 0 && !(moves === 1 && followsKnownDirectory(commands.slice(0, n + 1), cwd));
    for (const arg of args) {
      const why = unsafeTarget(active(arg), movesDirectory, assigned);
      if (why) return { why, target: text(arg).replaceAll(SUBST, "$(…)") };
    }
  }
  return null;
}

const REASONS = {
  zshFlags: "zsh 固有の展開フラグは、Claude Code 本体が解釈を確定できず、本人に確認を求めます。フラグを使わない書き方（行ごとに渡すなら | xargs や while IFS= read -r）に書き直してください。",
  cd: "rm の対象です。同じコマンドに cd があり、相対パスがどこを指すか実行前に確定できません。対象のディレクトリを確認し、変数を使わない絶対パスで rm を書き直してください。",
  variable: "rm の対象です。変数が空か / だと、/ の直下を削除する形です（コマンドを実行した後や、サブシェル、パイプ、バックグラウンドの中で代入した変数は、Claude Code 本体が値を追跡しません）。変数を使わない絶対パスで書くか、\"${VAR:?}\"/* のように空ならエラーで停止する形に書き直してください。",
};

try {
  const { tool_input: input, cwd } = JSON.parse(readFileSync(0, "utf8"));
  const found = input?.command ? inspect(input.command, cwd) : null;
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
  // 解釈できないときは何も出力せず、本体の判断に任せる
}
