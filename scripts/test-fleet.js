// cmux が渡すワークスペースと時計を固定し、サイドバーの集計と移動先を確認する。
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

const id = "ABCDEF01-1234-4567-8901-ABCDEF123456";
const w = { id, agents: [{ kind: "claude", status: "idle" }, { kind: "codex", status: "working" }] };
const anchor = { id: "anchor" };
let epoch = 100;
let focused;
let listed = [w, anchor];
const sent = [];
let groups = [];
let selected = null;
let root;

// サイドバーの部品のスタブ。cmux と同じように、値を返す関数を評価し、子の要素を描画する。
// 描画した結果は { type, texts, children, on } の木になる（on はタップなどの操作）
function element(type, args) {
  const node = { type, texts: [], children: [], on: {} };
  const take = (value) => {
    if (typeof value === "function") return take(value());
    if (Array.isArray(value)) return value.forEach(take);
    if (value?.node) node.children.push(value.node);
    else if (typeof value === "string") node.texts.push(value);
    else if (value && typeof value === "object") Object.values(value).forEach((v) => { if (typeof v === "function") v(); });
  };
  if (type === "ForEach" || type === "Reorderable") {
    const [{ items, key, onMove }, render] = args;
    if (onMove) node.on.onMove = onMove;
    for (const one of items()) take(render(() => one, key(one)));
  } else if (type === "Button") {
    take(args[0]);
    node.on.onTap = args[1];
  } else if (type === "TextField") {
    take(args[0]);
    Object.assign(node.on, args[1]);
  } else args.forEach(take);
  const chain = new Proxy({ node }, {
    get: (target, name) => {
      if (name === "node") return node;
      return (...given) => {
        if (String(name).startsWith("on")) node.on[name] = given[0];
        else if (name === "contextMenu") node.menu = element("Menu", given).node;
        else given.forEach((v) => { if (typeof v === "function") v(); });
        return chain;
      };
    },
  });
  return chain;
}
const parts = Object.fromEntries(["Button", "Capsule", "Circle", "Divider", "ForEach", "HStack", "Image", "Menu", "Rectangle", "Reorderable",
  "Spacer", "Text", "TextField", "VStack", "ZStack"].map((type) => [type, (...args) => element(type, args)]));

const ctx = vm.createContext({
  ...parts,
  data: { workspaces: () => listed, groups: () => groups, clock: () => ({ epoch, time: "12:00" }), selectedId: () => selected },
  computed: (read) => read, signal: (v) => [() => v, (next) => { v = next; }], sidebar: (render) => { root = render; }, openURL: () => {},
  cmux: (verb, params) => { focused = [verb, params.surface_id, params.workspace_id]; sent.push([verb, params]); },
});
vm.runInContext(fs.readFileSync("cmux/sidebars/fleet.js", "utf8"), ctx);
const { fleet, lead, focusWaiting, history } = vm.runInContext("({fleet, lead, focusWaiting, history})", ctx);
const rows = [
  { workspaceId: id.toLowerCase(), surfaceId: "surface", phase: "waiting", sinceEpoch: 77, lastActivityAt: 81 },
  { workspaceId: id, phase: "busy", sinceEpoch: 51 },
  { workspaceId: null, phase: "busy" },
  { workspaceId: "another-window", phase: "busy" },
];
function note(agents) {
  anchor.description = "@sys " + JSON.stringify({ at: 80, agents });
}
note(rows);
assert.equal(lead(w).status, "needs_input");
assert.equal(lead(w).lastActivityAt, 81);
focusWaiting(w);
assert.deepEqual(focused, ["surface.focus", "surface", id]);
assert.equal(fleet().run, 4);
assert.equal(fleet().cap, 5);
assert.equal(fleet().streak.since, 51);
assert.equal(history.get(id).get(4).busy, 1);
note([]);
assert.equal(fleet().cap, 1);
for (const agents of [undefined, rows]) {
  note(agents);
  if (agents) epoch = 110;
  assert.equal(fleet().run, 1);
  assert.equal(fleet().cap, 2);
}
// 終了を通知しないまま停止した Codex は「実行中」のまま残る。長く更新の無いエージェントは数えない
epoch = 2000;
w.agents[1].lastActivityAt = epoch;
w.agents.push({ kind: "codex", status: "working", lastActivityAt: 1000 }, { kind: "codex", status: "working", lastActivityAt: 1900 });
note(undefined);
assert.equal(fleet().run, 2);
assert.equal(fleet().cap, 3);
note([{ workspaceId: id, phase: "idle" }]);
anchor.description = anchor.description.replace('"at":80', '"at":1999');
assert.equal(fleet().run, 2);
assert.equal(fleet().cap, 3);
// 不正な時刻や未来の説明文が、別のアンカーの有効な値を隠さない
const { sysData } = vm.runInContext("({sysData})", ctx);
const mark = require("node:child_process").execFileSync("python3",
  ["-c", 'import runpy; print(runpy.run_path("cmux/sidebar-feed.py")["MARK"], end="")'], { encoding: "utf8" });
