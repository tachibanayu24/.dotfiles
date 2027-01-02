// fleet: ワークスペースの一覧。右の Dock に表示する状況ボード（agent-board）と見た目をそろえる。
// cmux 同梱の workspaces テンプレートがベースで、グループ、ドラッグでの並べ替え、
// 右クリックのメニューはそのまま使っている。変更したのは見た目（下の「見た目」のセクションと各行）。
//
//   - 上に、時計と稼働計。針は、実行中のエージェントの数を指す。横に、現在の状態の継続時間、
//     直近 30 分の稼働率と最高値
//   - その下に、マシンの状態（バッテリー、CPU、メモリ、GPU、ディスク、通信量）と GitHub の件数。数値は cmux/sidebar-feed.py が渡す
//   - 別のマシンで開発するときの接続先（REMOTE_DEV_HOST）があれば、その下に区切って、接続先の状態を表示する
//     （スワップ、CPU、メモリ、GPU、ディスク、通信量）。接続できなければ OFFLINE。接続先があるときは、稼働計をマシンごとに
//     1 つずつ並べる（左がこのマシン、右が接続先）
//   - 一覧の下に、Docker の使用状況（全体と、compose のプロジェクトごとの内訳）。接続先にコンテナがあれば、その下に、接続先の分を
//     マシンの名前を付けて表示する
//   - 行の塗りはワークスペースの色。選択中の行は明るくする
//   - 状態はタイトルの左の番号（Cmd+数字で移動できる番号）の色だけで表す（緑: 実行中、紫: ターン終了、黄: 返事待ち）。
//     番号の無い行は色の点にする。
//     経過時間や使用率などセッションの詳細は右のボードに表示し、このサイドバーには重複して表示しない
//   - 2 行目は場所の情報。ブランチ（変更があれば印）、プルリクエストの番号、タブの数、ポート、直近 3 分の稼働のグラフ
//   - 3 行目は負荷。ワークスペースの端末で実行中のプロセスの CPU とメモリ。高くなると黄、赤にする。
//     別のマシンに接続したワークスペース（cmux ssh）は、プロセスが手元に無いので、代わりに接続先の名前を表示する
//   - 返事待ちのときだけ、ラベルを表示して行の枠線と一緒に明滅させる
//
// アニメーションは 1 秒刻み（サイドバーが使える時計が 1 秒ごとに進むため）。回転などの動きは付けず、
// 進む時計と伸びるグラフで、稼働中であることを表す。
//
// 試すとき:     cmux sidebar open fleet
// 使うとき:     cmux sidebar select fleet
// 元に戻すとき: サイドバーの開閉ボタンを右クリックして選び直す

// --- 見た目 ----------------------------------------------------------------------
// Tokyo Night。端末（ghostty/config）と同じ色
const BG = "#1a1b26";
const TEXT = "#c0caf5";
const SUBTEXT = "#a9b1d6";
const FAINT = "#7982a9";
const GHOST = "#3b4261";
const NEUTRAL = "#414868"; // 色を付けていないワークスペースの選択色
// 状態ごとの色。右のボードと同じにしてある
const STATE = {
  needs_input: { color: "#e0af68" },
  working: { color: "#9ece6a" },
  idle: { color: "#bb9af7" },
  ended: { color: "#565f89" },
};
const RANK = { needs_input: 4, working: 3, idle: 2, ended: 1 };

const BUCKET = 15; // グラフの 1 列が表す秒数（点字 1 文字が 2 列）
const ROW_CELLS = 6; // 行のグラフ: 12 列 = 3 分
const KEEP = ROW_CELLS * 2; // 保持する列の数
// グラフの色。下の点から上の点へ
const HEAT = ["#73daca", "#9ece6a", "#9ece6a", "#e0af68"];

