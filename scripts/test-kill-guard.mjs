// claude/hooks/kill-guard.mjs のテスト。フックとして起動し、コマンドを拒否するかどうかを確認する
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const HOOK = fileURLToPath(new URL("../claude/hooks/kill-guard.mjs", import.meta.url));

const DENY = [
  'pkill -f "server.py" -u $USER -n',
  "pkill node",
  "killall Dock",
  "/usr/bin/pkill -f x",
  "\\pkill -f x",
  "command pkill -f x",
  "sudo -u someone pkill -f x",
  "env A=1 killall x",
  "ls; pkill -f x 2>/dev/null; rm -rf /private/tmp/x",
  "cd a && if true; then pkill x; fi",
  'echo "$(pkill x)"',
  "nohup pkill x &",
  "timeout 5 killall x",
  "lsof -tiTCP:18877 -sTCP:LISTEN | xargs -r kill",
  "pgrep -f x | xargs kill -9",
  "ps aux | grep x | awk '{print $2}' | xargs -n1 kill",
  "kill $(pgrep -f server.py)",
  "kill -9 `lsof -ti:3000`",
  'kill -TERM "$(cat /private/tmp/x.pid)"',
  "kill -9 -1",
  "kill -s TERM 0",
  "kill -- -1234",
  "kill -TERM -1234",
  "bash -c 'pkill -f x'",
  "zsh -lic 'cd a && killall x'",
  "ssh host 'pkill -f x'",
  'ssh host "zsh -lic \'pkill -f x\'" </dev/null',
  "eval 'pkill x'",
  "cat <<'EOF' > /private/tmp/a\nhello\nEOF\npkill x",
  "sudo bash -c 'pkill x'",
  "pgrep foo | xargs -I{} sh -c 'kill {}'",
  "ssh host pkill -f x",
  "ssh -p 22 -o BatchMode=yes user@host pkill -f x",
  "cat <<< foo\npkill x",
  "2>/dev/null pkill x",
  "> /private/tmp/log pkill x",
  "kill 00",
  "bash -c pkill",
  "kill -TERM -1234>/dev/null",
  "pkill</dev/null node",
  "pkill x 2>&1",
  "trap 'kill 0' EXIT",
  "trap 'pkill -f server.py' EXIT",
  "xargs -n 1 kill",
  "sudo -n pkill x",
  "kill -- -$PGID",
  'kill -TERM -"$pid"',
  "pgrep node | xargs -rn 1 kill",
  "kill 0&>/dev/null",
  // 解釈できないコマンドでも、pkill と killall の文字があれば拒否する
  "pkill -f 'x",
];

const PASS = [
  "kill 1234",
  "kill -9 1234 5678",
  "kill -TERM 1234",
  "kill -s TERM 1234",
  "kill -0 1234",
  "kill %1",
  'kill "$PID"',
  "kill -l",
  "pgrep -fl server.py",
  "ps -o pid=,command= -p 1234",
  "lsof -tiTCP:3000 -sTCP:LISTEN",
  "grep -rn pkill docs",
  'echo "pkill は使わない"',
  'git commit -m "pkill と killall を拒否する"',
  "gh issue comment 1 --body 'killall を使わない'",
  "cat <<'EOF' > /private/tmp/a\npkill -f x\nkillall y\nEOF",
  "ssh host 'pgrep -fl x' </dev/null",
  "xargs -n1 echo done",
  "man pkill",
  "sudo -n grep pkill README.md",
  "kill 1234 2>/dev/null",
  "kill 1234>/dev/null",
  "trap 'kill 1234' EXIT",
  "trap - EXIT",
  'echo ">" pkill',
  "command -v pkill",
  "sudo grep pkill README.md",
  "ssh host grep -rn pkill docs </dev/null",
  "ssh -p 22 host 'ps -o pid=,command= -p 1234'",
  "bash scripts/test.sh",
  "xargs -n1 echo kill",
  "cat <<< foo\nls",
  "which killall",
  "echo 'unterminated",
];

const run = (input) => spawnSync(process.execPath, [HOOK], { input, encoding: "utf8" });
let failed = 0;
const check = (ok, name, r) => {
  if (ok) return;
  failed += 1;
  console.error(`NG ${name}\n   exit=${r.status} out=${r.stdout} err=${r.stderr}`);
};

for (const [commands, denied] of [[DENY, true], [PASS, false]]) {
  for (const command of commands) {
    const r = run(JSON.stringify({ tool_name: "Bash", cwd: "/private/tmp", tool_input: { command } }));
    const out = r.stdout ? JSON.parse(r.stdout).hookSpecificOutput : null;
    const ok = denied ? out?.permissionDecision === "deny" && out.permissionDecisionReason.includes("実行していません") : r.stdout === "";
    check(r.status === 0 && ok, `${denied ? "拒否するはず" : "許可するはず"}: ${JSON.stringify(command)}`, r);
  }
}
// 入力を読めないときは何もせず、本体の確認に任せる
for (const input of ["", "not json", "{}"]) {
  const r = run(input);
  check(r.status === 0 && r.stdout === "", `不正な入力: ${JSON.stringify(input)}`, r);
}

if (failed) {
  console.error(`プロセスの停止のガード: ${failed} 件のテストに失敗しました`);
  process.exit(1);
}
console.log(`プロセスの停止のガード: ${DENY.length + PASS.length + 3} 件のテストに成功しました`);