assert.equal(vm.runInContext("SYS_MARK", ctx), mark);
const candidate = (at) => ({ id: "other", description: "@sys " + JSON.stringify({ at }) });
for (const at of [undefined, null, "2000", 5600]) {
  listed = [candidate(at), anchor];
  assert.equal(sysData()?.at, 1999, "不正な時刻の説明文を採用した: " + at);
}
listed = [candidate(1970)];
assert.equal(sysData(), null);
listed = [candidate(1971)];
assert.equal(sysData()?.at, 1971);
listed = [w, anchor];
// CPU の取得から 25 秒後に書き込んでも、各項目の表示期限は取得時刻から数える
{
  const { boardAgents } = vm.runInContext("({boardAgents})", ctx);
  anchor.description = "@sys " + JSON.stringify({ at: 1995, collectedAt: { cpu: 1970, disk: 1980, agents: 1980 },
    cpu: { pct: 31 }, disk: { pct: 6 }, agents: [] });
  const snapshot = () => [sysData().cpu?.pct, sysData().disk?.pct, boardAgents() !== null];
  epoch = 1999;
  assert.deepEqual(snapshot(), [31, 6, true]);
  epoch = 2000;
  assert.deepEqual(snapshot(), [undefined, 6, true]);
  epoch = 2010;
  assert.deepEqual(snapshot(), [undefined, undefined, false]);
  epoch = 2000;
}
// 正常な空の一覧が失効しても、更新の止まった手元の Claude を実行中に戻さない
{
  const local = { id, agents: [{ kind: "claude", status: "working", lastActivityAt: 1000 }] };
  listed = [local, anchor];
  anchor.description = '@sys {"at":1971,"agents":[]}';
  assert.equal(lead(local), null);
  epoch++;
  assert.equal(lead(local), null);
  local.agents[0].lastActivityAt = epoch;
  assert.equal(lead(local)?.status, "working");
  epoch--;
  listed = [w, anchor];
}
// ワークスペースの負荷。ID は大文字と小文字をそろえて照合し、しきい値で色を変える
const { loadOf, rowLoadColor, sizeText, CPU_LIMITS, MEM_LIMITS, LOAD_WARN, LOAD_HIGH } =
  vm.runInContext("({loadOf, rowLoadColor, sizeText, CPU_LIMITS, MEM_LIMITS, LOAD_WARN, LOAD_HIGH})", ctx);
