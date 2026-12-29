// Claude Code と Codex の PreToolUse フック。戻せない操作のうち、対象が広いか、対象を実行前に確定できない書き方を拒否し、エージェントに書き直させる。
// - プロセスの停止: pkill と killall、ほかのコマンドの出力をそのまま渡す kill（| xargs kill、kill $(…)）、プロセスグループや全プロセスに送る kill。
//   macOS の pkill はパターンより後ろのオプションを解釈しないので、pkill -f x -u $USER は、ユーザー名を含むプロセスをすべて停止する
// - Docker: ボリュームをまとめて削除する prune と、本体の作業ツリーでの compose down -v
// - Git: 本体の作業ツリーで、コミットしていない変更を消す操作（reset --hard、clean -f、checkout -- 、restore、stash drop）と stash clear
// - 端末: cmux のワークスペースをまとめて閉じる操作、tmux kill-server
// - DB: dropdb と DROP DATABASE
// - マシン: shutdown、reboot、launchctl bootout、osascript でのアプリの終了
// - rsync --delete: dry-run で削除の対象を確かめてから、RSYNC_DELETE_CHECKED=1 を付けて実行させる
// linked worktree の中は、エージェント自身の作業場所なので、Git と compose down -v を許可する。
// フックが読むのは Bash に渡すコマンドの文字列だけで、スクリプトの中やヒアドキュメントの本文（ssh host <<EOF など）から呼ぶコマンドは拒否できない。
import { readFileSync, statSync } from "node:fs";
import { dirname, resolve } from "node:path";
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
  return { assigned: words.slice(0, n).filter(assignment), name: base(words[n] ?? ""), args: words.slice(n + 1) };
}

// ディレクトリが、Git の本体の作業ツリー（main）、linked worktree、リポジトリの外（none）のどれにあるか
function tree(dir) {
  if (!dir) return "unknown";
  for (let d = dir; ; d = dirname(d)) {
    try {
      if (statSync(`${d}/.git`).isDirectory()) return "main";
      return readFileSync(`${d}/.git`, "utf8").includes("/worktrees/") ? "worktree" : "main";
    } catch {
      if (d === dirname(d)) return "none";
    }
  }
}
// ほかのセッションや本人と共有している場所（分からないときも、共有しているものとして扱う）
const shared = (dir) => ["main", "unknown"].includes(tree(dir));
const literal = (word) => !/[$*?\u0000]/.test(word);
// state のディレクトリから見た path。接続先（ssh）のパスと、展開しないと分からないパスは null
function within({ dir, remote }, path) {
  if (remote || !literal(path)) return null;
  if (path === "~" || path.startsWith("~/")) return process.env.HOME ? resolve(process.env.HOME, path.slice(2)) : null;
  return !path.startsWith("~") && (dir || path.startsWith("/")) ? resolve(dir ?? "/", path) : null;
}
const exists = (dir) => { try { return statSync(dir).isDirectory(); } catch { return false; } };
// -- より前にあるオプション。値を取るオプション（短いものは letters、長いものは long）の値は除く。-fenode は -f と、-e の値の node
function options(args, letters = "", long = /^$/) {
  const found = [];
  for (let n = 0; n < args.length && args[n] !== "--"; n += 1) {
    if (long.test(args[n])) n += 1;
    else if (/^-[A-Za-z]/.test(args[n])) {
      const at = [...args[n]].findIndex((c, i) => i > 0 && letters.includes(c));
      if (at < 0) found.push(args[n]);
      else {
        if (at > 1) found.push(args[n].slice(0, at));
        if (at === args[n].length - 1) n += 1;
      }
    } else if (args[n].startsWith("-")) found.push(args[n]);
  }
  return found;
}
const RSYNC_VALUED = /^--(?:exclude|include|filter|rsh|[\w-]+-from|backup-dir|link-dest|compare-dest|copy-dest|log-file|out-format|chmod|chown|suffix|temp-dir|partial-dir|password-file|port|bwlimit|max-size|min-size|timeout|rsync-path)$/;
const short = (args, letter) => args.some((arg) => new RegExp(`^-[A-Za-z]*${letter}`).test(arg));

