// cmux が渡すワークスペースと時計を固定し、サイドバーの集計と移動先を確かめる。
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");

const id = "ABCDEF01-1234-4567-8901-ABCDEF123456";
const w = { id, agents: [{ kind: "claude", status: "idle" }, { kind: "codex", status: "working" }] };
const anchor = { id: "anchor" };
let epoch = 100;
let focused;
const ctx = vm.createContext({
  data: { workspaces: () => [w, anchor], clock: () => ({ epoch }) },
  computed: (read) => read, signal: (v) => [() => v, () => {}], sidebar: () => {},
  cmux: (verb, params) => { focused = [verb, params.surface_id, params.workspace_id]; },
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
// 終了を伝えないまま止まった Codex は「実行中」のまま残る。長く動きの無いものは数えない
epoch = 2000;
w.agents.push({ kind: "codex", status: "working", lastActivityAt: 1000 }, { kind: "codex", status: "working", lastActivityAt: 1900 });
note(undefined);
assert.equal(fleet().run, 2);
assert.equal(fleet().cap, 3);
note([{ workspaceId: id, phase: "idle" }]);
anchor.description = anchor.description.replace('"at":80', '"at":1999');
assert.equal(fleet().run, 2);
assert.equal(fleet().cap, 3);
// ワークスペースの負荷。ID は大小文字をそろえて引き、しきい値で色を変える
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
// 番号の無い行に敷く絵文字。同じ ID にはいつも同じ絵文字で、行どうしでは重ならない
const { pickMascots, MASCOTS } = vm.runInContext("({pickMascots, MASCOTS})", ctx);
const many = Array.from({ length: MASCOTS.length }, (_, i) => "ws-" + i);
const picked = pickMascots(many);
assert.equal(new Set(picked.values()).size, MASCOTS.length);
assert.equal(pickMascots(["ws-3"]).get("ws-3"), pickMascots(["ws-3"]).get("ws-3"));
assert.ok(MASCOTS.includes(pickMascots([id]).get(id)));
// Docker の節。メモリは VM の割り当てに対する割合にする
const { dockerPct } = vm.runInContext("({dockerPct})", ctx);
assert.equal(dockerPct({ mem: 2419, cap: 7837 }), 31);
assert.equal(dockerPct({ n: 0 }), null);
assert.equal(sizeText(2419), "2.4G");
assert.equal(sizeText(179), "179M");
// エージェント自身が開いているポートは、行に出さない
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