anchor.description = "@sys " + JSON.stringify({ at: 1999, load: { [id.toLowerCase()]: [240, 9000] } });
assert.deepEqual({ ...loadOf(w) }, { cpu: 240, mem: 9000 });
assert.equal(loadOf(anchor), null);
assert.equal(rowLoadColor(240, CPU_LIMITS, w), LOAD_WARN);
assert.equal(rowLoadColor(400, CPU_LIMITS, w), LOAD_HIGH);
assert.equal(rowLoadColor(9000, MEM_LIMITS, w), LOAD_HIGH);
assert.notEqual(rowLoadColor(199, CPU_LIMITS, w), LOAD_WARN);
assert.equal(sizeText(598), "598M");
assert.equal(sizeText(4276), "4.2G");
assert.equal(vm.runInContext("RECLAIM_WARN_MIB", ctx), 20 * 1024);
// 1 列の秒数や警告色を変更しても、履歴は 30 分で、行とメーターの色は一致する
{
  const variant = vm.createContext({ ...ctx, sidebar: () => {} });
  const source = fs.readFileSync("cmux/sidebars/fleet.js", "utf8")
    .replace(/const BUCKET = \d+;/, "const BUCKET = 10;")
    .replace(/const LOAD_WARN = .*?;/, 'const LOAD_WARN = "#ffaa00";')
    .replace(/const LOAD_HIGH = .*?;/, 'const LOAD_HIGH = "#ff0000";');
  vm.runInContext(source, variant);
  const { BUCKET, FLEET_KEEP, loadColor, swapColor, chargeColor } =
    vm.runInContext("({BUCKET, FLEET_KEEP, loadColor, swapColor, chargeColor})", variant);
  assert.equal(BUCKET * FLEET_KEEP, 30 * 60);
  for (const [color, warn, high] of [[loadColor, 70, 90], [swapColor, 25, 50], [chargeColor, 30, 15]]) {
    assert.deepEqual([color(warn), color(high)], ["#ffaa00", "#ff0000"]);
  }
}
const { litCells } = vm.runInContext("({litCells})", ctx);
assert.deepEqual([null, 0, 0.01, 0.5, 1].map((ratio) => litCells(ratio, 8)), [0, 1, 1, 4, 8]);
assert.equal(litCells(0.31, 24), 7);
// 同じ描画中に状態が更新されても、全体の数には各稼働計が読み取った値を使う
{
  const local = { id, agents: [{ kind: "codex", status: "working" }, { kind: "codex", status: "ended" }] };
  const snapshot = vm.createContext({ ...ctx, sidebar: () => {}, computed: (read) => {
    let value;
    return () => (value ??= read());
  } });
  listed = [local, { id: "box", description: '@sys {"at":2000,"remote":{"name":"box","up":true,"agents":[{"phase":"busy"},{"phase":"idle"}]}}' }];
  vm.runInContext(fs.readFileSync("cmux/sidebars/fleet.js", "utf8"), snapshot);
  const { hereLoad, farLoad, fleet } = vm.runInContext("({hereLoad, farLoad, fleet})", snapshot);
  assert.deepEqual([hereLoad().cap, farLoad().cap], [1, 2]);
  local.agents = [];
  assert.equal(fleet().run, 2);
  assert.equal(fleet().cap, 3);
  listed = [w, anchor];
}
// 番号の無い行の背景に表示する絵文字。同じ ID には常に同じ絵文字を使い、行どうしでは重複しない
const { pickMascots, MASCOTS } = vm.runInContext("({pickMascots, MASCOTS})", ctx);
const many = Array.from({ length: MASCOTS.length }, (_, i) => "ws-" + i);
const picked = pickMascots(many);
assert.equal(new Set(picked.values()).size, MASCOTS.length);
assert.equal(pickMascots(["ws-3"]).get("ws-3"), pickMascots(["ws-3"]).get("ws-3"));
assert.ok(MASCOTS.includes(pickMascots([id]).get(id)));
// Docker のセクション。メモリは VM の割り当てに対する割合で表す
const { dockerPct } = vm.runInContext("({dockerPct})", ctx);
assert.equal(dockerPct({ mem: 2419, cap: 7837 }), 31);
assert.equal(dockerPct({ mem: 1536, cap: 8192 }), 19);
assert.equal(dockerPct({ mem: 1536, cap: null }), null);
assert.equal(dockerPct({ n: 0 }), null);
assert.equal(sizeText(2419), "2.4G");
assert.equal(sizeText(179), "179M");
// エージェント自身が開いているポートは、行に表示しない
const { portsOf } = vm.runInContext("({portsOf})", ctx);
anchor.description = "@sys " + JSON.stringify({ at: 1999, agentPorts: [51782] });
assert.deepEqual([...portsOf({ ports: [51782, 3210, 5173] })], [3210, 5173]);
assert.deepEqual([...portsOf({ ports: ["51782"] })], []);
anchor.description = "@sys " + JSON.stringify({ at: 1999 });
assert.deepEqual([...portsOf({ ports: [51782, 3210] })], [51782, 3210]);
// タブの数は、cmux が渡すタブをそのまま数える
const { tabCount } = vm.runInContext("({tabCount})", ctx);
assert.equal(tabCount({ tabs: [{}, {}, {}] }), 3);
assert.equal(tabCount({}), 0);
// 別のマシンに接続したワークスペース。接続先の名前を表示し、ブランチは cmux が渡さないので、接続先から取得した値を使う
const { remoteOf, branchOf, dirtyOf, offTrunk } = vm.runInContext("({remoteOf, branchOf, dirtyOf, offTrunk})", ctx);
anchor.description = "@sys " + JSON.stringify({ at: 1999, remote: { name: "box", up: true, git: { [id.toLowerCase()]: ["feat/x", true] } } });
const far = { id, remote: { target: "box", state: "connected", connected: true } };
assert.equal(remoteOf(far).target, "box");
assert.equal(remoteOf({ id }), null);
assert.equal(remoteOf({ id, remote: { target: null } }), null);
assert.equal(branchOf(far), "feat/x");
const moved = { id, remote: { target: "other", connected: true } };
assert.equal(branchOf(moved), "", "変更前の接続先のブランチが残った");
assert.equal(dirtyOf(moved), false);
// 別のマシンのワークスペースは、選んでいなくても枠線をネオンの青にして目立たせる。切断されているときは赤
const { rowBorder, REMOTE_NEON } = vm.runInContext("({rowBorder, REMOTE_NEON})", ctx);
assert.equal(rowBorder(far, false), REMOTE_NEON);
assert.equal(rowBorder(far, true), REMOTE_NEON);
assert.equal(rowBorder({ id, remote: { target: "box", connected: false } }, false), LOAD_HIGH);
assert.equal(rowBorder({ id }, false), null);
// 別のマシンで実行中の Claude は、手元の一覧（agent-board）に含まれない。cmux が渡す状態を無視すると、返事待ちに気づけない
const farWaiting = { id: "FAR00000-0000-4000-8000-000000000001", remote: { target: "box", connected: true },
  agents: [{ kind: "claude", status: "needs_input" }] };
const beforeBoard = anchor.description;
anchor.description = "@sys " + JSON.stringify({ at: 1999, agents: [] });
assert.equal(lead({ id, agents: [{ kind: "claude", status: "needs_input" }] }), null, "手元の Claude に agent-board の判定を使っていない");
assert.equal(lead(farWaiting)?.status, "needs_input", "別のマシンの Claude の返事待ちを無視した");
assert.notEqual(rowBorder(farWaiting, false), REMOTE_NEON, "返事待ちの枠線が、別のマシンの枠線より優先されていない");
anchor.description = beforeBoard;
assert.equal(dirtyOf(far), true);
assert.equal(offTrunk(far), true);
// 手元のワークスペースには、接続先の値を使わない。cmux が渡す値があれば、そちらを使う
assert.equal(branchOf({ id }), "");
assert.equal(dirtyOf({ id }), false);
assert.equal(branchOf({ ...far, branch: "main", dirty: false }), "main");
assert.equal(dirtyOf({ ...far, branch: "main", dirty: false }), false);
assert.equal(branchOf({ id: "unknown", remote: far.remote }), "");
// 接続先で実行中のエージェントの数

