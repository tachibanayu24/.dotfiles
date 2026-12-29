// claude/hooks/command-guard.mjs のテスト。フックとして起動し、コマンドを拒否するかどうかを確認する
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const HOOK = fileURLToPath(new URL("../claude/hooks/command-guard.mjs", import.meta.url));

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

// Git の本体の作業ツリーと linked worktree を一時ディレクトリに作る
const ROOT = mkdtempSync(join(tmpdir(), "command-guard-"));
const MAIN = join(ROOT, "main");
const WORKTREE = join(ROOT, "wt");
mkdirSync(join(MAIN, ".git"), { recursive: true });
mkdirSync(join(MAIN, "sub"));
mkdirSync(WORKTREE);
writeFileSync(join(WORKTREE, ".git"), `gitdir: ${MAIN}/.git/worktrees/wt\n`);
process.on("exit", () => rmSync(ROOT, { recursive: true, force: true }));

// [コマンド, 作業ディレクトリ]
const DENY_IN = [
  ["git reset --hard", MAIN],
  ["git reset --hard origin/main", join(MAIN, "sub")],
  ["git clean -fd", MAIN],
  ["git clean -xdf", MAIN],
  ["git checkout -- src/a.ts", MAIN],
  ["git checkout .", MAIN],
  ["git checkout -f main", MAIN],
  ["git restore .", MAIN],
  ["git restore --staged --worktree a", MAIN],
  ["git stash drop", MAIN],
  ["git stash clear", WORKTREE],
  [`git -C ${MAIN} reset --hard`, WORKTREE],
  [`cd ${MAIN} && git reset --hard`, WORKTREE],
  ["cd ../main && git clean -f", WORKTREE],
  ['cd "$DIR" && git reset --hard', WORKTREE],
  ["ssh host 'cd repo && git reset --hard'", WORKTREE],
  ["git -c core.x=1 reset --hard HEAD~1", MAIN],
  ["(cd /private/tmp && pwd); git reset --hard", MAIN],
  ['echo "$(cd /private/tmp && pwd)"; git reset --hard', MAIN],
  ["ssh host 'cd /srv/app && git reset --hard'", WORKTREE],
  [`ssh host 'git -C ${WORKTREE} reset --hard'`, WORKTREE],
  ["git clean -fd -enode_modules", MAIN],
  ["git clean -f -e n", MAIN],
  ["rsync -a --delete --exclude -node src/ dst/", MAIN],
  ["rsync -a --delete -e 'ssh -n' src/ host:dst/", MAIN],
  ["docker compose -f compose.yaml -f /private/tmp/override.yml down -v", MAIN],
  ["docker exec db dropdb demo", MAIN],
  ["docker compose exec db dropdb -U postgres demo", MAIN],
  ["echo 'DROP DATABASE demo' | psql", MAIN],
  ["echo 'drop database demo' | docker exec -i db psql -U postgres", MAIN],
  ["cmux --json close-window --window window:1", MAIN],
  ["cmux --id-format both close-workspace --workspace 1 && cmux close-workspace --workspace 2", MAIN],
  ["git -C ~/main reset --hard", WORKTREE],
  ["cd ~/main && git reset --hard", WORKTREE],
  ["cd /nonexistent-dir; git reset --hard", MAIN],
  [`git --git-dir=${MAIN}/.git --work-tree=${MAIN} reset --hard`, WORKTREE],
  [`GIT_WORK_TREE=${MAIN} git reset --hard`, WORKTREE],
  ["psql <<< 'DROP DATABASE demo'", MAIN],
  ["echo 'DROP DATABASE demo' | sudo -u postgres psql", MAIN],
  ["git clean -fenode_modules", MAIN],
  ["COMPOSE_PROJECT_NAME=shared docker compose down -v", WORKTREE],
  ["COMPOSE_FILE=/x/compose.yml docker compose down -v", WORKTREE],
  ["false && cd /private/tmp; git reset --hard", MAIN],
  [`env -C ${MAIN} git clean -fd`, WORKTREE],
  [`docker compose -f${MAIN}/compose.yaml down -v`, WORKTREE],
  ["docker compose -pshared down -v", WORKTREE],
  ["echo 'DROP DATABASE demo' |\npsql", MAIN],
  ["docker compose down -v", MAIN],
  ["docker compose down --volumes --remove-orphans", MAIN],
  ["docker-compose down -v", MAIN],
  [`docker compose -f ${MAIN}/compose.yml down -v`, WORKTREE],
  [`docker compose --project-directory=${MAIN} down -v`, WORKTREE],
  ["docker compose -p demo down -v", WORKTREE],
  ["docker volume prune -f", WORKTREE],
  ["docker system prune -af --volumes", WORKTREE],
  ["docker system prune", WORKTREE],
  ["docker volume rm $(docker volume ls -q)", WORKTREE],
  ["cmux close-window --window window:1", MAIN],
  ["cmux workspace-group delete workspace_group:1 --close-workspaces", MAIN],
  ["cmux close-workspace --workspace workspace:1; cmux close-workspace --workspace workspace:2", MAIN],
  ["for w in 1 2 3; do cmux close-workspace --workspace workspace:$w; done", MAIN],
  ["cmux tree | grep -o 'workspace:[0-9]*' | xargs -n1 cmux close-workspace --workspace", MAIN],
  ["tmux kill-server", MAIN],
  ["dropdb demo", MAIN],
  ["dropdb -h localhost -p 54329 demo", MAIN],
  ['psql -c "DROP DATABASE demo"', MAIN],
  ["docker exec db psql -U postgres -c 'drop database if exists demo'", MAIN],
  ["sudo shutdown -r now", MAIN],
  ["sudo reboot", MAIN],
  ["launchctl bootout gui/501/com.example.agent", MAIN],
  ["osascript -e 'tell application \"cmux\" to quit'", MAIN],
  ["osascript -e 'tell application \"System Events\" to restart'", MAIN],
  ["rsync -a --delete src/ dst/", MAIN],
  ["rsync -a --delete-after src/ host:dst/", MAIN],
  ["RSYNC_DELETE_CHECKED=0 rsync -a --delete src/ dst/", MAIN],
];