function git(args, state, assigned) {
  let { dir } = state;
  // 操作の対象を別の場所に向ける指定があれば、場所を確定できないものとして扱う
  if (assigned.some((a) => /^GIT_(?:DIR|WORK_TREE)=/.test(a)) || args.some((arg) => /^--(?:git-dir|work-tree)(?:=|$)/.test(arg))) dir = null;
  let n = 0;
  for (; n < args.length && args[n].startsWith("-"); n += 1) {
    if (args[n] === "-C") dir = dir && within({ ...state, dir }, args[n + 1] ?? "$");
    if (["-C", "-c", "--git-dir", "--work-tree", "--namespace"].includes(args[n])) n += 1;
  }
  const [sub, ...rest] = args.slice(n);
  if (sub === "stash" && rest[0] === "clear") return { why: "stash", target: "git stash clear" };
  const discards = {
    reset: () => rest.includes("--hard"),
    clean: () => {
      const flags = options(rest, "e", /^--exclude$/);
      return (short(flags, "f") || flags.includes("--force")) && !short(flags, "n") && !flags.includes("--dry-run");
    },
    checkout: () => rest.includes("--") || rest.includes(".") || short(rest, "f") || rest.includes("--force"),
    restore: () => rest.includes("--worktree") || short(rest, "W") || !(rest.includes("--staged") || short(rest, "S")),
    stash: () => rest[0] === "drop",
  }[sub];
  return discards?.() && shared(dir) ? { why: "git", target: `git ${sub}` } : null;
}

function compose(args, state, assigned) {
  let { dir } = state;
  let named = assigned.some((a) => /^COMPOSE_(?:PROJECT_NAME|FILE)=/.test(a));
  let file = false;
  let n = 0;
  for (; n < args.length && args[n].startsWith("-"); n += 1) {
    // -f と -p は、値を続けて書ける（-fcompose.yml）
    const [option, inline] = /^-[fp]./.test(args[n]) ? [args[n].slice(0, 2), args[n].slice(2)] : args[n].split(/=(.*)/s);
    const value = inline ?? args[n + 1] ?? "$";
    // プロジェクトのディレクトリは、--project-directory か、最初の -f のファイルがある場所
    if (option === "--project-directory") { dir = within(state, value); file = true; }
    else if (option === "-f" || option === "--file") { if (!file) dir = within(state, value) && dirname(within(state, value)); file = true; }
    else if (option === "-p" || option === "--project-name") named = true;
    else if (!["--env-file", "--profile", "--parallel", "--ansi", "--progress"].includes(option)) continue;
    if (inline === undefined) n += 1;
  }
  const [sub, ...rest] = args.slice(n);
  if (sub !== "down" || !(short(rest, "v") || rest.includes("--volumes"))) return null;
  return named || shared(dir) ? { why: "composeDown", target: "docker compose down -v" } : null;
}

function docker(args, state, assigned) {
  let n = 0;
  for (; n < args.length && args[n].startsWith("-"); n += 1) {
    if (["-H", "--host", "-c", "--context", "--config", "-l", "--log-level"].includes(args[n])) n += 1;
  }
  const [sub, action, ...rest] = args.slice(n);
  if (args.some((arg) => base(arg) === "dropdb")) return { why: "database", target: "dropdb" };
  if (sub === "compose") return compose(args.slice(n + 1), state, assigned);
  if ((sub === "volume" || sub === "system") && action === "prune") return { why: "prune", target: `docker ${sub} prune` };
  if (sub === "volume" && action === "rm" && rest.some((arg) => arg.includes(SUBST))) return { why: "prune", target: "docker volume rm $(…)" };
  return null;
}