const plain = (v) => JSON.parse(JSON.stringify(v)); // vm の中で作られた値を、vm の外の値に変換して比較する
const { setOrderOverride } = vm.runInContext("({setOrderOverride})", ctx);
// 先に描画した並びは、あとからワークスペースが増えても、本体の並びが一致すれば解除される
const { visibleWorkspaces } = vm.runInContext("({visibleWorkspaces})", ctx);
listed = [{ id: "x1" }, { id: "x2" }];
setOrderOverride(["x2", "x1"]);
assert.deepEqual(plain(visibleWorkspaces().map((x) => x.id)), ["x2", "x1"]);
listed = [{ id: "x2" }, { id: "x1" }, { id: "x3" }];
visibleWorkspaces();
listed = [{ id: "x3" }, { id: "x2" }, { id: "x1" }];
assert.deepEqual(plain(visibleWorkspaces().map((x) => x.id)), ["x3", "x2", "x1"]);
// 閉じる操作では、行を先に非表示にする。本体が確認を表示して取り消されたとき（ピン留め、実行中のプロセス）は、
// ワークスペースが残るので、行を再び表示する。表示しないと、開いているのにサイドバーから消えたままになる
const { closeWorkspace, OVERRIDE_WAIT } = vm.runInContext("({closeWorkspace, OVERRIDE_WAIT})", ctx);
const shown = () => plain(visibleWorkspaces().map((x) => x.id));
listed = [{ id: "k1", pinned: true }, { id: "k2" }];
closeWorkspace("k1");
assert.deepEqual(plain(sent.at(-1)), ["workspace.close", { workspace_id: "k1" }]);
assert.deepEqual(shown(), ["k2"]);
epoch += OVERRIDE_WAIT - 1;
assert.deepEqual(shown(), ["k2"]);
epoch += 1;
assert.deepEqual(shown(), ["k1", "k2"], "閉じられなかったワークスペースの行が再び表示されていない");
// 閉じられたワークスペースの行は、消えたままにする。同じ ID があとで現れても非表示にしない
closeWorkspace("k2");
listed = [{ id: "k1", pinned: true }];
assert.deepEqual(shown(), ["k1"]);
listed = [{ id: "k1", pinned: true }, { id: "k2" }];
assert.deepEqual(shown(), ["k1", "k2"]);
// 行に閉じるボタンを配置しない（誤って押しやすい。閉じる操作は右クリックのメニューから行う）
assert.ok(!/Image\("xmark"\)[\s\S]{0,300}closeWorkspace/.test(fs.readFileSync("cmux/sidebars/fleet.js", "utf8")));

// 先に描画した状態は、本体が反映しなければ期限で消え、本体の状態に戻る
const { isSelected, selectWorkspace, displayTitle, titles, isCollapsed, toggleCollapse } =
  vm.runInContext("({isSelected, selectWorkspace, displayTitle, titles, isCollapsed, toggleCollapse})", ctx);
const pair = [{ id: "s1", title: "one", selected: true }, { id: "s2", title: "two" }];
const folder = { id: "g1", name: "work", anchorId: "ga", collapsed: false };
listed = pair;
selected = "s1";
selectWorkspace("s2");
titles.set("s2", "renamed");
toggleCollapse(folder);
setOrderOverride(["s2", "s1"]);
const state = () => [isSelected(pair[0]), isSelected(pair[1]), displayTitle(pair[1]), isCollapsed(folder), shown().join()];
assert.deepEqual(state(), [false, true, "renamed", true, "s2,s1"]);
epoch += OVERRIDE_WAIT;
assert.deepEqual(state(), [true, false, "two", false, "s1,s2"], "反映されなかった操作の表示が残った");
// 本体が反映したら、期限を待たずに本体の状態を使う
selectWorkspace("s2");
selected = "s2";
assert.equal(isSelected({ id: "s2", selected: true }), true);
selected = "s1";
assert.equal(isSelected(pair[1]), false, "反映された選択が、次の選択を上書きした");

// 切断中のワークスペースのエージェントは、終了しても通知が届かない。「実行中」として扱わない
const lost = (connected) => ({ id: "l1", remote: { target: "box", connected }, agents: [{ kind: "claude", status: "working" }] });
assert.equal(lead(lost(true))?.status, "working");
assert.equal(lead(lost(false)), null, "切断中のワークスペースのエージェントを実行中と判定した");

// 描画。すべての種類の行と区画を描画し、本人が操作する部品から正しい命令が送られることを確認する
const walk = (node) => [node, ...node.children.flatMap(walk), ...(node.menu ? walk(node.menu) : [])];
const draw = () => walk(root().node);
const texts = (nodes) => nodes.flatMap((n) => n.texts);
const withText = (nodes, text, action) => nodes.filter((n) => n.on[action] && texts(walk({ ...n, menu: undefined })).includes(text));
groups = [{ id: "g", name: "work", anchorId: "anchor", collapsed: false }];
// 返事待ちと実行中が混在するときも、見出しは状態ごとにワークスペースを 1 回ずつ、稼働計はセッションごとに数える
{
  const { hereLoad, farLoad } = vm.runInContext("({hereLoad, farLoad})", ctx);
  const local = { id: "m1", group: "g" };
  const remote = { id: "m2", group: "g", remote: { target: "box", connected: true } };
  const phases = ["waiting", "busy", "busy"];
  listed = [{ id: "anchor", group: "g", description: "@sys " + JSON.stringify({
    at: epoch, agents: phases.map((phase) => ({ workspaceId: local.id, phase })),
    remote: { name: "box", up: true, agents: phases.map((phase) => ({ workspaceId: null, phase })) },
  }) }, local, remote];
  // 接続先の作業ディレクトリが重なると、行には cmux の状態を使う
  remote.agents = ["working", "working", "needs_input"].map((status) => ({ kind: "claude", status }));
  assert.deepEqual([hereLoad().run, hereLoad().cap, farLoad().run, farLoad().cap], [2, 3, 2, 3]);
  assert.deepEqual([lead(local).status, lead(remote).status], ["needs_input", "needs_input"]);
  assert.deepEqual(texts(draw()).filter((text) => /^[◆▸]\d+$/.test(text)), ["◆2", "▸2"]);
}
listed = [
  { id: "a", title: "alpha", color: "#3c4a6f", selected: true, unread: 12, branch: "feat/y", dirty: true, ports: [3000, 3001], tabs: [{}, {}],
    pr: { number: 7, status: "open", url: "https://example.com/7" }, agents: [{ kind: "codex", status: "needs_input", surfaceId: "pane" }] },
  { id: "anchor", title: "work", group: "g", description: "" },
  { id: "m1", title: "member one", group: "g", pinned: true },
  { id: "m2", title: "member two", group: "g", remote: { target: "box", connected: false, state: "lost" },
    agents: [{ kind: "claude", status: "idle" }, { kind: "codex", status: "idle" }] },
  { id: "o", title: "other", remote: { target: "elsewhere", connected: true }, agents: [{ kind: "codex", status: "idle" }] },
  { id: "b", title: "beta" },
];
selected = "a";
const machine = (remote, docker) => {
  listed[1].description = "@sys " + JSON.stringify({ at: epoch, name: "here", bat: { pct: 50, ac: true }, cpu: { pct: 95 }, mem: { pct: 75 },
    gpu: { pct: 33 }, disk: { pct: 61 }, net: { down: 2e6, up: 3e3 }, github: { rev: 1, pr: 2, failed: 1, iss: 0 }, load: { a: [240, 9000] }, remote, docker });
};
machine({ name: "box", up: true, disk: { pct: 10 }, swap: { pct: 26 }, gpu: { pct: 97 }, agents: [{ phase: "busy" }, { phase: "idle" }, { phase: "waiting" }], docker: { n: 2 },
  net: { down: 1, up: 2 } },
  { n: 3, cpu: 12, mem: 2148, cap: 8192, disk: [35687, 23864], top: [["app", 2, 2048], ["lonely", 1, 100]], more: 4 });
