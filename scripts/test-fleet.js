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
const ctx = vm.createContext({
  data: { workspaces: () => listed, groups: () => [], clock: () => ({ epoch }) },
  computed: (read) => read, signal: (v) => [() => v, () => {}], sidebar: () => {},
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
const { remoteOf, branchOf, dirtyOf, offTrunk, runText } = vm.runInContext("({remoteOf, branchOf, dirtyOf, offTrunk, runText})", ctx);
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
assert.equal(runText({ run: 1, all: 3 }), "1/3");
assert.equal(runText(undefined), "--");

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
// ドラッグの直後。描画中の並びが本体と異なるあいだは、何秒経過しても移動しない
setOrderOverride(["r9", ...plainRows.slice(0, 9).map((x) => x.id), "m-home"]);
for (epoch = 3020; epoch < 3030; epoch += 1) keepHome();
assert.equal(moves().length, 1);
// 本体の並びが一致したら、移動先が確定するのを待ってから移動する
listed = [plainRows[9], ...plainRows.slice(0, 9), center];
for (epoch = 3030; epoch < 3034; epoch += 1) keepHome();
assert.deepEqual(moves()[1], ["r9", ...plainRows.slice(0, 8).map((x) => x.id), "m-home", "r8"]);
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
const { closeWorkspace, CLOSE_WAIT } = vm.runInContext("({closeWorkspace, CLOSE_WAIT})", ctx);
const shown = () => plain(visibleWorkspaces().map((x) => x.id));
listed = [{ id: "k1", pinned: true }, { id: "k2" }];
closeWorkspace("k1");
assert.deepEqual(plain(sent.at(-1)), ["workspace.close", { workspace_id: "k1" }]);
assert.deepEqual(shown(), ["k2"]);
epoch += CLOSE_WAIT - 1;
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
