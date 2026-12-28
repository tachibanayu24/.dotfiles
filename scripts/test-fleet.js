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
  if (agents) epoch = 101;
  assert.equal(fleet().run, 1);
  assert.equal(fleet().cap, 2);
}
// 終了を通知しないまま停止した Codex は「実行中」のまま残る。長く更新の無いエージェントは数えない
epoch = 2000;
w.agents.push({ kind: "codex", status: "working", lastActivityAt: 1000 }, { kind: "codex", status: "working", lastActivityAt: 1900 });
note(undefined);
assert.equal(fleet().run, 2);
assert.equal(fleet().cap, 3);
note([{ workspaceId: id, phase: "idle" }]);
anchor.description = anchor.description.replace('"at":80', '"at":1999');
assert.equal(fleet().run, 2);
assert.equal(fleet().cap, 3);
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

// COMMAND CENTER の位置。cmux が番号を割り当てない位置（9 行目以降で、最後ではない行）に配置する
const { homePlace } = vm.runInContext("({homePlace})", ctx);
const plain = (v) => JSON.parse(JSON.stringify(v)); // vm の中で作られた値を、vm の外の値に変換して比較する
const ws10 = Array.from({ length: 10 }, (_, i) => ({ id: "w" + i, group: i >= 7 ? "g" : null }));
const rows10 = ws10.map((x) => ({ kind: "ws", wsId: x.id, groupId: x.group }));
const home = { id: "home", group: null };
// 最後の行の直前へ、最後の行と同じグループに入れて配置する
assert.deepEqual(plain(homePlace([home, ...ws10], home, rows10)),
  { group: "g", order: [...ws10.slice(0, 9).map((x) => x.id), "home", "w9"] });
// 既にその位置にあれば、移動しない
const placed = { id: "home", group: "g" };
assert.equal(homePlace([...ws10.slice(0, 9), placed, ws10[9]], placed, rows10), null);
// 行が 9 に満たないあいだは、グループの外の最後
const ws3 = ws10.slice(0, 3);
assert.deepEqual(plain(homePlace([placed, ...ws3], placed, rows10.slice(0, 3))), { group: null, order: ["w0", "w1", "w2", "home"] });
assert.equal(homePlace([...ws3, home], home, rows10.slice(0, 3)), null);
// ピン留めされていれば移動しない。無ければ何もしない
assert.equal(homePlace([home, ...ws10], { ...home, pinned: true }, rows10), null);
assert.equal(homePlace(ws10, null, rows10), null);

// 並びの監視。移動先が確定してから 1 回だけ移動し、ドラッグの直後（並びを先に描画しているあいだ）は移動しない
const { keepHome, homeWorkspace, setOrderOverride } = vm.runInContext("({keepHome, homeWorkspace, setOrderOverride})", ctx);
const center = { id: "m-home", title: "COMMAND CENTER" };
const plainRows = Array.from({ length: 10 }, (_, i) => ({ id: "r" + i }));
listed = [center, ...plainRows];
const moves = () => sent.filter(([verb]) => verb === "workspace.reorder_many").map(([, p]) => JSON.parse(p.workspace_ids));
sent.length = 0;
epoch = 3000; keepHome();
epoch = 3001; keepHome();
assert.equal(moves().length, 0); // 移動先がまだ確定していない
epoch = 3002; keepHome();
assert.deepEqual(moves(), [[...plainRows.slice(0, 9).map((x) => x.id), "m-home", "r9"]]);
epoch = 3003; keepHome();
assert.equal(moves().length, 1); // 本体の反映を待つあいだは、指示を重ねて送らない
listed = [...plainRows.slice(0, 9), center, plainRows[9]];
epoch = 3010; keepHome();
assert.equal(moves().length, 1); // 既にその位置にあれば移動しない
// ドラッグの直後。描画中の並びが本体と異なるあいだは移動しない
epoch = 3020;
setOrderOverride(["r9", ...plainRows.slice(0, 9).map((x) => x.id), "m-home"]);
for (; epoch < 3023; epoch += 1) keepHome();
assert.equal(moves().length, 1);
// 本体の並びが一致したら、移動先が確定するのを待ってから移動する
listed = [plainRows[9], ...plainRows.slice(0, 9), center];
for (epoch = 3030; epoch < 3034; epoch += 1) keepHome();
assert.deepEqual(moves()[1], ["r9", ...plainRows.slice(0, 8).map((x) => x.id), "m-home", "r8"]);
// 本体に反映されなければ、同じ指示の再送は回数を限る。並びが変われば、もう一度移動する
for (epoch = 3040; epoch < 3140; epoch += 1) keepHome();
assert.equal(moves().length, 4, "反映されない移動を再送し続けた");
listed = [{ id: "r10" }, ...listed];
for (; epoch < 3143; epoch += 1) keepHome();
assert.equal(moves().length, 5, "並びが変わったのに、移動し直していない");
// 同じタイトルのワークスペースが 2 つあっても、並びによらず同じものを対象にする
const twin = { id: "a-home", title: "COMMAND CENTER" };
listed = [center, twin];
assert.equal(homeWorkspace().id, "a-home");
listed = [twin, center];
assert.equal(homeWorkspace().id, "a-home");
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
listed = [
  { id: "home", title: "COMMAND CENTER" },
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
  listed[2].description = "@sys " + JSON.stringify({ at: epoch, name: "here", bat: { pct: 50, ac: true }, cpu: { pct: 95 }, mem: { pct: 75 },
    net: { down: 2e6, up: 3e3 }, github: { rev: 1, pr: 2, failed: 1, iss: 0 }, load: { a: [240, 9000] }, remote, docker });
};
machine({ name: "box", up: true, disk: { pct: 10 }, agents: { run: 1, all: 3 }, docker: { n: 2 }, net: { down: 1, up: 2 } },
  { n: 3, cpu: 12, mem: 2148, cap: 8192, disk: [35687, 23864], top: [["app", 2, 2048], ["lonely", 1, 100]], more: 4 });