let drawn = draw();
// メーターは、どちらのマシンも 3 行。先頭（手元はバッテリー、接続先はスワップ）以外は、同じ位置に同じ項目を並べる
const meters = ["BAT", "SWP", "CPU", "MEM", "GPU", "DSK", "NET"];
assert.deepEqual(texts(drawn).filter((text) => meters.includes(text)).slice(0, 12),
  ["BAT", "CPU", "MEM", "GPU", "DSK", "NET", "SWP", "CPU", "MEM", "GPU", "DSK", "NET"], "メーターの並びが期待と異なる");
const meterRows = drawn.filter((n) => n.type === "HStack" && n.children.length === 2
  && meters.includes(texts(walk(n))[0])).map((n) => texts(walk(n)));
assert.deepEqual(meterRows, [
  ["BAT", "50%+", "CPU", "95%"], ["MEM", "75%", "GPU", "33%"], ["DSK", "61%", "NET", "↓2.0M", "↑3k"],
  ["SWP", "26%", "CPU", "--"], ["MEM", "--", "GPU", "97%"], ["DSK", "10%", "NET", "↓0", "↑0"],
]);
// スワップは、物理メモリに対する割合なので、25% から黄、50% から赤にする
const { swapColor } = vm.runInContext("({swapColor})", ctx);
// Docker の印は、コンテナを下から 5 個、3 個、1 個積んだ形
assert.equal(vm.runInContext("DOCKER_STACK.join('/')", ctx), "...#./.###./#####");
assert.deepEqual([24, 25, 50].map(swapColor), ["#7aa2f7", "#e0af68", "#f7768e"]);
for (const text of ["alpha", "WAIT", "feat/y", "#7", ":3000+", "240%", "8.8G", "WORK", "member one", "member two", "lost", "beta",
  "here", "50%+", "app", "×2", "+4 more", "Close", "Rename Group"]) {
  assert.ok(texts(drawn).includes(text), "描画されていない: " + text);
}
assert.ok(!texts(drawn).includes("OFFLINE"));
// 接続エラーは改行や制御文字を除いて 1 行で表示する
listed[3].remote.state = "接続失敗\r\n再試行\t不可\0\x1b\x7f\u0085\u2028\u2029";
assert.ok(texts(draw()).includes("接続失敗 再試行 不可"), "接続エラーに改行や制御文字が残った");
listed[3].remote.state = "\r\n\0";
assert.ok(texts(draw()).includes("disconnected"));
listed[3].remote.state = "lost";
// 接続先があるときは、稼働計をマシンごとに 1 つずつ並べる。接続先の分は、接続先から収集した数（実行中 1、全体 3）を表示する。
// 手元の分には、接続先に接続したワークスペースのエージェントを含めない
// 接続先の Claude Code は収集した数を使い、それ以外のエージェント（Codex など）は、接続したワークスペースの分を加える。
// 設定した接続先とは別のマシンに接続したワークスペースは、手元の分に数える。全体の数は、2 つの稼働計の合計と一致する
const dials = (nodes) => texts(nodes).filter((text) => /^\/\d+$/.test(text));
const localOnly = listed.filter((one) => one.remote?.target !== "box").flatMap((one) => one.agents ?? []).length;
assert.deepEqual(dials(drawn), ["/" + localOnly, "/3"], "稼働計がマシンごとに分かれていない");
assert.equal(fleet().cap, localOnly + 3, "全体の数が、2 つの稼働計の合計と一致しない");
// マシンごとの稼働計は、目盛りの上限を全体の数にする（実行中が 1、全体が 2 なら、針は中央を指す）
const { dialOf, angleOf } = vm.runInContext("({dialOf, angleOf})", ctx);
assert.equal(angleOf(dialOf(1, 2).run, dialOf(1, 2).max), 0);
assert.equal(dialOf(0, 0).max, 1);
// 切断した行には終了の通知が届かない。返事待ちも待機中も稼働計に残さない
machine({ name: "box", up: false });
listed[3].agents[0].status = "needs_input";
assert.deepEqual(dials(draw()), ["/" + localOnly, "/0"]);
assert.equal(lead(listed[3]), null);
assert.equal(texts(draw()).filter((text) => text === "WAIT").length, 1);
// 接続先から数を収集できていないあいだは、接続したワークスペースのエージェントを数える
listed[3].remote.connected = true;
machine({ name: "box", up: true, disk: { pct: 10 } }, undefined);
assert.deepEqual(dials(draw()), ["/" + localOnly, "/2"]);
// 説明文の数値が期限切れになっても、接続先のワークスペースは手元に移さない
epoch += 30;
assert.deepEqual(dials(draw()), ["/" + localOnly, "/2"]);
assert.ok(!texts(draw()).includes("10%"));
listed[3].remote.connected = false;
listed[3].agents[0].status = "idle";
machine({ name: "box", up: true, disk: { pct: 10 }, agents: [{ phase: "busy" }, { phase: "idle" }, { phase: "waiting" }], docker: { n: 2 }, net: { down: 1, up: 2 } },
  { n: 3, cpu: 12, mem: 2148, cap: 8192, disk: [35687, 23864], top: [["app", 2, 2048], ["lonely", 1, 100]], more: 4 });