const PASS_IN = [
  ["git reset --hard", WORKTREE],
  ["git clean -fd", WORKTREE],
  ["git checkout -- src/a.ts", WORKTREE],
  ["git restore .", WORKTREE],
  ["git stash drop", WORKTREE],
  [`git -C ${WORKTREE} reset --hard`, MAIN],
  [`cd ${WORKTREE} && git reset --hard origin/main`, MAIN],
  ["cd ../wt && git clean -f", MAIN],
  ["git reset --soft HEAD~1", MAIN],
  [`(cd ${MAIN} && ls); git reset --hard`, WORKTREE],
  ["git clean -n -e x", MAIN],
  ["rsync -an --delete --exclude node_modules src/ dst/", MAIN],
  ["echo 'select 1' | psql", MAIN],
  ["echo 'DROP DATABASE demo' > note.txt", MAIN],
  ["echo 'DROP DATABASE demo' > note.txt; psql -c 'select 1'", MAIN],
  ["git clean -nfe x", MAIN],
  [`env -C ${WORKTREE} git clean -fd`, MAIN],
  [`cd ${WORKTREE} && git status && git reset --hard`, MAIN],
  ["cd ~/wt && git reset --hard", MAIN],
  ["psql <<< 'select 1'", MAIN],
  ["git reset HEAD a.ts", MAIN],
  ["git clean -n", MAIN],
  ["git clean -fdn", MAIN],
  ["git checkout main", MAIN],
  ["git checkout -b feature", MAIN],
  ["git restore --staged a.ts", MAIN],
  ["git stash", MAIN],
  ["git stash pop", MAIN],
  ["git status --short", MAIN],
  ['git commit -m "git reset --hard を拒否する"', MAIN],
  ["git reset --hard", "/private/tmp"],
  ["docker compose down", MAIN],
  ["docker compose down -v", WORKTREE],
  ["docker compose down -v", "/private/tmp"],
  ["docker compose up -d", MAIN],
  ["docker compose logs -f db", MAIN],
  ["docker volume rm demo_pgdata", MAIN],
  ["docker volume ls", MAIN],
  ["docker ps -a", MAIN],
  ["cmux close-workspace --workspace workspace:1", MAIN],
  ["cmux close-surface --surface surface:1", MAIN],
  ["cmux tree --all", MAIN],
  ["psql -c 'select 1'", MAIN],
  ["psql -c 'drop table if exists tmp_x'", MAIN],
  ["createdb demo_test", MAIN],
  ['echo "DROP DATABASE x"', MAIN],
  ["grep -rn 'drop database' docs", MAIN],
  ["launchctl list", MAIN],
  ["launchctl print gui/501", MAIN],
  ["osascript -e 'display notification \"done\"'", MAIN],
  ["rsync -a src/ dst/", MAIN],
  ["rsync -an --delete src/ dst/", MAIN],
  ["rsync -a --delete --dry-run --itemize-changes src/ dst/", MAIN],
  ["RSYNC_DELETE_CHECKED=1 rsync -a --delete src/ dst/", MAIN],
  ["env RSYNC_DELETE_CHECKED=1 rsync -a --delete src/ dst/", MAIN],
  ["rsync -a --exclude 'x' src/ dst/", MAIN],
];

// ~ が一時ディレクトリを指すように、HOME を差し替える
const run = (input) => spawnSync(process.execPath, [HOOK], { input, encoding: "utf8", env: { ...process.env, HOME: ROOT } });
let failed = 0;
const check = (ok, name, r) => {
  if (ok) return;
  failed += 1;
  console.error(`NG ${name}\n   exit=${r.status} out=${r.stdout} err=${r.stderr}`);
};

const cases = [
  ...DENY.map((command) => [command, "/private/tmp", true]),
  ...PASS.map((command) => [command, "/private/tmp", false]),
  ...DENY_IN.map((c) => [...c, true]),
  ...PASS_IN.map((c) => [...c, false]),
];
for (const [command, cwd, denied] of cases) {
  const r = run(JSON.stringify({ tool_name: "Bash", cwd, tool_input: { command } }));
  const out = r.stdout ? JSON.parse(r.stdout).hookSpecificOutput : null;
  const ok = denied ? out?.permissionDecision === "deny" && out.permissionDecisionReason.includes("実行していません") : r.stdout === "";
  check(r.status === 0 && ok, `${denied ? "拒否するはず" : "許可するはず"}: ${JSON.stringify(command)} (${cwd.replace(ROOT, "")})`, r);
}
// 作業ディレクトリが分からなければ、本体の作業ツリーとして扱う
{
  const r = run(JSON.stringify({ tool_input: { command: "git reset --hard" } }));
  check(r.stdout.includes('"deny"'), "cwd が無い入力", r);
}
// 入力を読めないときは何もせず、本体の確認に任せる
for (const input of ["", "not json", "{}"]) {
  const r = run(input);
  check(r.status === 0 && r.stdout === "", `不正な入力: ${JSON.stringify(input)}`, r);
}

if (failed) {
  console.error(`危険なコマンドのガード: ${failed} 件のテストに失敗しました`);
  process.exit(1);
}
console.log(`危険なコマンドのガード: ${cases.length + 4} 件のテストに成功しました`);
