// フックが共通で使う、シェルのコマンド文字列のパーサー。
export const PREFIXES = new Set(["then", "do", "else", "elif", "if", "while", "until", "!", "{", "time", "command", "builtin", "exec", "sudo", "env"]);
export const SUBST = "\u0000"; // コマンド置換の結果が入る場所

// シェルの文字列を単純コマンドの配列に変換する。単語は { c: 文字, q: "" | "'" | '"' } の配列。
// コマンドの op は、直前のコマンドとの区切り（"&&"、";" など。先頭は空）
export function parse(src) {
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
    } else if (src.startsWith("<<<", i)) {
      for (const x of "<<<") add(x, "");    // here-string はヒアドキュメントではない
      i += 3;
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

export const text = (word) => word.map((x) => x.c).join("");