drawn = draw();
assert.ok(!texts(drawn).includes("12:00"), "稼働計を 2 つ並べるときは、時計を表示しない");
assert.ok(!texts(drawn).includes("1/3"), "接続先の実行中の数を、稼働計と見出しの両方に表示している");
machine(undefined, { n: 3, cpu: 12, mem: 2148, cap: 8192, top: [["app", 2, 2048], ["lonely", 1, 100]], more: 4 });
assert.deepEqual(dials(draw()), ["/" + fleet().cap], "接続先が無いのに、稼働計を 2 つ表示している");
assert.ok(!texts(draw()).includes("here"), "接続先が無いのに、マシンの名前を表示している");
assert.ok(texts(draw()).includes("12:00"));
// VM のメモリを取得できなくても、コンテナの使用量は表示する
machine(undefined, { n: 2, cpu: 2, mem: 1536, cap: null });
const unknownCap = texts(draw());
assert.deepEqual(unknownCap.slice(unknownCap.lastIndexOf("MEM") + 1, unknownCap.lastIndexOf("MEM") + 3), ["1.5G", ""]);
// 接続先のコンテナは、手元のものとは別の区画に、マシンの名前を付けて表示する。接続先にコンテナが無ければ、区画を表示しない
machine({ name: "box", up: true, disk: { pct: 10 }, docker: { n: 1, cpu: 3, mem: 512, cap: 16384, top: [["voice", 1, 512]], more: 0 } },
  { n: 3, cpu: 12, mem: 2148, cap: 8192, top: [["app", 2, 2048]], more: 0 });
drawn = draw();
// Docker の区画の見出しは、印（四角形で描くので文字は無い）、マシンの名前、コンテナのアイコンと数。そのあとに MEM が続く
const dockerHeads = (nodes) => texts(nodes).map((text, i, all) => (text === "shippingbox" && all[i + 2] === "MEM" ? all.slice(i - 2, i + 2) : null))
  .filter(Boolean);
assert.equal(dockerHeads(drawn).length, 2, "接続先のコンテナの区画が無い");
const heads = dockerHeads(drawn);
assert.equal(texts(drawn).filter((text) => text === "shippingbox").length, 2, "マシンの見出しにもコンテナの数を表示している");
for (const [name, first] of [["here", "BAT"], ["box", "SWP"]]) {
  assert.equal(texts(drawn)[texts(drawn).indexOf(name) + 1], first, "マシン名とメーターの間に余分な表示がある");
}
assert.deepEqual(heads, [["laptopcomputer", "here", "shippingbox", "3"], ["server.rack", "box", "shippingbox", "1"]], "Docker の区画の見出しが期待と異なる");
for (const text of ["app", "voice", "512M"]) assert.ok(texts(drawn).includes(text), "描画されていない: " + text);
// 接続先があるときは、手元の区画（メーターと Docker）にも、マシンの名前を付ける
assert.equal(texts(drawn).filter((text) => text === "here").length, 2, "手元の Docker の区画に、マシンの名前が無い");
const named = texts(drawn).filter((text) => text === "box").length;
machine({ name: "box", up: true, disk: { pct: 10 }, docker: { n: 0 } }, { n: 3, cpu: 12, mem: 2148, cap: 8192, top: [["app", 2, 2048]], more: 0 });
drawn = draw();
assert.equal(dockerHeads(drawn).length, 1);
assert.equal(named, texts(drawn).filter((text) => text === "box").length + 1, "コンテナの区画に、接続先の名前が無い");
machine({ name: "box", up: false });
drawn = draw();
assert.ok(texts(drawn).includes("OFFLINE"), "接続できないマシンを OFFLINE と表示していない");
assert.equal(dockerHeads(drawn).length, 0);

// 不完全な説明文でも、件数と取得できた項目は残し、欠測を 0 や文字列にしない
const original = listed[1].description;
listed[1].description = "@sys " + JSON.stringify({ at: epoch, cpu: {}, mem: { pct: null }, net: { down: null },
  docker: { n: 2, cap: 8192, disk: [null, 0] }, remote: { name: "box", up: true, docker: { n: 3 } } });