// コマンド名と引数が確定した単純コマンドを判定する。state.piped は、xargs が渡す引数（ほかのコマンドの出力）で実行されること
function judge(name, args, assigned, state) {
  if (name === "pkill" || name === "killall") return { why: "pattern", target: name };
  if (name === "kill") {
    const why = unsafeKill(args, state.piped);
    return why && { why, target: "kill" };
  }
  if (name === "git") return git(args, state, assigned);
  if (name === "docker") return docker(args, state, assigned) ?? sql(name, args);
  if (name === "docker-compose") return (args.some((arg) => base(arg) === "dropdb") ? { why: "database", target: "dropdb" } : compose(args, state, assigned)) ?? sql(name, args);
  if (name === "cmux") {
    let n = 0;
    for (; n < args.length && args[n].startsWith("-"); n += 1) if (["--id-format", "--socket", "--password"].includes(args[n])) n += 1;
    const [sub, action] = args.slice(n);
    if (sub === "close-window") return { why: "close", target: "cmux close-window" };
    if (sub === "workspace-group" && action === "delete" && args.includes("--close-workspaces")) return { why: "close", target: "cmux workspace-group delete --close-workspaces" };
    if (sub === "close-workspace" && ((state.closes.n += 1) > 1 || state.piped || state.loop)) return { why: "close", target: "cmux close-workspace" };
  }
  if (name === "tmux" && (args.includes("kill-server") || (args.includes("kill-session") && args.includes("-a")))) return { why: "close", target: `tmux ${args[0]}` };
  if (name === "dropdb") return { why: "database", target: name };
  if (["shutdown", "reboot", "halt"].includes(name)) return { why: "power", target: name };
  if (name === "pmset" && args.includes("sleepnow")) return { why: "power", target: "pmset sleepnow" };
  if (name === "launchctl" && ["bootout", "unload", "remove"].includes(args[0])) return { why: "launchctl", target: `launchctl ${args[0]}` };
  if (name === "osascript" && /\bquit\b|shut ?down|restart|log ?out/i.test(args.join(" "))) return { why: "power", target: "osascript" };
  if (name === "rsync" && !assigned.includes("RSYNC_DELETE_CHECKED=1")) {
    const flags = options(args, "efBT", RSYNC_VALUED);
    if (flags.some((arg) => /^--del(?:ete.*)?$/.test(arg)) && !short(flags, "n") && !flags.includes("--dry-run")) return { why: "rsync", target: "rsync --delete" };
  }
  return sql(name, args);
}

const DROP = /\bdrop\s+database\b/i;
const CLIENTS = ["psql", "mysql", "mariadb"];
function sql(name, args) {
  const runs = ["psql", "mysql", "mariadb", "docker", "docker-compose", "kubectl"].includes(name);
  return runs && DROP.test(args.join(" ")) ? { why: "database", target: "DROP DATABASE" } : null;
}

function inspectWords(words, state, inherited = [], op = "") {
  const found = command(words);
  const { name, args } = found;
  const assigned = [...inherited, ...found.assigned];
  if (["for", "while", "until"].includes(words[0])) state.loop = true;
  if (words[0] === "done") state.loop = false;
  if (name === "cd" || name === "pushd") {
    const to = args.find((arg) => !arg.startsWith("-"));
    // 移動に失敗すると、続きは元のディレクトリで実行されるので、存在しない行き先は分からないものとして扱う
    // && や || の後ろの cd は実行されるとは限らないので、同じく分からないものとして扱う
    const dir = to && !/&&|\|\|/.test(op) ? within(state, to) : null;
    state.dir = dir && exists(dir) ? dir : null;
  } else if (name === "popd") {
    state.dir = null;
  } else if (RUNNERS.has(name)) {
    if (name === "command" && /^-[vV]+$/.test(args[0] ?? "")) return null;
    // オプションとその値、代入、timeout の秒数を除いた先頭が、実行されるコマンド
    const valued = RUNNERS.get(name);
    let { dir } = state;
    let n = 0;
    for (; n < args.length; n += 1) {
      // env -C と sudo -D は、実行するディレクトリを変える
      if ((name === "env" && args[n] === "-C") || (name === "sudo" && args[n] === "-D")) dir = within(state, args[n + 1] ?? "$");
      if (/^-[A-Za-z]+$/.test(args[n]) && valued.includes(args[n].at(-1))) n += 1;
      else if (assignment(args[n])) assigned.push(args[n]);
      else if (!args[n].startsWith("-") && !(name === "timeout" && /^[\d.]+[smhd]?$/.test(args[n]))) break;
    }
    return inspectWords(args.slice(n), { ...state, dir, piped: state.piped || name === "xargs" }, assigned);
  } else if (SHELLS.has(name)) {
    const n = args.findIndex((arg) => /^-[A-Za-z]*c[A-Za-z]*$/.test(arg));
    if (n >= 0 && args[n + 1] !== undefined) return inspect(args[n + 1], { ...state });
  } else if (name === "eval") {
    return inspect(args.join(" "), { ...state });
  } else if (name === "trap") {
    return inspect(args.find((arg) => !arg.startsWith("-")) ?? "", { ...state });
  } else if (name === "ssh") {
    // 接続先より後ろの引数は、空白でつないで接続先のシェルに渡される。接続先のディレクトリは分からない
    let n = 0;
    while (n < args.length && args[n].startsWith("-")) n += SSH_VALUE.test(args[n]) ? 2 : 1;
    return inspect(args.slice(n + 1).join(" "), { ...state, dir: null, remote: true });
  }
  return judge(name, args, assigned, state);
}