function rgb(hex) {
  const m = /^#?([0-9a-f]{6})/i.exec(hex || "");
  if (!m) return null;
  const n = parseInt(m[1], 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

// hex を target に t（0〜1）の割合だけ近づけた色
function mix(hex, target, t) {
  const a = rgb(hex);
  const b = rgb(target);
  if (!a || !b) return hex;
  return "#" + a.map((v, i) => Math.round(v + (b[i] - v) * t).toString(16).padStart(2, "0")).join("");
}

const tintOf = (w) => (w && rgb(w.color) ? "#" + /^#?([0-9a-f]{6})/i.exec(w.color)[1] : null);

// ブランチ名の色。main などの基幹ブランチ以外なら青。選択中の行は背景が明るいので、一段明るい文字にする
const branchColor = (w) => (offTrunk(w) ? "#7aa2f7" : isSelected(w) ? SUBTEXT : FAINT);

// 行の塗り。選択していない行は色を透過させて目立たなくし、選択中は同じ色を明るくする
function rowFill(w, selected, hovered) {
  const tint = tintOf(w);
  if (!tint) return selected ? NEUTRAL : (hovered ? "#7f7f7f24" : "#7f7f7f12");
  // 選択中は少しだけ明るくする。明るくしすぎると、薄い色で書いたブランチ名が読めなくなる
  if (selected) return mix(tint, TEXT, 0.08);
  return tint + (hovered ? "cc" : "80");
}

const list = (v) => (Array.isArray(v) ? v : []);
const num = (v) => (typeof v === "number" && Number.isFinite(v) ? v : null);
const now = () => Math.floor(num(data.clock()?.epoch) ?? 0); // 1 秒ごとに進む

const SYS_MARK = "@sys ";
const REMOTE_MAX_AGE = 60;
const SYS_STALE = 30; // これより古い数値は表示しない（秒）
const ageOf = (at) => (num(at) !== null && at <= now() ? now() - at : Infinity);
// 説明文の一部が欠けていても、ほかの項目や内訳の行は表示できるようにする
function readings(machine) {
  const values = { ...machine };
  for (const key of ["bat", "swap", "cpu", "mem", "gpu", "disk"]) {
    if (num(values[key]?.pct) === null) values[key] = null;
  }
  if (num(values.net?.down) === null || num(values.net?.up) === null) values.net = null;
  const d = values.docker;
  if (!Number.isInteger(d?.n) || d.n < 0) values.docker = null;
  else {
    const disk = Array.isArray(d.disk) && num(d.disk[0]) !== null && num(d.disk[1]) !== null ? d.disk : null;
    const top = list(d.top).filter((row) => Array.isArray(row) && typeof row[0] === "string"
      && Number.isInteger(row[1]) && num(row[2]) !== null);
    values.docker = { n: d.n, cpu: num(d.cpu), mem: num(d.mem), cap: num(d.cap), disk, top, more: num(d.more) };
  }
  return values;
}

const sysData = computed(() => {
  let latest = null;
  for (const w of list(data.workspaces())) {
    const note = String(w.description || "");
    if (!note.startsWith(SYS_MARK)) continue;
    try {
      const parsed = JSON.parse(note.slice(SYS_MARK.length));
      if (ageOf(parsed?.at) !== Infinity && (!latest || parsed.at > latest.at)) latest = parsed;
    } catch (e) { /* 書き込み途中のデータは無視する */ }
  }
  const remote = latest?.remote;
  const expired = remote?.at != null && ageOf(remote.at) > REMOTE_MAX_AGE;
  if (ageOf(latest?.at) < SYS_STALE) {
    const values = readings(latest);
    for (const key of ["bat", "cpu", "mem", "gpu", "disk", "net", "load"]) {
      if (ageOf(latest.collectedAt?.[key] ?? latest.at) >= SYS_STALE) values[key] = null;
    }
    if (remote) values.remote = expired ? { name: remote.name, up: false } : readings(remote);
    return values;
  }
  // 手元の収集とは別に、接続先の最終成功時刻から期限を判定する
  if (remote?.at != null) return { name: latest.name, remote: expired ? { name: remote.name, up: false } : readings(remote) };
  // 収集が止まっても所属先は変わらないので、マシン名だけは残す
  return latest?.remote?.name ? { name: latest.name, remote: { name: latest.remote.name } } : null;
});

// cmux の w.id は UUID.uuidString。CLI や環境変数から得た UUID とは、大文字と小文字をそろえて照合する。
function groupAgents(rows, remoteName = null) {
  if (!Array.isArray(rows)) return null;
  const visible = new Set(list(data.workspaces()).filter((w) => (w.remote?.target || null) === remoteName
    && w.remote?.connected !== false).map((w) => w.id.toLowerCase()));
  const groups = new Map();
  for (const row of rows) {
    if (typeof row?.phase !== "string" || (row.workspaceId != null && typeof row.workspaceId !== "string")) return null;
    const id = row.workspaceId?.toLowerCase();
    // 行のないセッション（別ウィンドウやバックグラウンド）も稼働計には数える
    const key = visible.has(id) ? id : null;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push({
      kind: row.agent ?? "claude",
      status: ({ busy: "working", waiting: "needs_input" })[row.phase] ?? row.phase,
      sinceEpoch: row.sinceEpoch, lastActivityAt: row.lastActivityAt, surfaceId: row.surfaceId,
    });
  }
  return groups;
}

const boardAgents = computed(() => {
  const sys = sysData();
  return ageOf(sys?.collectedAt?.agents ?? sys?.at) < SYS_STALE ? groupAgents(sys?.agents) : null;
});
const remoteAgents = computed(() => {
  const remote = sysData()?.remote;
  return remote?.up ? groupAgents(remote.agents, remote.name) : null;
});

// cmux に終了の通知が届かないことがある。手元の Claude も agent-board が失効したときに古い状態を復活させない
const STUCK = 600;
// 開始時刻も最終更新も無ければ、実行中の状態を最初に観測した時刻から数える
let observed = new Map();
const agentKey = (w, a, index) => JSON.stringify([w.id, a.kind, a.id ?? a.surfaceId ?? index]);
function observe(workspaces, t) {
  const current = new Map();
  for (const w of workspaces) {
    if (remoteOf(w)?.connected === false) continue;
    list(w.agents).forEach((a, index) => {
      if (a.status !== "working" || num(a.lastActivityAt) !== null || num(a.sinceEpoch) !== null) return;
      const key = agentKey(w, a, index);
      current.set(key, observed.get(key) ?? t);
    });
  }
  observed = current;
}

function stuck(w, a, index) {
  if (a.status !== "working" || (remoteOf(w) && a.kind === "claude")) return false;
  const at = num(a.lastActivityAt) ?? num(a.sinceEpoch) ?? observed.get(agentKey(w, a, index));
  return at != null && now() - at > STUCK;
}

const paneId = (a) => a.surfaceId ? String(a.surfaceId).toLowerCase() : null;
const isCodex = (a) => a.kind === "codex";

function mergeCodex(rows, native) {
  if (!rows.length) return native;
  // ID が一致したペインを先に確定し、残りだけを照合する
  const boardIds = new Set(rows.map(paneId).filter(Boolean));
  const rest = native.filter((a) => !boardIds.has(paneId(a)));
  if (!rest.length) return rows;
  const nativeIds = new Set(native.map(paneId).filter(Boolean));
  const missingId = rest.some((a) => !paneId(a));
  const pending = rows.filter((row) => !paneId(row) || (missingId && !nativeIds.has(paneId(row))));
  // 片方の ID が無い場合は双方の候補が 1 件ずつのときだけ差し替える
  if (pending.length === 1) {
    const candidates = rest.filter((a) => !paneId(a) || !paneId(pending[0]));
    if (candidates.length === 1) return [...rows, ...rest.filter((a) => a !== candidates[0])];
  }
  // 対応が曖昧なときは cmux の各ペインを残す
  return [...rows.filter((row) => !pending.includes(row)), ...rest];
}

function agentsOf(w) {
  // 切断中は終了や返事の通知も届かないので、切断前の状態は使わない
  if (remoteOf(w)?.connected === false) return [];
  const native = list(w?.agents).filter((a, index) => !stuck(w, a, index));
  const far = isFar(w);
  if (far && sysData().remote.up === false) return [];
  const board = far ? remoteAgents() : remoteOf(w) ? null : boardAgents();
  if (!board || !w) return native;
  const rows = board.get(w.id.toLowerCase()) ?? [];
  if (far && rows.length === 0) return native;
  const covered = (a) => rows.some((row) => row.kind === a.kind &&
    (!row.surfaceId || !a.surfaceId || paneId(row) === paneId(a)));
  return [
    ...rows.filter((row) => !isCodex(row)),
    ...mergeCodex(rows.filter(isCodex), native.filter(isCodex)),
    ...native.filter((a) => !isCodex(a) && (far || a.kind !== "claude") && !covered(a)),
  ];
}

// 本人の対応が最も必要な状態のエージェントを 1 つ返す
function lead(w) {
  let best = null;
  for (const a of agentsOf(w)) {
    if (!STATE[a.status]) continue;
    if (!best || RANK[a.status] > RANK[best.status]) best = a;
  }
  return best;
}

const stateOf = (w) => STATE[lead(w)?.status] ?? null;
const prOf = (w) => (w?.pr && num(w.pr.number) !== null ? w.pr : null);
// 未読バッジの直径
const BADGE = 15;
const unreadText = (w) =>
  Text(() => (w()?.unread > 0 ? String(w().unread) : "")).font("caption2").bold();
const PR_COLOR = { open: "#9ece6a", merged: "#bb9af7", closed: "#f7768e" };
const isWaiting = (w) => lead(w)?.status === "needs_input";
// 返事待ちは 1 秒ごとに明滅させて目立たせる
const blink = (w) => (isWaiting(w) && now() % 2 === 1 ? 0.4 : 1);

// 返事待ちの行は、選んでいなくても枠線を状態の色にする
function rowBorder(w, selected) {
  if (isWaiting(w)) return STATE.needs_input.color + (now() % 2 === 1 ? "55" : "cc");
  // 別のマシンのワークスペースは、選んでいなくても枠線で見分けられるようにする
  if (remoteOf(w)) return remoteOf(w).connected === false ? LOAD_HIGH : REMOTE_NEON;
  if (!selected) return null; // 枠線を描かない
  return mix(tintOf(w) || NEUTRAL, TEXT, 0.55);
}

// --- 稼働の履歴と点字のグラフ ---------------------------------------------------------
// 履歴はこのサイドバーの中に保持し、時計が進むたびに 1 回だけ記録する。そのためグラフは
// サイドバーを読み込んだ時点から始まる。既に実行中のエージェントは、開始した時刻まで遡って埋める。
// wsId -> Map(列 -> { n: 記録した回数, busy: そのうち実行中だった回数 })
const history = new Map();
let lastSampled = -1;

function sample(workspaces, t) {
  observe(workspaces, t);
  const bucket = Math.floor(t / BUCKET);
  const live = new Set(workspaces.map((w) => w.id));
  for (const id of Array.from(history.keys())) if (!live.has(id)) history.delete(id);
  for (const w of workspaces) {
    const agents = agentsOf(w);
    let h = history.get(w.id);
    if (!h) {
      h = new Map();
      for (const a of agents) {
        const since = num(a.sinceEpoch);
        if (a.status !== "working" || since === null || since >= t) continue;
        for (let b = Math.max(bucket - KEEP + 1, Math.floor(since / BUCKET)); b < bucket; b += 1) {
          h.set(b, { n: 1, busy: 1 });
        }
      }
      history.set(w.id, h);
    }
    const slot = h.get(bucket) ?? { n: 0, busy: 0 };
    slot.n += 1;
    if (agents.some((a) => a.status === "working")) slot.busy += 1;
    h.set(bucket, slot);
    for (const b of Array.from(h.keys())) if (b <= bucket - KEEP || b > bucket) h.delete(b);
  }
}

// 時計が進んだら履歴を記録する。グラフは tick を参照するので、記録したあとに再描画される
const tick = computed(() => {
  const t = now();
  if (t > 0 && t !== lastSampled) {
    sample(list(data.workspaces()), t);
    lastSampled = t;
  }
  return t;
});

// 各列で実行中だった割合（0〜1）。新しいものが最後
function duty(h, count, bucket) {
  const out = [];
  for (let b = bucket - count + 1; b <= bucket; b += 1) {
    const slot = h && h.get(b);
    out.push(slot && slot.n ? slot.busy / slot.n : 0);
  }
  return out;
}

// 点字 1 文字は横 2 列、縦 4 点。下から何点目までを点灯させるかを列ごとに受け取り、
// 点の高さごとの文字列に分けて返す（高さごとに色を変えるため）。[最下段, 1 点目 .. 4 点目]
const LEFT_DOTS = [0x40, 0x04, 0x02, 0x01];
const RIGHT_DOTS = [0x80, 0x20, 0x10, 0x08];

function brailleLayers(levels) {
  const layers = ["", "", "", "", ""];
  for (let c = 0; c + 1 < levels.length; c += 2) {
    const l = Math.max(0, Math.min(4, levels[c]));
    const r = Math.max(0, Math.min(4, levels[c + 1]));
    layers[0] += String.fromCharCode(0x2800 + (l === 0 ? LEFT_DOTS[0] : 0) + (r === 0 ? RIGHT_DOTS[0] : 0));
    for (let k = 0; k < 4; k += 1) {
      const bits = (l > k ? LEFT_DOTS[k] : 0) | (r > k ? RIGHT_DOTS[k] : 0);
      layers[k + 1] += String.fromCharCode(0x2800 + bits);
    }
  }
  return layers;
}

function graphLine(compute, heat, size) {
  const layers = computed(compute); // 5 つの Text が同じ計算結果を共有する
  return ZStack({ alignment: "leading" }, [
    Text(() => layers()[0]).font(size).monospaced().color(GHOST),
    ...[1, 2, 3, 4].map((k) => Text(() => layers()[k]).font(size).monospaced().color(heat[k - 1])),
  ]).fixedSize();
}

// 行のグラフ: そのワークスペースが直近 3 分にどれだけ稼働していたか
function rowSpark(w) {
  const bucket = Math.floor(tick() / BUCKET);
  const levels = duty(history.get(w?.id), ROW_CELLS * 2, bucket)
    .map((d) => (d > 0 ? Math.max(1, Math.round(d * 4)) : 0));
  return brailleLayers(levels);
}

// --- 稼働計 -----------------------------------------------------------------------
// 工場の回転計を模したメーター。針は「実行中のエージェントの数」を指す。
// 目盛りは 0 から全エージェント数まで。針より下の目盛りが点灯し、白い目盛りは直近 30 分の最高値。
// 右には、直近 30 分の稼働率と、現在の状態（稼働中 / 停止中）の継続時間を表示する。
const TRUNKS = new Set(["main", "master", "trunk", "develop"]);
const REMOTE_COLOR = "#7dcfff"; // 別のマシンを表す色
const LOCAL_COLOR = "#f5a9c8"; // このマシンを表す色。別のマシンと並べる箇所（見出し、稼働計、Docker の区画）に使う
const REMOTE_NEON = "#00e5ff"; // 別のマシンのワークスペースの枠線。ぼかしや影は付けず、色だけで目立たせる
// 別のマシンに接続したワークスペース（cmux ssh）なら、その接続情報。手元のものは null
const remoteOf = (w) => (w?.remote?.target ? w.remote : null);
// cmux は、別のマシンに接続したワークスペースのブランチを渡さない。接続先から取得した値（cmux/sidebar-feed.py）で補う
function remoteGit(w) {
  const remote = sysData()?.remote;
  if (!remote?.up || remoteOf(w)?.target !== remote.name) return null;
  const pair = remote.git?.[String(w.id ?? "").toLowerCase()];
  return Array.isArray(pair) && typeof pair[0] === "string" ? { branch: pair[0], dirty: Boolean(pair[1]) } : null;
}
const branchOf = (w) => String(w?.branch || remoteGit(w)?.branch || "");
const dirtyOf = (w) => Boolean(w?.branch ? w.dirty : remoteGit(w)?.dirty);
const offTrunk = (w) => Boolean(branchOf(w)) && !TRUNKS.has(branchOf(w));
const tabCount = (w) => list(w?.tabs).length;
// リッスンしているポート。エージェント自身が内部用に開いているポート（Claude Code がセッションごとに 1 つ開く）は、
// 開発用のサーバーではないので除外する。どのポートが該当するかは cmux/sidebar-feed.py が渡す
const portsOf = (w) => {
  const own = new Set(list(sysData()?.agentPorts).map(Number));
  return list(w?.ports).filter((port) => !own.has(Number(port)));
};

const FLEET_KEEP = 120; // 15 秒 × 120 = 30 分
const fleetHistory = new Map(); // 列 → { n, run, cap }
let fleetSampled = -1;
let streak = null; // { running, since }

// 稼働計に数えるエージェントを、このマシンの分と、接続先（REMOTE_DEV_HOST）の分に分ける。
// 設定した接続先とは別のマシンに接続したワークスペースは、このマシンの分に数える
const isFar = (w) => Boolean(remoteOf(w)) && remoteOf(w).target === sysData()?.remote?.name;
const hereAgents = () => [...list(data.workspaces()).filter((w) => !isFar(w)).flatMap(agentsOf), ...(boardAgents()?.get(null) ?? [])];
function farAgents() {
  const groups = remoteAgents();
  const spaces = list(data.workspaces()).filter(isFar);
  if (!groups) return spaces.flatMap(agentsOf);
  // Codex は行ごとに照合した結果を使い、行に対応しないセッションだけを別に加える
  const rows = Array.from(groups.values()).flat().filter((row) => !isCodex(row));
  const kinds = new Set(["claude", ...rows.map((row) => row.kind)]);
  const unassigned = (groups.get(null) ?? []).filter(isCodex);
  return [...rows, ...unassigned, ...spaces.flatMap(agentsOf).filter((a) => !kinds.has(a.kind))];
}

// 稼働計をマシンごとに分けるときの目盛りの上限は、そのマシンの全体の数にする
const dialOf = (run, cap) => ({ run, cap, max: Math.max(cap, 1), peak: run });
function tally(agents) {
  let run = 0;
  let cap = 0;
  let lastStop = null;
  let firstStart = null;
  for (const a of agents) {
    if (a.status === "ended") continue;
    cap += 1;
    if (a.status === "working") {
      run += 1;
      const since = num(a.sinceEpoch);
      if (since !== null) firstStart = firstStart === null ? since : Math.min(firstStart, since);
    } else {
      const at = num(a.lastActivityAt);
      if (at !== null) lastStop = lastStop === null ? at : Math.max(lastStop, at);
    }
  }
  return { ...dialOf(run, cap), firstStart, lastStop };
}
const hereLoad = computed(() => (tick(), tally(hereAgents())));
const farLoad = computed(() => (tick(), tally(farAgents())));

const fleet = computed(() => {
  const t = tick();
  const here = hereLoad(), far = farLoad();
  const run = here.run + far.run, cap = here.cap + far.cap;
  if (t > 0 && t !== fleetSampled) {
    fleetSampled = t;
    const bucket = Math.floor(t / BUCKET);
    const slot = fleetHistory.get(bucket) ?? { n: 0, run: 0, cap: 0 };
    slot.n += 1; slot.run += run; slot.cap += cap;
    fleetHistory.set(bucket, slot);
    for (const b of Array.from(fleetHistory.keys())) if (b <= bucket - FLEET_KEEP) fleetHistory.delete(b);
    const running = run > 0;
    if (!streak) {
      const times = [here, far].map((load) => running ? load.firstStart : load.lastStop).filter((at) => at !== null);
      streak = { running, since: times.length ? (running ? Math.min(...times) : Math.max(...times)) : t };
    } else if (streak.running !== running) streak = { running, since: t };
  }
  let peak = run;
  let sumRun = 0;
  let sumCap = 0;
  for (const slot of fleetHistory.values()) {
    peak = Math.max(peak, Math.round(slot.run / slot.n));
    sumRun += slot.run; sumCap += slot.cap;
  }
  const max = Math.max(cap, peak, 4); // 目盛りの上限。最高値が目盛りの範囲を超えないようにする
  return { t, run, cap, max, peak, util: sumCap ? sumRun / sumCap : 0, streak };
});

const DIAL = 76;
const SWEEP = 240; // 針が振れる角度。左下の -120 度から右下の +120 度まで
const SEGMENTS = 25;
const angleOf = (value, max) => -SWEEP / 2 + SWEEP * Math.max(0, Math.min(1, value / max));
const RUN_COLOR = STATE.working.color;
const STOP_COLOR = STATE.needs_input.color;
// 目盛り k が表す数
const valueAt = (k, max) => (k / (SEGMENTS - 1)) * max;
// 目盛り k が、エージェントの数が整数になる位置に最も近いか（太い目盛りにする）
const isWhole = (k, max) => Math.abs(valueAt(k, max) - Math.round(valueAt(k, max))) * (SEGMENTS - 1) < max / 2;
const segmentOf = (value, max) => Math.min(SEGMENTS - 1, Math.round((value / max) * (SEGMENTS - 1)));

function segment(k, read, lit) {
  const major = () => isWhole(k, read().max);
  const color = () => {
    const f = read();
    if (f.peak > f.run && segmentOf(f.peak, f.max) === k) return TEXT;
    return f.run > 0 && k <= segmentOf(f.run, f.max) ? lit : major() ? FAINT : GHOST;
  };
  // 棒の上端だけに色を付け、残りは透明にして、中心を軸に回転させる
  return VStack({ spacing: 0 }, [
    Rectangle({ width: 2, height: () => (major() ? 7 : 4) }).fill(color),
    Rectangle({ width: 2, height: () => DIAL - (major() ? 7 : 4) }).fill("clear"),
  ]).rotation(-SWEEP / 2 + (SWEEP * k) / (SEGMENTS - 1));
}

// 稼働計。read は { run, cap, max, peak } を返す。lit は、実行中の数までの目盛りと数字の色。
// icon を渡すと、どのマシンの計器かが分かるように、中心の上に表示する（針と重なってよい。本人、2026-12-29）
function tachometer(read = fleet, lit = RUN_COLOR, icon = null) {
  const needle = 27;
  return ZStack({}, [
    Circle({ size: DIAL }).fill("#16161e"),
    ...Array.from({ length: SEGMENTS }, (_, k) => segment(k, read, lit)),
    ...(icon ? [Image(icon).font(9).color(lit).opacity(0.8).paddingBottom(34)] : []),
    VStack({ spacing: 0 }, [
      Capsule({ width: 1.5, height: needle }).fill(() => (read().run > 0 ? TEXT : STOP_COLOR)),
      Rectangle({ width: 1.5, height: needle }).fill("clear"),
    ]).rotation(() => angleOf(read().run, read().max)),
    Circle({ size: 5 }).fill(() => (read().run > 0 ? TEXT : STOP_COLOR)),
    // 針が振れない下側に、同じ値を数字で表示する
    HStack({ spacing: 1 }, [
      Text(() => String(read().run)).font(13).monospaced().weight("bold").color(() => (read().run > 0 ? lit : STOP_COLOR)).fixedSize(),
      Text(() => "/" + read().cap).font(8).monospaced().color(FAINT).fixedSize(),
    ]).paddingTop(46),
  ]).frame({ width: DIAL, height: DIAL });
}

function spanText(seconds) {
  const s = Math.max(0, Math.floor(seconds));
  if (s < 60) return s + "s";
  if (s < 3600) return Math.floor(s / 60) + "m";
  return Math.floor(s / 3600) + "h" + String(Math.floor((s % 3600) / 60)).padStart(2, "0");
}

const readout = (label, value, color) =>
  HStack({ spacing: 0 }, [
    Text(label).font(8).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize(),
    Spacer({ minLength: 2 }),
    Text(value).font(10).monospaced().weight("bold").color(color).lineLimit(1).fixedSize(),
  ]);

// 実行中のエージェントがいる状態、または 1 つもいない状態が続いている時間
const streakReadout = () => readout(() => (fleet().run > 0 ? "RUN" : "STOP"),
  () => (fleet().streak ? spanText(fleet().t - fleet().streak.since) : ""), () => (fleet().run > 0 ? RUN_COLOR : STOP_COLOR));

// --- マシンの状態 -------------------------------------------------------------------
// バッテリー、CPU、メモリ、GPU、ディスク、通信量。サイドバー自身は取得できないので、外部の常駐プロセス（cmux/sidebar-feed.py）が
// 5 秒おきに、グループのアンカーの説明文へ `@sys {JSON}` を書き込む。ここではその値を読んで描画する
const SYS_CELLS = 8;
// 値が大きいほど危険な項目（CPU、メモリ）の色
const loadColor = (pct) => (pct >= 90 ? "#f7768e" : pct >= 70 ? "#e0af68" : "#7aa2f7");
// スワップの色。値は物理メモリに対する割合なので、CPU やメモリより低い値で色を変える
const swapColor = (pct) => (pct >= 50 ? "#f7768e" : pct >= 25 ? "#e0af68" : "#7aa2f7");
// 値が小さいほど危険な項目（バッテリー）の色
const chargeColor = (pct) => (pct <= 15 ? "#f7768e" : pct <= 30 ? "#e0af68" : "#9ece6a");

// ビット毎秒を 3〜4 文字に収める
function rateText(bits) {
  if (bits >= 1e9) return (bits / 1e9).toFixed(1) + "G";
  if (bits >= 1e7) return Math.round(bits / 1e6) + "M";
  if (bits >= 1e6) return (bits / 1e6).toFixed(1) + "M";
  if (bits >= 1e3) return Math.round(bits / 1e3) + "k";
  return "0";
}

const sysLabel = (text) => Text(text).font(8).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize();
const sysValue = (text, color) => Text(text).font(9).monospaced().weight("bold").color(color).lineLimit(1).fixedSize();

// 名前、目盛り、割合。read は sysData から { pct, suffix? } を取り出す
function meter(label, read, colorOf) {
  const reading = computed(() => (sysData() ? read(sysData()) : null));
  const color = () => (reading() ? colorOf(reading().pct) : FAINT);
  const lit = (i) => Boolean(reading()) && i < Math.max(1, Math.round((reading().pct / 100) * SYS_CELLS));
  return HStack({ spacing: 4 }, [
    sysLabel(label),
    HStack({ spacing: 1 }, Array.from({ length: SYS_CELLS }, (_, i) =>
      Rectangle()
        .fill(() => (lit(i) ? color() : GHOST))
        .opacity(() => (lit(i) ? 1 : 0.55))
        .frame({ width: 3, height: 7 }))),
    Spacer({ minLength: 0 }),
    sysValue(() => (reading() ? reading().pct + "%" + (reading().suffix ?? "") : "--"), color),
  ]).frame({ maxWidth: "infinity" });
}

// 現在の通信量（ビット毎秒）。回線速度の計測値ではない
function netMeter(net) {
  return HStack({ spacing: 4 }, [
    sysLabel("NET"),
    Spacer({ minLength: 0 }),
    sysValue(() => (net() ? "↓" + rateText(net().down) : "--"), () => (net() ? "#73daca" : FAINT)),
    sysValue(() => (net() ? "↑" + rateText(net().up) : ""), SUBTEXT),
  ]).frame({ maxWidth: "infinity" });
}

function githubRow(github) {
  // マシンのメーターとは意味が違うので、名前の代わりにアイコンで表示する
  const item = (icon, key, ...extra) => HStack({ spacing: 4 }, [
    Image(icon).font(9).weight("semibold").color(SUBTEXT),
    sysValue(() => String(github()?.[key] ?? 0), () => (github()?.[key] ? TEXT : FAINT)),
    ...extra,
  ]);
  // CI が失敗している PR があるときだけ、赤で件数を添える
  const failed = ForEach({ items: () => (github()?.failed ? [github().failed] : []), key: () => "failed" }, (n) =>
    HStack({ spacing: 3 }, [
      Image("xmark.circle.fill").font(9).color("#f7768e"),
      sysValue(() => String(n()), "#f7768e"),
    ]));
  return HStack({ spacing: 14 }, [
    item("eye", "rev"),
    item("arrow.triangle.pull", "pr", failed),
    item("smallcircle.filled.circle", "iss"),
    Spacer({ minLength: 0 }),
  ]).paddingTop(4);
}

// Docker のセクション。ワークスペースの一覧の下に配置する。見出し、全体（VM のメモリに対する使用量と CPU）、
// compose のプロジェクトごとの内訳（メモリの多い順）。Docker が起動していなければ表示しない
const sizeText = (mb) => (mb >= 1024 ? (mb / 1024).toFixed(1) + "G" : Math.round(mb) + "M");
const dockerPct = (d) => (d?.cap && num(d.mem) !== null ? Math.min(100, Math.round((d.mem / d.cap) * 100)) : null);
const DOCKER_CELLS = 24; // 全体の目盛りの数
const DOCKER_ROW_CELLS = 8; // 内訳の目盛りの数。全体の使用量に対する割合
const RECLAIM_WARN = 20 * 1024; // 削除できる量がこれ以上なら黄にする（MB）
// Docker の区画の印。サイドバーが表示できる画像は SF Symbols だけで、Docker のロゴは表示できない
// （Nerd Font の字形は、文字として渡しても描画されなかった）。代わりに、ロゴの形（積んだコンテナと、その下のクジラの胴体）を
// 四角形で描く。コンテナは、下から 5 個、3 個、1 個
const DOCKER_BLUE = "#2496ed"; // Docker のロゴの青
const DOCKER_STACK = ["...#.", ".###.", "#####"];
function dockerMark() {
  const box = (on) => Rectangle().fill(on ? DOCKER_BLUE : "clear").frame({ width: 2, height: 2 });
  return VStack({ spacing: 1, alignment: "leading" }, [
    ...DOCKER_STACK.map((row) => HStack({ spacing: 1 }, [...row].map((cell) => box(cell === "#")))),
    Rectangle().fill(DOCKER_BLUE).frame({ width: 17, height: 3 }).cornerRadius(1.5),
  ]);
}
function cells(count, lit, color, size) {
  return HStack({ spacing: 1 }, Array.from({ length: count }, (_, i) =>
    Rectangle()
      .fill(() => (i < lit() ? color() : GHOST))
      .opacity(() => (i < lit() ? 1 : 0.55))
      .frame(size)));
}
// owner は、コンテナが動いているマシン。{ icon, color, name }。name は値を返す関数で、空を返すあいだは名前を表示しない
function dockerSection(docker, owner) {
  const pct = () => dockerPct(docker());
  const color = () => (pct() === null ? FAINT : loadColor(pct()));
  const rows = () => list(docker()?.top).map((row) => ({ name: row[0], count: row[1], mem: row[2] }));
  return VStack({ spacing: 2, alignment: "leading" }, [
    // ワークスペースの一覧とは余白で区切る
    Rectangle({ height: 14 }).fill("clear"),
    // 見出し。グループの見出しと見た目をそろえる
    HStack({ spacing: 5 }, [
      dockerMark(),
      ForEach({ items: () => (owner.name() ? [owner.name()] : []), key: (name) => name }, (name) => HStack({ spacing: 5 }, [
        Image(owner.icon).font(8).color(owner.color),
        Text(() => String(name())).font(9).monospaced().weight("bold").color(owner.color).lineLimit(1).truncation("tail"),
      ])),
      Rectangle({ height: 1 }).fill(GHOST).frame({ maxWidth: "infinity" }),
      // コンテナの数。マシンの名前が省略されないように、単位は文字ではなくアイコンで表す
      Image("shippingbox").font(8).color(owner.color),
      Text(() => String(docker()?.n ?? 0)).font(9).monospaced().weight("bold").color(owner.color).lineLimit(1).fixedSize(),
    ]).paddingLeading(8).paddingTrailing(8).paddingTop(7).paddingBottom(3).frame({ maxWidth: "infinity" }),
    // 全体
    VStack({ spacing: 5, alignment: "leading" }, [
      HStack({ spacing: 6 }, [
        Text("MEM").font(9).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize(),
        Text(() => (docker()?.mem == null ? "--" : sizeText(docker().mem)))
          .font(13).monospaced().weight("bold").color(color).lineLimit(1).fixedSize(),
        Text(() => (pct() === null ? "" : "/ " + sizeText(docker().cap)))
          .font(10).monospaced().color(FAINT).lineLimit(1).fixedSize(),
        Spacer({ minLength: 0 }),
        Text("CPU").font(9).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize(),
        Text(() => (docker()?.cpu != null ? docker().cpu + "%" : "--"))
          .font(13).monospaced().weight("bold").lineLimit(1).fixedSize()
          .color(() => (docker()?.cpu != null ? rowLoadColor(docker().cpu, CPU_LIMITS, { selected: true }) : FAINT)),
      ]).frame({ maxWidth: "infinity" }),
      cells(DOCKER_CELLS, () => (pct() === null ? 0 : Math.max(1, Math.round((pct() / 100) * DOCKER_CELLS))), color,
        { maxWidth: "infinity", height: 6 }),
      // ディスク。イメージ、ボリューム、ビルドキャッシュなどの合計と、そのうち削除できる量
      ForEach({ items: () => (Array.isArray(docker()?.disk) ? [docker().disk] : []), key: () => "disk" }, (disk) =>
        HStack({ spacing: 6 }, [
          Text("DISK").font(9).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize(),
          Text(() => sizeText(disk()[0])).font(11).monospaced().weight("bold").color(SUBTEXT).lineLimit(1).fixedSize(),
          Spacer({ minLength: 0 }),
          Text("UNUSED").font(9).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize(),
          Text(() => sizeText(disk()[1])).font(11).monospaced().weight("bold").lineLimit(1).fixedSize()
            .color(() => (disk()[1] >= RECLAIM_WARN ? LOAD_WARN : SUBTEXT)),
        ]).frame({ maxWidth: "infinity" })),
    ])
      .paddingHorizontal(8).paddingVertical(7)
      .cornerRadius(4)
      .background("#7f7f7f12")
      .frame({ maxWidth: "infinity" }),
    // 内訳
    ForEach({ items: rows, key: (row) => row.name }, (row) =>
      HStack({ spacing: 6 }, [
        Text(() => String(row().name)).font(11).monospaced().weight("medium").color(SUBTEXT).lineLimit(1).truncation("tail"),
        Text(() => "×" + row().count).font(9).monospaced().color(FAINT).lineLimit(1).fixedSize(),
        Spacer({ minLength: 0 }),
        cells(DOCKER_ROW_CELLS,
          () => (docker()?.mem ? Math.max(1, Math.round((row().mem / docker().mem) * DOCKER_ROW_CELLS)) : 0),
          () => owner.color, { width: 3, height: 7 }),
        Text(() => sizeText(row().mem)).font(11).monospaced().weight("bold").color(TEXT).lineLimit(1).fixedSize()
          .frame({ width: 40 }),
      ])
        .paddingHorizontal(8).paddingVertical(4)
        .cornerRadius(4)
        .background("#7f7f7f12")
        .frame({ maxWidth: "infinity" })),
    ForEach({ items: () => (docker()?.more ? [docker().more] : []), key: () => "more" }, (n) =>
      Text(() => "+" + n() + " more").font(9).monospaced().color(FAINT).paddingHorizontal(8)),
  ]).frame({ maxWidth: "infinity" });
}

// マシンの区画の見出し。アイコン、名前、線、右端の要素。グループの見出しと見た目をそろえる
function machineHeading(icon, name, color, trailing = []) {
  return HStack({ spacing: 5 }, [
    Image(icon).font(8).color(color),
    Text(name).font(9).monospaced().weight("bold").lineLimit(1).truncation("tail").color(color),
    Rectangle({ height: 1 }).fill(GHOST).frame({ maxWidth: "infinity" }),
    ...trailing,
  ]);
}

function sysPanel() {
  const net = () => sysData()?.net ?? null;
  return VStack({ spacing: 4, alignment: "leading" }, [
    // 別のマシンの区画が下に並ぶときだけ、このマシンにも見出しを付けて見分けられるようにする
    ForEach({ items: () => (sysData()?.remote && sysData()?.name ? ["name"] : []), key: (k) => k }, () =>
      machineHeading("laptopcomputer", () => String(sysData()?.name ?? ""), LOCAL_COLOR)),
    HStack({ spacing: 10 }, [
      // + は給電中
      meter("BAT", (d) => (d.bat ? { pct: d.bat.pct, suffix: d.bat.ac ? "+" : "" } : null), chargeColor),
      meter("CPU", (d) => d.cpu ?? null, loadColor),
    ]),
    HStack({ spacing: 10 }, [
      meter("MEM", (d) => d.mem ?? null, loadColor),
      meter("GPU", (d) => d.gpu ?? null, loadColor),
    ]),
    HStack({ spacing: 10 }, [
      meter("DSK", (d) => d.disk ?? null, loadColor),
      netMeter(net),
    ]),
  ]).paddingTop(4);
}

// 別のマシンの状態。手元のマシンのメーターの下に、名前の見出しで区切って表示する。数値は cmux/sidebar-feed.py が SSH 越しに収集する
function remotePanel(remote) {
  const up = () => remote()?.up === true;
  const far = (key) => (d) => (d.remote?.up ? d.remote[key] ?? null : null);
  const net = () => (up() ? remote().net ?? null : null);
  return VStack({ spacing: 4, alignment: "leading" }, [
    machineHeading("server.rack", () => String(remote()?.name ?? ""), () => (remote()?.up === false ? LOAD_HIGH : REMOTE_COLOR), [
      ForEach({ items: () => (remote()?.up === false ? ["down"] : []), key: (k) => k }, () => sysValue("OFFLINE", LOAD_HIGH)),
    ]).paddingTop(6),
    // 並びは手元のマシンのメーターとそろえる。バッテリーの位置にはスワップを表示する
    HStack({ spacing: 10 }, [
      meter("SWP", far("swap"), swapColor),
      meter("CPU", far("cpu"), loadColor),
    ]),
    HStack({ spacing: 10 }, [
      meter("MEM", far("mem"), loadColor),
      meter("GPU", far("gpu"), loadColor),
    ]),
    HStack({ spacing: 10 }, [
      meter("DSK", far("disk"), loadColor),
      netMeter(net),
    ]),
  ]);
}

function header() {
  return VStack({ spacing: 5, alignment: "leading" }, [
    // 接続先が無ければ、稼働計は 1 つで、右に時計と全体の値を表示する
    ForEach({ items: () => (sysData()?.remote ? [] : ["one"]), key: (k) => k }, () => HStack({ spacing: 8 }, [
      tachometer(),
      VStack({ spacing: 5, alignment: "leading" }, [
        Text(() => data.clock()?.time ?? "").font(11).monospaced().weight("bold").color(TEXT).lineLimit(1).fixedSize(),
        streakReadout(),
        readout("UTIL", () => Math.round(fleet().util * 100) + "%", SUBTEXT),
        readout("PEAK", () => String(fleet().peak), SUBTEXT),
      ]).frame({ maxWidth: "infinity" }),
    ])),
    // 接続先があれば、稼働計をマシンごとに並べる（左がこのマシン、右が接続先。色は、下のメーターの見出しと同じ）。
    // 幅を稼働計に使うので、時計は表示せず、全体の値は稼働計の下に 1 行で表示する
    ForEach({ items: () => (sysData()?.remote ? ["two"] : []), key: (k) => k }, () => VStack({ spacing: 5 }, [
      HStack({ spacing: 0 }, [
        Spacer({ minLength: 0 }),
        tachometer(hereLoad, LOCAL_COLOR, "laptopcomputer"),
        Spacer({ minLength: 0 }),
        tachometer(farLoad, REMOTE_COLOR, "server.rack"),
        Spacer({ minLength: 0 }),
      ]).frame({ maxWidth: "infinity" }),
      HStack({ spacing: 12 }, [
        streakReadout(),
        readout("UTIL", () => Math.round(fleet().util * 100) + "%", SUBTEXT),
        readout("PEAK", () => String(fleet().peak), SUBTEXT),
      ]).frame({ maxWidth: "infinity" }),
    ])),
    sysPanel(),
    ForEach({ items: () => (sysData()?.remote ? [sysData().remote] : []), key: () => "remote" }, remotePanel),
    // GitHub の件数は特定のマシンに属さないので、マシンの区画の下に配置する
    ForEach({ items: () => (sysData()?.github ? [sysData().github] : []), key: () => "github" }, githubRow),
  ])
    .paddingHorizontal(8)
    .paddingBottom(12) // 下の一覧とは線ではなく余白で区切る
    .frame({ maxWidth: "infinity" });
}

// --- optimistic UI -------------------------------------------------------------
// Every user action flips local state the same frame; the cmux command runs
// behind it and the authoritative data context (which refreshes about once a
// second) reconciles: each override clears itself as soon as the data agrees.
// 本体が操作を反映しないこともある（確認で取り消された、値が変換された）。OVERRIDE_WAIT 秒たっても一致しなければ、本体の値に戻す
const OVERRIDE_WAIT = 3;
function overrides() {
  const kept = new Map(); // キー -> { value, at: 操作した時刻 }
  const [changed, setChanged] = signal(0);
  return {
    set(key, value) {
      kept.set(key, { value, at: now() });
      setChanged(changed() + 1);
    },
    // 先に描画する値。無ければ undefined。agrees は、本体の値が追いついたかを返す
    get(key, agrees) {
      changed();
      const one = kept.get(key);
      if (!one) return undefined;
      // 時計を参照するのは、先に描画する値があるあいだだけ（参照すると、1 秒ごとに再描画される）
      if (!agrees(one.value) && now() - one.at < OVERRIDE_WAIT) return one.value;
      kept.delete(key);
      return undefined;
    },
    keys: () => (changed(), Array.from(kept.keys())),
  };
}

const selections = overrides(); // キーは "id" だけ
function isSelected(w) {
  if (!w) return false;
  const wanted = selections.get("id", (id) => data.selectedId() === id);
  return wanted === undefined ? !!w.selected : w.id === wanted;
}

function selectWorkspace(id) {
  if (!id) return;
  selections.set("id", id);
  cmux("workspace.select", { workspace_id: id });
}

// 閉じる操作で先に非表示にした行。本体が確認を表示して取り消されると、ワークスペースは残るので、期限が過ぎたら行を戻す
const closings = overrides();

// Optimistic tabs order: a bulk drop rearranges rows locally the same frame
// (reorder_many echoes ~1s later).
const orders = overrides(); // キーは "ids" だけ
const setOrderOverride = (ids) => orders.set("ids", ids);

function visibleWorkspaces() {
  const all = data.workspaces() ?? [];
  const hidden = new Set(closings.keys().filter((id) => closings.get(id, () => !all.some((w) => w.id === id))));
  const ws = all.filter((w) => !hidden.has(w.id));
  const order = orders.get("ids", (ids) => {
    // 先に描画した並びに無いワークスペース（あとから増えたもの）は、比較の対象から外す。含めるといつまでも一致しない
    const known = new Set(ids);
    const actual = ws.map((w) => w.id).filter((id) => known.has(id)).join(",");
    return actual === ids.filter((id) => ws.some((w) => w.id === id)).join(",");
  });
  if (!order) return ws;
  const rank = new Map(order.map((id, i) => [id, i]));
  return [...ws].sort((a, b) => (rank.get(a.id) ?? 1e9) - (rank.get(b.id) ?? 1e9));
}

function closeWorkspace(id) {
  closings.set(id, true);
  cmux("workspace.close", { workspace_id: id });
}

// Multi-select: Cmd-click toggles, Shift-click extends from the last click
// over the visible row order, plain click clears. The selection drives the
// context menu's bulk actions (group together, move, close).
const multiSelected = new Set();
const [multiTick, setMultiTick] = signal(0);
let lastClickedId = null;

function isMultiSelected(w) {
  multiTick();
  return !!w && multiSelected.has(w.id);
}

function clearMultiSelect() {
  if (multiSelected.size === 0) return;
  multiSelected.clear();
  setMultiTick(multiTick() + 1);
}

function visibleRowIds() {
  return flatEntries().filter((e) => e.kind === "ws").map((e) => e.wsId);
}

function handleRowClick(w, payload) {
  const id = w.id;
  if (payload && payload.cmd) {
    if (multiSelected.has(id)) multiSelected.delete(id);
    else multiSelected.add(id);
    setMultiTick(multiTick() + 1);
  } else if (payload && payload.shift && lastClickedId) {
    const order = visibleRowIds();
    const a = order.indexOf(lastClickedId);
    const b = order.indexOf(id);
    if (a >= 0 && b >= 0) {
      for (const rid of order.slice(Math.min(a, b), Math.max(a, b) + 1)) multiSelected.add(rid);
      setMultiTick(multiTick() + 1);
    }
  } else {
    clearMultiSelect();
    selectWorkspace(id);
  }
  lastClickedId = id;
}

// The set of workspaces a bulk menu action applies to: the multi-selection
// when the clicked row is part of it, else just the clicked row.
function bulkIds(w) {
  multiTick();
  if (w && multiSelected.has(w.id)) return Array.from(multiSelected);
  return w ? [w.id] : [];
}

const titles = overrides();
const displayTitle = (w) => (w ? titles.get(w.id, (title) => w.title === title) ?? w.title : "");

// --- inline rename -----------------------------------------------------------
// Double-click a row/header (or its Rename menu item) to edit in place.
// Editing swaps the entry's key, so the keyed reconciler remounts the row as
// an editor; Return commits through workspace(.group).rename, Escape cancels.
const [editingId, setEditingId] = signal(null);

// --- optimistic collapse -----------------------------------------------------
const collapses = overrides();
const isCollapsed = (g) => collapses.get(g.id, (collapsed) => collapsed === g.collapsed) ?? g.collapsed;

function toggleCollapse(g) {
  const next = !isCollapsed(g);
  collapses.set(g.id, next);
  cmux(next ? "workspace.group.collapse" : "workspace.group.expand", { group_id: g.id });
}

// --- data helpers ------------------------------------------------------------
const groupById = (id) => (data.groups() ?? []).find((g) => g.id === id);
const membersOf = (id) => visibleWorkspaces().filter((w) => w.group === id);
// The anchor workspace IS the header (matching the built-in sidebar).
const memberRowsOf = (id) => {
  const g = groupById(id);
  return membersOf(id).filter((w) => !g || w.id !== g.anchorId);
};

// One flat entry list. A group renders (header + expanded member rows) at
// its ANCHOR's tabs position - the app's canonical block position - so a
// stray member sitting early in the tabs order can never yank the whole
// group upward. Pinned groups and pinned ungrouped workspaces float to a
// cluster at the top.
const buildEntries = (ws) => {
  const groups = new Map((data.groups() ?? []).map((g) => [g.id, g]));
  const editing = editingId();
  const wsEntry = (w, groupId) => ({
    kind: "ws",
    id: w.id + (editing === w.id ? ":edit" : ""),
    wsId: w.id,
    editing: editing === w.id,
    groupId,
  });
  const groupSection = (g) => {
    const out = [{
      kind: "header",
      id: "h:" + g.id + (editing === "h:" + g.id ? ":edit" : ""),
      groupId: g.id,
      editing: editing === "h:" + g.id,
    }];
    if (!isCollapsed(g)) {
      for (const m of memberRowsOf(g.id)) out.push(wsEntry(m, g.id));
    }
    return out;
  };

  const pinned = [];
  const rest = [];
  const seen = new Set();
  for (const w of ws) {
    if (w.group && groups.has(w.group)) {
      const g = groups.get(w.group);
      // Emit the group at its anchor's position; a group whose anchor is
      // hidden (optimistically closed) falls back to its first member.
      const isAnchor = w.id === g.anchorId || !ws.some((x) => x.id === g.anchorId);
      if (seen.has(g.id) || !isAnchor) continue;
      seen.add(g.id);
      (g.pinned ? pinned : rest).push(...groupSection(g));
    } else if (!w.group) {
      (w.pinned ? pinned : rest).push(wsEntry(w, null));
    }
  }
  // Groups whose anchor never appeared (edge churn): append at the end.
  for (const g of groups.values()) {
    if (!seen.has(g.id) && ws.some((x) => x.group === g.id)) {
      seen.add(g.id);
      (g.pinned ? pinned : rest).push(...groupSection(g));
    }
  }
  return [...pinned, ...rest];
};

const flatEntries = computed(() => buildEntries(visibleWorkspaces()));

// Cmd+数字で移動できる行の番号。本体と同じ数え方にしている: 表示中の通常の行に上から 1〜8、
// 最後の行は常に 9。グループの見出しと、折りたたんだグループの中の行は数えない。
// 本体は番号を渡さないので、ここで数え直している（manaflow-ai/cmux#41741）
const shortcutDigits = computed(() => {
  const ids = flatEntries().filter((e) => e.kind === "ws").map((e) => e.wsId);
  const out = new Map();
  ids.forEach((id, i) => {
    if (i < 8) out.set(id, i + 1);
    else if (i === ids.length - 1) out.set(id, 9);
  });
  return out;
});

// --- drop resolution ---------------------------------------------------------
// `index` is the dragged row's slot in the flat list (headers included).
// `extra.side` resolves the ambiguous boundary slots: "above" nests with the
// row above (e.g. last item of a group), "below" with the row below (right
// after the group, outside it) - chosen by the pointer's X position mid-drag.
// Dragging a group HEADER moves the whole block (extra.block).
function handleMove(id, index, extra) {
  // Use the order currently rendered, including optimistic reorder overrides.
  // The host-provided `index` fields can lag behind that view for one or more
  // frames after a bulk or group move.
  const ws = visibleWorkspaces();

  if (extra && extra.block && id.startsWith("h:")) {
    // Whole-group move. workspace.group.move is NOT usable here: its
    // to_index is a group-slot index (position among groups, clamped to the
    // pin tier), so a tabs index overshoots to "last group" and a drop
    // between ungrouped rows is unreachable. Instead send the full tabs
    // order with the block extracted and re-inserted contiguously (anchor
    // first) at the drop slot - the app's contiguity normalization keeps it.
    const gid = id.slice(2);
    const memberIds = new Set(membersOf(gid).map((w) => w.id));
    const entries = flatEntries().filter((e) => e.id !== id && e.groupId !== gid);
    // The next entry that stays put anchors the drop. A header counts too:
    // dropping right above a (possibly collapsed) group means "before its
    // anchor", not "after its hidden members".
    const nextEntry = entries.slice(index).find((e) => e.kind === "ws" || e.kind === "header");
    const nextId = nextEntry
      ? (nextEntry.kind === "header" ? groupById(nextEntry.groupId)?.anchorId : nextEntry.wsId)
      : null;
    const anchorId = groupById(gid)?.anchorId;
    const blockIds = ws.map((x) => x.id).filter((x) => memberIds.has(x));
    if (anchorId && blockIds.includes(anchorId)) {
      blockIds.splice(blockIds.indexOf(anchorId), 1);
      blockIds.unshift(anchorId);
    }
    const rest = ws.map((x) => x.id).filter((x) => !memberIds.has(x));
    let insertAt = nextId ? rest.indexOf(nextId) : rest.length;
    if (insertAt < 0) insertAt = rest.length;
    const full = [...rest.slice(0, insertAt), ...blockIds, ...rest.slice(insertAt)];
    setOrderOverride(full); // paint the new order now; reorder_many echoes behind it
    cmux("workspace.reorder_many", { workspace_ids: JSON.stringify(full) });
    return;
  }

  const dragged = ws.find((w) => w.id === id);
  if (!dragged) return;

  // Dragging a row that is part of the multi-selection moves the WHOLE
  // selection: the visible selected rows gather contiguously at the drop
  // slot (visual order preserved) and all take the slot's container. This is
  // the platform-standard resolution for non-contiguous selections and for
  // selections mixing in-group and ungrouped rows. Hidden rows (inside a
  // collapsed group) never move - what you see is what you drag.
  multiTick();
  const bulk = multiSelected.has(id) && multiSelected.size > 1;
  const movingIds = bulk
    ? visibleRowIds().filter((rid) => multiSelected.has(rid) || rid === id)
    : [id];
  const moving = new Set(movingIds);

  const entries = flatEntries().filter((e) => e.id !== id);
  // Neighbors that will NOT move: rows moving with the drag can't define the
  // drop's container or anchor.
  let prev = null;
  for (let i = index - 1; i >= 0; i -= 1) {
    const e = entries[i];
    if (e.kind === "ws" && moving.has(e.wsId ?? e.id)) continue;
    prev = e;
    break;
  }
  const stays = (e) => !(e.kind === "ws" && moving.has(e.wsId ?? e.id));
  // The drop's tabs-order anchor is the next entry that stays put. A header
  // resolves to its group's ANCHOR workspace: dropping above a group means
  // "before the whole block", never "between its anchor and members" (which
  // would break contiguity and get normalized somewhere else).
  const nextEntry = entries.slice(index).find((e) => {
    if (e.kind === "header") return !moving.has(groupById(e.groupId)?.anchorId);
    return e.kind === "ws" && stays(e);
  });
  const nextAny = entries.slice(index).find(stays) ?? null;
  const nextRefId = nextEntry
    ? (nextEntry.kind === "header" ? groupById(nextEntry.groupId)?.anchorId : (nextEntry.wsId ?? nextEntry.id))
    : null;
  const nextWorkspace = nextRefId ? ws.find((w) => w.id === nextRefId) : null;

  let container;
  if (extra && extra.side === "below") {
    // Nest with what's below: a header below means "above the next group",
    // i.e. ungrouped; a row below means its group (or ungrouped).
    container = nextAny && nextAny.kind === "ws" ? nextAny.groupId : null;
  } else {
    container = prev ? prev.groupId : null;
    // Dropping right below a collapsed group's header means "after the whole
    // group", not "into it" (its rows are hidden), unless it lives there.
    if (prev && prev.kind === "header") {
      const g = groupById(prev.groupId);
      if (g && isCollapsed(g) && dragged.group !== g.id) container = null;
    }
  }

  for (const rid of movingIds) {
    const row = ws.find((w) => w.id === rid);
    if (!row) continue;
    if ((row.group ?? null) !== container) {
      if (container) {
        cmux("workspace.group.add", { group_id: container, workspace_id: rid });
      } else {
        cmux("workspace.group.remove", { workspace_id: rid });
      }
    }
  }

  if (bulk) {
    // Atomic block placement: send the full tabs order with the moving rows
    // inserted contiguously before the anchor.
    const rest = ws.map((x) => x.id).filter((x) => !moving.has(x));
    let insertAt = nextWorkspace ? rest.indexOf(nextWorkspace.id) : rest.length;
    if (insertAt < 0) insertAt = rest.length;
    const full = [...rest.slice(0, insertAt), ...movingIds, ...rest.slice(insertAt)];
    setOrderOverride(full); // gather instantly; reorder_many echoes behind it
    cmux("workspace.reorder_many", { workspace_ids: JSON.stringify(full) });
    clearMultiSelect();
    return;
  }

  if (nextWorkspace) {
    const draggedPosition = ws.findIndex((w) => w.id === dragged.id);
    const before = ws.findIndex((w) => w.id === nextWorkspace.id);
    const target = draggedPosition < before ? before - 1 : before;
    cmux("workspace.reorder", { workspace_id: id, index: target });
  } else {
    cmux("workspace.reorder", { workspace_id: id, index: ws.length - 1 });
  }
  // Dragging an unselected row with a selection active clears the stale
  // selection (platform convention).
  clearMultiSelect();
}

// --- rows ----------------------------------------------------------------------
function workspaceMenu(w) {
  const act = (action) => () =>
    cmux("workspace.action", { action, workspace_id: w().id });
  // あとから作成したグループも表示されるよう、一覧は毎回作り直す
  const groupItems = [ForEach({ items: () => data.groups() ?? [], key: (g) => g.id }, (g) =>
    Button(() => String(g()?.name ?? ""), () => {
      for (const id of bulkIds(w())) cmux("workspace.group.add", { group_id: g().id, workspace_id: id });
      clearMultiSelect();
    }))];
  const count = () => bulkIds(w()).length;
  return [
    Button(() => (count() > 1 ? "New Group from " + count() + " Workspaces" : "New Group with This"), () => {
      cmux("workspace.group.create", {
        name: "New Group",
        child_workspace_ids: JSON.stringify(bulkIds(w())),
      });
      clearMultiSelect();
    }),
    Divider(),
    Button("Rename", () => setEditingId(w().id)),
    Button(() => (w()?.pinned ? "Unpin" : "Pin"), () =>
      cmux("workspace.action", { action: w()?.pinned ? "unpin" : "pin", workspace_id: w().id })),
    Button(() => (w()?.unread > 0 ? "Mark as Read" : "Mark as Unread"), () =>
      cmux("workspace.action", { action: w()?.unread > 0 ? "mark_read" : "mark_unread", workspace_id: w().id })),
    Divider(),
    Menu("Move", [
      Button("Move Up", act("move_up")),
      Button("Move Down", act("move_down")),
      Button("Move to Top", act("move_top")),
    ]),
    Menu("Move to Group", groupItems),
    Button("Remove from Group", () => cmux("workspace.group.remove", { workspace_id: w().id })),
    Divider(),
    Button("Close Others", act("close_others")).destructive(),
    Button(() => (count() > 1 ? "Close " + count() + " Workspaces" : "Close"), () => {
      for (const id of bulkIds(w())) closeWorkspace(id);
      clearMultiSelect();
    }).destructive(),
  ];
}

// 返事を待っているエージェントのペインへ移動する
function focusWaiting(w) {
  const agent = agentsOf(w).find((a) => a.status === "needs_input");
  if (!w) return;
  if (agent?.surfaceId) cmux("surface.focus", { surface_id: agent.surfaceId, workspace_id: w.id });
  else selectWorkspace(w.id);
}

// ワークスペースの負荷。端末のプロセスとその子孫の、CPU の使用率（1 コアが 100）とメモリの使用量（MB）の合計。
// 数値は cmux/sidebar-feed.py が渡す。届いていなければ null
const LOAD_WARN = "#e0af68";
const LOAD_HIGH = "#f7768e";
const CPU_LIMITS = [200, 400]; // これ以上で黄、赤（%）
const MEM_LIMITS = [4096, 8192]; // これ以上で黄、赤（MB）
function loadOf(w) {
  const pair = sysData()?.load?.[String(w?.id ?? "").toLowerCase()];
  if (!Array.isArray(pair) || num(pair[0]) === null || num(pair[1]) === null) return null;
  return { cpu: pair[0], mem: pair[1] };
}
const remoteColor = (w) => (remoteOf(w)?.connected === false ? LOAD_HIGH : isSelected(w) ? REMOTE_COLOR : mix(REMOTE_COLOR, BG, 0.3));
const rowLoadColor = (value, limits, w) =>
  (value >= limits[1] ? LOAD_HIGH : value >= limits[0] ? LOAD_WARN : isSelected(w) ? SUBTEXT : FAINT);

const LEAD = 8; // 行の左端の、状態の点の幅
const WATERMARK = 46; // 行の背景に表示する番号の大きさ
const WATERMARK_DROP = 2; // 番号を中央から下げる量
const digitOf = (w) => String(shortcutDigits().get(w?.id) ?? "");

// 番号の無い行（9 個目以降で、最後ではない行）には、番号の代わりに動物の絵文字を背景に表示する。
// ワークスペースの ID から決めるので、同じワークスペースにはいつも同じ絵文字が表示される。
// 番号の無い行どうしでは重複しないように、先に使われていたら次の絵文字へずらす
const MASCOTS = ["🐰", "🐹", "🐱", "🐶", "🦊", "🐻", "🐼", "🐨", "🐯", "🦁", "🐸", "🐵", "🐧", "🐥", "🦉", "🐺", "🐮", "🐷", "🐭"];
const MASCOT_SIZE = 32;
function pickMascots(ids) {
  const out = new Map();
  const used = new Set();
  for (const id of ids) {
    let h = 0;
    for (const ch of String(id)) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
    let i = h % MASCOTS.length;
    for (let n = 0; n < MASCOTS.length && used.has(i); n += 1) i = (i + 1) % MASCOTS.length;
    used.add(i);
    out.set(id, MASCOTS[i]);
  }
  return out;
}
const mascots = computed(() => pickMascots(
  flatEntries().filter((e) => e.kind === "ws" && !shortcutDigits().has(e.wsId)).map((e) => e.wsId)));
const mascotOf = (w) => mascots().get(w?.id) ?? "";

function workspaceRow(w, entry) {
  // 行の内容は 3 行。1 行目は状態の点とタイトル、2 行目は場所の情報（ブランチ、プルリクエスト、ポート）と稼働のグラフ、
  // 3 行目は負荷（CPU とメモリ）。
  // 未読の数とピンは右端に重ねて表示する（専用の幅を取らない）。
  // 番号は行の上下の中央に、未読の数などは右上に配置するので、ZStack を 2 段にする
  return ZStack({ alignment: "trailing" }, [
    // Cmd+数字で移動できる番号。行の背景に大きく表示する。高さを固定して、行の高さを押し広げないようにする
    VStack({ spacing: 0 }, [
    // 見た目の中央に合うように、上に透明な余白を配置して少し下げる
    Rectangle({ height: WATERMARK_DROP * 2 }).fill("clear"),
    HStack({ spacing: 0 }, [
      Spacer({ minLength: 0 }),
      Text(() => digitOf(w()) || mascotOf(w()))
        .font(() => (digitOf(w()) ? WATERMARK : MASCOT_SIZE)).weight("black").italic()
        .lineLimit(1).fixedSize()
        .color(() => stateOf(w())?.color ?? TEXT)
        .opacity(() => (!digitOf(w()) ? 0.45 : stateOf(w()) ? 0.3 : 0.14)),
    ]).frame({ maxWidth: "infinity", height: 38 }).paddingHorizontal(8),
    ]),
    ZStack({ alignment: "topTrailing" }, [
    HStack({ spacing: 0 }, [
      VStack({ spacing: 0, alignment: "leading" }, [
        HStack({ spacing: 6 }, [
          // 状態は色の点だけで表す。詳細は右のボードに表示する
          Circle({ size: 6 })
            .fill(() => stateOf(w())?.color ?? GHOST)
            .opacity(() => blink(w()))
            .frame({ width: LEAD }),
          Text(() => displayTitle(w()))
            .font(11).monospaced()
            .weight(() => (isSelected(w()) ? "bold" : "medium"))
            .lineLimit(1)
            .truncation("tail")
            .marquee()
            .color(() => (isSelected(w()) ? TEXT : SUBTEXT)),
          Spacer({ minLength: 0 }),
        ]),
        HStack({ spacing: 4 }, [
          // 1 行目の点の幅だけ空けて、タイトルと左端をそろえる
          Text("").frame({ width: LEAD }),
          // 返事待ちのときだけラベルを表示する。本人の対応が必要なのはこの状態だけのため
          Text(() => (isWaiting(w()) ? "WAIT" : ""))
            .font(8).monospaced().weight("bold")
            .color(BG)
            .paddingHorizontal(() => (isWaiting(w()) ? 4 : 0))
            .paddingVertical(() => (isWaiting(w()) ? 1 : 0))
            .background(() => (isWaiting(w()) ? STATE.needs_input.color : null))
            .cornerRadius(2)
            .lineLimit(1)
            .fixedSize()
            .opacity(() => blink(w()))
            // 押すと、返事を待っているペインへ直接移動する
            .onTap(() => focusWaiting(w())),
          // main などの基幹ブランチ以外のブランチは明るく表示する。未コミットの変更があれば、黄の印を添える
          Image("arrow.triangle.branch")
            .font(8).color(() => branchColor(w()))
            .opacity(() => (branchOf(w()) ? 1 : 0)),
          Text(() => branchOf(w()))
            .font(9).monospaced()
            .lineLimit(1)
            .truncation("middle")
            .color(() => branchColor(w())),
          Text(() => (dirtyOf(w()) ? "✱" : ""))
            .font(8).weight("bold").lineLimit(1).fixedSize()
            .color("#e0af68"),
          // プルリクエスト。オープン、マージ済み、クローズで色を変える
          Text(() => (prOf(w()) ? "#" + prOf(w()).number : ""))
            .font(9).monospaced().weight("bold")
            .lineLimit(1)
            .fixedSize()
            .color(() => PR_COLOR[prOf(w())?.status] ?? FAINT)
            .layoutPriority(2)
            .help("Open pull request")
            .onTap(() => { if (prOf(w())?.url) openURL(prOf(w()).url); }),
          // タブの数（全ペインの合計）
          Image("square.on.square")
            .font(8).color(() => (isSelected(w()) ? SUBTEXT : FAINT))
            .opacity(() => (tabCount(w()) > 0 ? 1 : 0))
            .frame(() => ({ width: tabCount(w()) > 0 ? 10 : 0 })),
          Text(() => (tabCount(w()) > 0 ? String(tabCount(w())) : ""))
            .font(9).monospaced().weight("bold")
            .lineLimit(1).fixedSize()
            .color(() => (isSelected(w()) ? SUBTEXT : FAINT)),
          // リッスンしているポート。開発用のサーバーがどこで起動しているかが分かる
          Text(() => (portsOf(w()).length ? ":" + portsOf(w())[0] + (portsOf(w()).length > 1 ? "+" : "") : ""))
            .font(9).monospaced()
            .lineLimit(1)
            .fixedSize()
            .color("#73daca")
            .layoutPriority(1),
          Spacer({ minLength: 0 }),
          graphLine(() => rowSpark(w()), HEAT, 9).layoutPriority(2),
        ]),
        HStack({ spacing: 4 }, [
          Text("").frame({ width: LEAD }),
          ForEach({ items: () => (remoteOf(w()) ? [] : ["load"]), key: (k) => k }, () => HStack({ spacing: 4 }, [
            Text("CPU").font(9).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize(),
            Text(() => (loadOf(w()) ? loadOf(w()).cpu + "%" : "--"))
              .font(10).monospaced().weight("bold").lineLimit(1).fixedSize()
              .color(() => (loadOf(w()) ? rowLoadColor(loadOf(w()).cpu, CPU_LIMITS, w()) : GHOST)),
            Text("MEM").font(9).monospaced().weight("bold").color(FAINT).lineLimit(1).fixedSize().paddingHorizontal(2),
            Text(() => (loadOf(w()) ? sizeText(loadOf(w()).mem) : "--"))
              .font(10).monospaced().weight("bold").lineLimit(1).fixedSize()
              .color(() => (loadOf(w()) ? rowLoadColor(loadOf(w()).mem, MEM_LIMITS, w()) : GHOST)),
          ])),
          // 別のマシンに接続したワークスペース。負荷の代わりに、どのマシンで実行しているかを表示する。切断されていれば赤
          ForEach({ items: () => (remoteOf(w()) ? ["remote"] : []), key: (k) => k }, () => HStack({ spacing: 4 }, [
            Image("server.rack").font(8).color(() => remoteColor(w())),
            Text(() => String(remoteOf(w())?.target ?? ""))
              .font(10).monospaced().weight("bold").lineLimit(1).truncation("tail")
              .color(() => remoteColor(w())),
            Text(() => (remoteOf(w())?.connected === false ? String(remoteOf(w()).state || "disconnected") : ""))
              .font(9).monospaced().lineLimit(1).fixedSize().color(LOAD_HIGH),
          ])),
          Spacer({ minLength: 0 }),
        ]),
      ]).frame({ maxWidth: "infinity" }),
    ]),
    ZStack({}, [
      // 行に閉じるボタンは配置しない（誤って押しやすいため）。閉じる操作は右クリックのメニューから行う
      // 1 桁は真円、2 桁以上は同じ高さのまま横に伸ばす。
      // 背景は frame の内側にしか塗られず、frame の中の文字は左寄せになるので、
      // 透明な文字で大きさを決めた背景を塗り、その上に数字を重ねて中央に配置する
      ZStack({}, [
        HStack({ spacing: 0 }, [
          unreadText(w).color("clear")
            .paddingHorizontal(() => (w()?.unread > 9 ? 4 : 0))
            .frame(() => (w()?.unread > 0 ? { minWidth: BADGE, height: BADGE } : { minWidth: 0, height: 0 })),
        ])
          .background(() => (w()?.unread > 0 ? "#E4573D" : null))
          .cornerRadius(BADGE / 2),
        unreadText(w).color("white"),
      ]),
      // Pin marker shows when pinned and no unread badge claims the slot.
      Image("pin.fill")
        .font(8).color("tertiary")
        .opacity(() => (w()?.pinned && !(w()?.unread > 0) ? 1 : 0)),
    ]),
    ]),
  ])
    .paddingHorizontal(8)
    .paddingVertical(5)
    .cornerRadius(4)
    .background(() => (isMultiSelected(w()) ? "#7aa2f755" : rowFill(w(), isSelected(w()), false)))
    .hoverBackground(() => (isMultiSelected(w()) ? "#7aa2f755" : rowFill(w(), isSelected(w()), true)))
    .borderColor(() => rowBorder(w(), isSelected(w())))
    .borderWidth(1)
    .frame({ maxWidth: "infinity" })
    .block(() => (entry().groupId ? "h:" + entry().groupId : null))
    .dragSet(() => (isMultiSelected(w()) ? "multi" : null))
    .onTap((payload) => handleRowClick(w(), payload))
    .onDoubleTap(() => setEditingId(w().id))
    .contextMenu(workspaceMenu(w));
}

// In-place editor row (same box as a workspace row).
function workspaceEditRow(w, entry) {
  return HStack({ spacing: 8 }, [
    TextField(() => w()?.title ?? "", {
      placeholder: "Workspace name",
      onSubmit: (t) => {
        const title = (t ?? "").trim();
        if (title) {
          titles.set(w().id, title);
          cmux("workspace.action", { action: "rename", workspace_id: w().id, title });
        } else {
          cmux("workspace.action", { action: "clear_name", workspace_id: w().id });
        }
        setEditingId(null);
      },
      onCancel: () => setEditingId(null),
    }).font(11),
  ])
    .paddingHorizontal(8)
    .paddingVertical(6)
    .cornerRadius(4)
    .background("#7f7f7f3d")
    .frame({ maxWidth: "infinity", minHeight: 46 }); // 通常の行（3 行）と同じ高さにして、行の位置がずれないようにする
}

function groupHeader(groupId) {
  const g = () => groupById(groupId) ?? { id: groupId, name: "", collapsed: false, pinned: false };
  const anchor = () => (data.workspaces() ?? []).find((w) => w.id === g().anchorId);
  const groupAct = (action) => () =>
    cmux("workspace.group.action", { group_id: groupId, action });
  // グループの中で実行中のワークスペースと、返事を待っているワークスペースの数
  const tally = computed(() => {
    const members = list(data.workspaces()).filter((w) => w.group === groupId);
    return {
      waiting: members.filter((w) => isWaiting(w)).length,
      running: members.filter((w) => lead(w)?.status === "working").length,
    };
  });
  const waiting = () => tally().waiting;
  const running = () => tally().running;
  return HStack({ spacing: 5 }, [
    Image("chevron.right")
      .font(8).weight("bold").color(FAINT)
      .rotation(() => (isCollapsed(g()) ? 0 : 90))
      .frame({ width: 10, height: 14 }),
    Text(() => String(g().name || "").toUpperCase())
      .font(9).monospaced().weight("bold").lineLimit(1).truncation("tail")
      .color(() => (isSelected(anchor()) ? TEXT : FAINT)),
    Rectangle({ height: 1 }).fill(GHOST).frame({ maxWidth: "infinity" }),
    Text(() => (waiting() ? "◆" + waiting() : ""))
      .font(9).monospaced().weight("bold").color(STATE.needs_input.color).lineLimit(1).fixedSize(),
    Text(() => (running() ? "▸" + running() : ""))
      .font(9).monospaced().weight("bold").color(STATE.working.color).lineLimit(1).fixedSize(),
  ])
    .paddingLeading(6)
    .paddingTrailing(8)
    .paddingTop(7)
    .paddingBottom(3)
    .cornerRadius(4)
    .hoverBackground("#7f7f7f1c")
    .frame({ maxWidth: "infinity" })
    .fixed()
    .block("h:" + groupId)
    // 行のどこを押しても開閉する。グループ自身のワークスペースへの移動と名前の変更は、右クリックのメニューから行う。
    // ダブルクリックには何も割り当てない（2 回のタップとして届くので、開閉が 2 回実行されてしまう）
    .onTap(() => toggleCollapse(g()))
    .contextMenu([
      Button("Open Group Workspace", () => selectWorkspace(anchor()?.id)),
      Divider(),
      Button("Rename Group", () => setEditingId("h:" + groupId)),
      Button(() => (isCollapsed(g()) ? "Expand" : "Collapse"), () => toggleCollapse(g())),
      Button(() => (g().pinned ? "Unpin Group" : "Pin Group"), () =>
        cmux("workspace.group.action", { group_id: groupId, action: g().pinned ? "unpin" : "pin" })),
      Divider(),
      Button("Ungroup", groupAct("ungroup")),
      Button("Delete Group", groupAct("delete")).destructive(),
    ]);
}

// 見出しと同じ寸法にして、名前の編集を始めても行の位置がずれないようにする
function groupEditRow(groupId) {
  const g = () => groupById(groupId);
  return HStack({ spacing: 5 }, [
    Image("chevron.right")
      .font(8).weight("bold").color(FAINT)
      .rotation(() => (isCollapsed(g() ?? {}) ? 0 : 90))
      .frame({ width: 10, height: 14 }),
    TextField(() => g()?.name ?? "", {
      placeholder: "Group name",
      onSubmit: (t) => {
        const name = (t ?? "").trim();
        if (name) cmux("workspace.group.rename", { group_id: groupId, name });
        setEditingId(null);
      },
      onCancel: () => setEditingId(null),
    }).font(9).monospaced().weight("bold"),
  ])
    .paddingLeading(6)
    .paddingTrailing(8)
    .paddingTop(7)
    .paddingBottom(3)
    .cornerRadius(4)
    .background("#7f7f7f3d")
    .frame({ maxWidth: "infinity" })
    .fixed();
}

// --- root ------------------------------------------------------------------------
sidebar(() =>
  VStack({ spacing: 4 }, [
  header(),
  Reorderable(
    {
      items: flatEntries,
      key: (e) => e.id,
      spacing: 2,
      onMove: handleMove,
    },
    (e, key) => {
      const entry = e(); // kind, ids, and editing are stable per key
      if (entry.kind === "header") {
        return entry.editing ? groupEditRow(entry.groupId) : groupHeader(entry.groupId);
      }
      // 行の中の 30 か所ほどが同じワークスペースを参照するので、検索は 1 回にする
      const w = computed(() => (data.workspaces() ?? []).find((x) => x.id === entry.wsId));
      return entry.editing ? workspaceEditRow(w, e) : workspaceRow(w, e);
    }
  ),
  ForEach({ items: () => (sysData()?.docker ? [sysData().docker] : []), key: () => "docker" }, (docker) =>
    // 別のマシンの区画が並ぶときだけ、手元の区画にもマシンの名前を付ける（メーターの見出しと同じ）
    dockerSection(docker, { icon: "laptopcomputer", color: LOCAL_COLOR, name: () => (sysData()?.remote ? sysData()?.name : null) })),
  // 接続先のコンテナ。開発の処理を接続先で実行していると、手元の区画には現れない。コンテナが無ければ、区画を表示しない
  ForEach({ items: () => (sysData()?.remote?.up && sysData().remote.docker?.n ? [sysData().remote.docker] : []), key: () => "far-docker" },
    (docker) => dockerSection(docker, { icon: "server.rack", color: REMOTE_COLOR, name: () => sysData()?.remote?.name })),
  ])
)