const missing = texts(draw());
for (const text of ["null%", "undefined%", "NaN%", "0M", "↓0", "↑0"]) assert.ok(!missing.includes(text), text);
assert.deepEqual(missing.filter((text, i) => missing[i - 1] === "shippingbox"), ["2", "3"]);
listed[1].description = "@sys " + JSON.stringify({ at: epoch, agents: [null, { workspaceId: 1 }],
  docker: { n: 1, top: [null, [], ["bad", 1, null], ["valid", 1, 16]] } });
const partial = texts(draw());
assert.ok(partial.includes("valid") && !partial.includes("bad"));
listed[1].description = original;

sent.length = 0;
withText(drawn, "beta", "onDoubleTap")[0].on.onTap({});
assert.deepEqual(plain(sent.pop()), ["workspace.select", { workspace_id: "b" }]);
withText(drawn, "WAIT", "onTap").at(-1).on.onTap();
assert.deepEqual(plain(sent.pop()), ["surface.focus", { surface_id: "pane", workspace_id: "a" }]);
withText(drawn, "beta", "onDoubleTap")[0].on.onDoubleTap();
draw().find((n) => n.type === "TextField").on.onSubmit(" gamma ");
assert.deepEqual(plain(sent.pop()), ["workspace.action", { action: "rename", workspace_id: "b", title: "gamma" }]);
drawn = draw();
assert.ok(texts(drawn).includes("gamma") && !texts(drawn).includes("beta"), "変更した名前を先に描画していない");
drawn.find((n) => n.type === "Button" && n.texts.includes("Rename Group")).on.onTap();
draw().find((n) => n.type === "TextField").on.onSubmit("team");
assert.deepEqual(plain(sent.pop()), ["workspace.group.rename", { group_id: "g", name: "team" }]);

// ドラッグでの並べ替え。index は、ドラッグした行を除いた一覧（グループの見出しを含む）での位置
epoch += OVERRIDE_WAIT;
listed = [{ id: "a" }, { id: "anchor", group: "g" }, { id: "m1", group: "g" }, { id: "m2", group: "g" }, { id: "b" }, { id: "c" }];
const drag = (moved, index, extra) => {
  sent.length = 0;
  draw().find((n) => n.type === "Reorderable").on.onMove(moved, index, extra);
  epoch += OVERRIDE_WAIT;    // 先に描画した並びを、次の操作に持ち越さない
  return plain(sent).map(([verb, p]) => [verb, p.workspace_ids ? JSON.parse(p.workspace_ids).join() : p]);
};
// 一覧: a, [g], m1, m2, b, c
assert.deepEqual(drag("a", 5), [["workspace.reorder", { workspace_id: "a", index: 5 }]], "最後へ移動できない");
assert.deepEqual(drag("c", 0), [["workspace.reorder", { workspace_id: "c", index: 0 }]], "先頭へ移動できない");
assert.deepEqual(drag("b", 3), [["workspace.group.add", { group_id: "g", workspace_id: "b" }], ["workspace.reorder", { workspace_id: "b", index: 3 }]],
  "グループの中へ移動できない");
assert.deepEqual(drag("m1", 3, { side: "below" }),
  [["workspace.group.remove", { workspace_id: "m1" }], ["workspace.reorder", { workspace_id: "m1", index: 3 }]], "グループの外へ移動できない");
assert.deepEqual(drag("h:g", 3, { block: true }), [["workspace.reorder_many", "a,b,c,anchor,m1,m2"]], "グループ全体を移動できない");
// 複数選択した行は、まとめて移動する
for (const title of ["a", "c"]) {
  const { handleRowClick } = vm.runInContext("({handleRowClick})", ctx);
  handleRowClick(listed.find((x) => x.id === title), { cmd: true });
}
assert.deepEqual(drag("a", 4, { side: "below" }), [["workspace.reorder_many", "anchor,m1,m2,b,a,c"]], "選択した行をまとめて移動できない");

// 最終更新の時刻が無い Codex も、実行中のまま更新が止まったら稼働計から外す
const silent = { kind: "codex", status: "working", surfaceId: "silent", lastActivityAt: null };
const quiet = { id: "quiet", agents: [silent] };
listed = [quiet];
epoch += 1;
assert.equal(fleet().run, 1);
epoch += 600;
assert.equal(fleet().run, 1);
epoch += 1;
assert.equal(fleet().run, 0);
silent.status = "idle";
epoch += 1;
assert.equal(fleet().cap, 1);
silent.status = "working";
epoch += 1;
assert.equal(fleet().run, 1);
silent.sinceEpoch = epoch - 601;
assert.equal(fleet().run, 0);
silent.lastActivityAt = epoch;
assert.equal(fleet().run, 1);

// 同じ作業ツリー同士を優先し、単独のチェックアウトでも各表のテストは実行する。
function shared(name) {
  const path = require("node:path");
  const file = name + "-cases.json";
  const copy = JSON.parse(fs.readFileSync(path.join(__dirname, file), "utf8"));
  const suffix = path.basename(path.dirname(__dirname)).match(/-wt-.+$/)?.[0] ?? "";
  for (const tag of [suffix, ""]) {
    const source = path.resolve(__dirname, "../../agent-notifier" + tag, "hooks/test", file);
    if (!fs.existsSync(source)) continue;
    assert.deepEqual(copy, JSON.parse(fs.readFileSync(source, "utf8")), file);
    break;
  }
  return copy;
}