let drawn = draw();
for (const text of ["COMMAND CENTER", "alpha", "WAIT", "feat/y", "#7", ":3000+", "240%", "8.8G", "WORK", "member one", "member two", "lost", "beta",
  "here", "50%+", "DOCKER", "3 containers", "app", "×2", "+4 more", "Close", "Rename Group"]) {
  assert.ok(texts(drawn).includes(text), "描画されていない: " + text);
}
assert.ok(!texts(drawn).includes("OFFLINE"));
// 接続先があるときは、稼働計をマシンごとに 1 つずつ並べる。接続先の分は、接続先から収集した数（実行中 1、全体 3）を表示する。
// 手元の分には、接続先に接続したワークスペースのエージェントを含めない
// 接続先の Claude Code は収集した数を使い、それ以外のエージェント（Codex など）は、接続したワークスペースの分を加える。
// 設定した接続先とは別のマシンに接続したワークスペースは、手元の分に数える。全体の数は、2 つの稼働計の合計と一致する
const dials = (nodes) => texts(nodes).filter((text) => /^\/\d+$/.test(text));
const localOnly = listed.filter((one) => one.remote?.target !== "box").flatMap((one) => one.agents ?? []).length;
assert.deepEqual(dials(drawn), ["/" + localOnly, "/4"], "稼働計がマシンごとに分かれていない");
assert.equal(fleet().cap, localOnly + 4, "全体の数が、2 つの稼働計の合計と一致しない");
// マシンごとの稼働計は、目盛りの上限を全体の数にする（実行中が 1、全体が 2 なら、針は中央を指す）
const { dialOf, angleOf } = vm.runInContext("({dialOf, angleOf})", ctx);
assert.equal(angleOf(dialOf(1, 2).run, dialOf(1, 2).max), 0);
assert.equal(dialOf(0, 0).max, 1);
// 接続先から数を収集できていないあいだは、接続したワークスペースのエージェントを数える
machine({ name: "box", up: true, disk: { pct: 10 } }, undefined);
assert.deepEqual(dials(draw()), ["/" + localOnly, "/2"]);
machine({ name: "box", up: true, disk: { pct: 10 }, agents: { run: 1, all: 3 }, docker: { n: 2 }, net: { down: 1, up: 2 } },
  { n: 3, cpu: 12, mem: 2148, cap: 8192, disk: [35687, 23864], top: [["app", 2, 2048], ["lonely", 1, 100]], more: 4 });
drawn = draw();
assert.ok(!texts(drawn).includes("12:00"), "稼働計を 2 つ並べるときは、時計を表示しない");
assert.ok(!texts(drawn).includes("1/3"), "接続先の実行中の数を、稼働計と見出しの両方に表示している");
machine(undefined, { n: 3, cpu: 12, mem: 2148, cap: 8192, top: [["app", 2, 2048], ["lonely", 1, 100]], more: 4 });
assert.deepEqual(dials(draw()), ["/" + fleet().cap], "接続先が無いのに、稼働計を 2 つ表示している");
assert.ok(texts(draw()).includes("12:00"));
// 接続先のコンテナは、手元のものとは別の区画に、マシンの名前を付けて表示する。接続先にコンテナが無ければ、区画を表示しない
machine({ name: "box", up: true, disk: { pct: 10 }, docker: { n: 1, cpu: 3, mem: 512, cap: 16384, top: [["voice", 1, 512]], more: 0 } },
  { n: 3, cpu: 12, mem: 2148, cap: 8192, top: [["app", 2, 2048]], more: 0 });
drawn = draw();
assert.equal(texts(drawn).filter((text) => text === "DOCKER").length, 2, "接続先のコンテナの区画が無い");
for (const text of ["app", "voice", "1 container", "3 containers", "512M"]) assert.ok(texts(drawn).includes(text), "描画されていない: " + text);
const named = texts(drawn).filter((text) => text === "box").length;
machine({ name: "box", up: true, disk: { pct: 10 }, docker: { n: 0 } }, { n: 3, cpu: 12, mem: 2148, cap: 8192, top: [["app", 2, 2048]], more: 0 });
drawn = draw();
assert.equal(texts(drawn).filter((text) => text === "DOCKER").length, 1);
assert.equal(named, texts(drawn).filter((text) => text === "box").length + 1, "コンテナの区画に、接続先の名前が無い");
machine({ name: "box", up: false });
drawn = draw();
assert.ok(texts(drawn).includes("OFFLINE"), "接続できないマシンを OFFLINE と表示していない");
assert.ok(!texts(drawn).includes("DOCKER"));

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