function inspect(source, state) {
  let parsed;
  try {
    parsed = parse(source);
  } catch {
    // 解釈できないコマンドは、文字の一致だけで判定する
    const m = /(?:^|[\s;&|(`/\\])(pkill|killall)(?=\s|$)/.exec(source);
    return m && { why: "pattern", target: m[1] };
  }
  // サブシェルとコマンド置換（( ) の中）の cd は、外のシェルには残らない
  const outer = [];
  let said = "";    // 直前のコマンドが echo か printf のときの、その引数
  for (const words of parsed) {
    for (const mark of words.op) {
      if (mark === "(") outer.push(state.dir);
      else if (mark === ")" && outer.length) state.dir = outer.pop();
    }
    const plain = withoutRedirects(words);
    const found = inspectWords(plain, state, [], words.op);
    if (found) return found;
    // echo 'DROP DATABASE x' | psql と psql <<< 'DROP DATABASE x' のように、DB のクライアントに渡す SQL
    const raw = words.map(text);
    const client = raw.some((word) => CLIENTS.includes(base(word)));
    const piped = /^\|&?\s*$/.test(words.op) ? said : "";
    said = ["echo", "printf"].includes(command(plain).name) ? raw.join(" ") : "";
    if (client && said === "" && DROP.test(`${piped} ${raw.join(" ")}`)) return { why: "database", target: "DROP DATABASE" };
  }
  return null;
}

const HOW = "pgrep -fl や lsof で対象を表示し、自分が起動したプロセスであることを PID とコマンドで確かめてから、kill <PID> で 1 つずつ停止してください。";
const ASK = "必要なら、理由を添えて本人に実行を依頼してください（本人は、入力欄で先頭に ! を付けて実行できます）。";
const REASONS = {
  pattern: `名前やパターンに一致するプロセスをまとめて停止するコマンドで、ほかのセッションや本人のアプリを巻き込みます（macOS の pkill は、パターンより後ろに書いたオプションもパターンとして扱います）。${HOW}`,
  piped: `ほかのコマンドの出力を、確かめずに kill へ渡す形です。${HOW}`,
  substitution: `コマンド置換の結果を、確かめずに kill へ渡す形です。${HOW}`,
  group: `PID が 0 か負の数だと、プロセスグループや、権限のあるすべてのプロセスにシグナルを送ります。${HOW}`,
  git: `本体の作業ツリー（または場所を確定できないディレクトリ）で、コミットしていない変更を消す操作です。ほかのセッションや本人の変更が消えます。自分の変更だけを戻すなら、ファイルを指定して編集し直すか、自分の worktree の中で実行してください。${ASK}`,
  stash: `stash はすべての worktree で共有されていて、ほかのセッションや本人の退避も消えます。${ASK}`,
  prune: `ボリュームをまとめて削除する操作で、ほかのプロジェクトの DB のデータも消えます。docker volume ls で確かめ、自分が作ったボリュームだけを docker volume rm <名前> で削除してください。`,
  composeDown: `本体の作業ツリー（または場所を確定できないディレクトリ）のプロジェクトのボリュームを削除する操作で、DB のデータが消えます。コンテナだけなら -v を外し、データも消すなら自分の worktree の中で実行してください。${ASK}`,
  close: `ほかのセッションが動いている端末をまとめて閉じる操作です。自分が作ったものだけを、cmux tree で確かめてから 1 回に 1 つずつ閉じてください。${ASK}`,
  database: `データベースを丸ごと削除する操作です。${ASK}`,
  power: `マシンやアプリを停止する操作で、動いているセッションがすべて止まります。${ASK}`,
  launchctl: `サービスの登録を外す操作です。${ASK}`,
  rsync: "送り先にだけあるファイルを削除する操作です。先に同じコマンドに --dry-run --itemize-changes を付けて実行し、削除されるもの（*deleting の行）を確かめてください。確かめたら、RSYNC_DELETE_CHECKED=1 rsync … のように先頭に付けて実行してください。",
};

try {
  const { tool_input: input, cwd } = JSON.parse(readFileSync(0, "utf8"));
  const state = { piped: false, loop: false, remote: false, dir: typeof cwd === "string" ? cwd : null, closes: { n: 0 } };
  const found = typeof input?.command === "string" ? inspect(input.command, state) : null;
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