const cases = require("./fleet-cases.json");
const { spanText, LOCAL_COLOR, REMOTE_COLOR, farLoad } = vm.runInContext("({spanText, LOCAL_COLOR, REMOTE_COLOR, farLoad})", ctx);
assert.deepEqual({ here: LOCAL_COLOR, far: REMOTE_COLOR }, cases.colors);
for (const row of shared("duration")) assert.equal(spanText(row.seconds), row.streak);
const local = { id, agents: [] };
listed = [local, anchor];
function publish(values) {
  anchor.description = "@sys " + JSON.stringify({ at: epoch, ...values });
}
const sessions = shared("session-state");
for (const row of sessions.names) {
  publish({ agents: [{ workspaceId: id, phase: row.board }] });
  assert.equal(lead(local)?.status ?? null, row.sidebar);
}
const phases = JSON.parse(require("node:child_process").execFileSync(process.execPath,
  ["scripts/session-state.mjs"], { input: JSON.stringify(sessions.cases), encoding: "utf8" }));
assert.equal(phases.length, sessions.cases.length);
const sidebar = new Map(sessions.names.map(row => [row.state, row.sidebar]));
for (const [i, row] of sessions.cases.entries()) {
  publish({ agents: [{ workspaceId: id, phase: phases[i] }] });
  assert.equal(lead(local)?.status ?? null, sidebar.get(row.state), row.name);
  assert.equal(fleet().run, Number(row.state === "working"), row.name);
}
console.log(`サイドバーのセッション状態: ${sessions.cases.length} 件`);
for (const row of cases.codex) {
  const lastActivityAt = epoch - row.idleSeconds;
  local.agents = [{ kind: "codex", status: row.native ?? "working", lastActivityAt, surfaceId: "S" }];
  publish({});
  assert.equal(lead(local)?.status ?? null, row.native);
  publish({ agents: [{ agent: "codex", workspaceId: id, surfaceId: "s", phase: row.board, lastActivityAt }] });
  assert.equal(lead(local)?.status, row.sidebar);
  assert.equal(fleet().cap, 1);
}
// ペインを特定できないボードの 1 件で、別の Codex の返事待ちを消さない
{
  const idle = { agent: "codex", workspaceId: id, surfaceId: null, phase: "idle" };
  const waiting = { kind: "codex", surfaceId: "B", status: "needs_input" };
  local.agents = [{ kind: "codex", surfaceId: "A", status: "idle" }, waiting];
  publish({ agents: [idle] });
  assert.deepEqual([lead(local)?.status, lead(local)?.surfaceId, fleet().cap], ["needs_input", "B", 2]);

  // ID が一致するペインを除いて双方に 1 件ずつ残れば、ボードの判定を使う
  publish({ agents: [idle, { ...idle, surfaceId: "a", phase: "busy" }] });
  assert.deepEqual([lead(local)?.status, fleet().run, fleet().cap], ["working", 1, 2]);

  // cmux 側の ID が無い場合も、別のペインを一緒に差し替えない
  local.agents = [{ ...waiting, surfaceId: null }, { kind: "codex", surfaceId: "A", status: "working" }];
  publish({ agents: [{ ...idle, surfaceId: "a" }] });
  assert.deepEqual([lead(local)?.status, fleet().run, fleet().cap], ["needs_input", 0, 2]);
  local.agents = [{ ...waiting, surfaceId: null }, { kind: "codex", surfaceId: null, status: "working" }];
  assert.deepEqual([lead(local)?.status, fleet().run, fleet().cap], ["needs_input", 1, 2]);
}
local.agents = [{ kind: "claude", status: "idle" }];
for (const row of cases.local) {
  publish({ collectedAt: { agents: epoch - row.age }, agents: [{ workspaceId: id, phase: "waiting" }] });
  assert.equal(lead(local).status, row.keep ? "needs_input" : "idle");
}
const away = { ...local, remote: { target: "box", connected: true } };
listed = [away, anchor];
for (const row of cases.remote) {
  publish({ remote: { name: "box", up: true, at: epoch - row.age, agents: [
    { workspaceId: id.toLowerCase(), phase: "busy" }, { workspaceId: null, phase: "idle" },
  ] } });
  assert.equal(lead(away)?.status ?? null, row.keep ? "working" : null);
  assert.deepEqual([farLoad().run, farLoad().cap], row.keep ? [1, 2] : [0, 0]);
}
// 接続先のボードが A だけを把握していても、cmux が検出した B の Codex を数える
{
  const remote = { target: "box", connected: true };
  const running = { kind: "codex", status: "working" };
  const a = { id: "A", remote, agents: [{ ...running, surfaceId: "one" }] };
  const b = { id: "B", remote, agents: [{ ...running, surfaceId: "two" }] };
  listed = [a, b, anchor];
  const idle = { agent: "codex", workspaceId: "a", surfaceId: null, phase: "idle" };
  publish({ remote: { name: "box", up: true, agents: [idle] } });
  assert.deepEqual([lead(a)?.status, lead(b)?.status, farLoad().run, farLoad().cap], ["idle", "working", 1, 2]);

  // 行に対応しないセッションも 1 回だけ数える
  publish({ remote: { name: "box", up: true, agents: [idle, { ...idle, workspaceId: null, phase: "busy" }] } });
  assert.deepEqual([farLoad().run, farLoad().cap], [2, 3]);
}
