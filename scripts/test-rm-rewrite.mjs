// claude/hooks/rm-rewrite.mjs のテスト。フックとして起動し、コマンドを拒否するかどうかを確認する
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const HOOK = fileURLToPath(new URL("../claude/hooks/rm-rewrite.mjs", import.meta.url));

const DENY = [
  "cd a && rm -f b/*",
  'D=a; cd "$D" && rm -f b/*',
  "(cd a && ls); rm -f a/b/*",
  "rm -f a/b/*; cd a",
  "cd a\nrm -rf 'my dir'/*",
  "cd a && rm -rf ./b/*/",
  "pushd a; rm b/*; popd",
  "cd a && if true; then rm -f b/*; fi",
  "cd a && X=1 command rm -f -- b/*",
  "cd a && \\rm -f b/*",
  'cd a && echo "$(rm -f b/*)"',
  "cd a && cat <<'EOF' > x\nhello\nEOF\nrm -f b/*",
  "cd /private/tmp/x; rm -f b/*",
  "cd /private/other && rm -f b/*",
  "cd /private/tmp-other && rm -f b/*",
  "cd /private/tmp/../other && rm -f b/*",
  "cd /private/tmp/x || exit 1; rm -f b/*",
  "cd /private/tmp/x && ls; rm -f b/*",
  "pushd /private/tmp/x && rm -f b/*",
  "cd /private/tmp/x && cd a && rm -f b/*",
  "cd /private/tmp/$X && rm -f b/*",
  "(cd /private/tmp/x) && rm -f b/*; rm -f b/*",
  "rm -f $S/*.png",
  'rm -rf "$S"/*',
  "rm -rf ${S}/",
  "rm -f $T/$f.output",
  "S=$(mktemp -d); rm -rf $S/*",
  "ls a && D=/private/tmp/x && rm -f $D/*.jpg",
  "ls a; D=/private/tmp/x; rm -f $D/*.jpg",
  "S=a && python3 job.py $S && D=/private/tmp/x && mkdir -p $D && rm -f $D/*.jpg && ls $D",
  // 代入した値が、rm の引数を展開するときのシェルに無いもの
  "D=/private/tmp/x rm -rf $D/*",
  "(D=/private/tmp/x); rm -rf $D/*",
  "D=/private/tmp/x & rm -rf $D/*",
  "D=/private/tmp/x && ls $D & rm -rf $D/*",
  "D=/private/tmp/x | cat; rm -rf $D/*",
  "echo $(D=/private/tmp/x); rm -rf $D/*",
  "D=/private/tmp/x; unset D; rm -rf $D/*",
  "D=/private/tmp/x; read D; rm -rf $D/*",
  "D=/private/tmp/x; for D in $L; do rm -rf $D/*; done",
  "D=/private/tmp/x; ls; D=; rm -rf $D/*",
  // 値が / を指すもの
  "D=/; rm -rf $D/*",
  "D=//; rm -rf $D/*",
  "D=/private/..; rm -rf $D/*",
  'L=(${(f)"$(git ls-files .)"}); echo $L',
  'cd a; L=(${(f)"$(git ls-files . | grep -v x)"})\necho $L > /private/tmp/l.txt',
  'echo "${(j:,:)L}"',
  "for f in ${(@f)X}; do echo $f; done",
];

const PASS = [
  "cd a && rm -f b/1.log",
  "cd a && rm -f *.log",
  "cd a && rm -f b/*.log",
  "cd a && rm -rf b",
  "cd a && rm -f /private/tmp/x/b/*",
  "rm -f a/b/*",
  "cd /private/tmp/x && rm -f b/*",
  "cd /private/tmp/x && ls && rm -f b/*",
  "cd '/private/tmp/my dir' &&\n  rm -rf b/*",
  "cd a && ls b/*",
  "cd a && git commit -m 'rm -f b/*'",
  "cd a && rm -f 'b/*'",
  "cd a # rm -f b/*",
  "cd a && cat <<'EOF' > x\nrm -f b/*\nEOF",
  "cd a && cat <<-EOF\n\trm -f b/*\n\tEOF",
  "echo cd; rm -f b/*",
  'rm -rf "${S:?}"/*',
  "S=/private/tmp/x; rm -f $S/*.png",
  "S=a && D=/private/tmp/x && rm -f $D/*.jpg",
  "D=/private/tmp/x\nls a\nrm -f $D/*.jpg",
  "D=/private/tmp/x && mkdir -p $D && rm -f $D/*.jpg",
  'ls a && D=/private/tmp/x && rm -f "${D:?}"/*.jpg',
  "(D=/private/tmp/x; rm -f $D/*.jpg)",
  "D=/private/tmp/x; (D=/private/tmp/y; ls); rm -f $D/*.jpg",
  "D=/private/tmp/x; echo $(date); rm -f $D/*.jpg",
  "D=/private/tmp/x && ls $D | head && rm -f $D/*.jpg",
  "D=/private/tmp/x; ls $D & rm -f $D/*.jpg",
  "D=/private/tmp/x && ls $D 2>&1 && rm -f $D/*.jpg",
  "D=/private/tmp/x && ls $D &> /dev/null && rm -f $D/*.jpg",
  "rm -f '$S/*.png'",
  'rm -f "$S/x.png"',
  "rm -f x 2>/dev/null && cd a",
  "echo '${(f)X}'",
  "echo \\${(f)X}",
  "cat <<'EOF'\n${(f)X}\nEOF",
  "git commit -m 'use ${(f)X}'",
  'echo "${X:-(a)}" ${#X} ${X}',
  "echo 'unterminated",
  "",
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
    const ok = denied ? out?.permissionDecision === "deny" && out.permissionDecisionReason : r.stdout === "";
    check(r.status === 0 && ok, `${denied ? "拒否するはず" : "許可するはず"}: ${JSON.stringify(command)}`, r);
  }
}
// 作業ディレクトリが分からなければ、移動先がその中か外かを判定できないので拒否する
{
  const r = run(JSON.stringify({ tool_input: { command: "cd /private/tmp/x && rm -f b/*" } }));
  check(r.stdout.includes('"deny"'), "cwd が無い入力", r);
}
// 解析できない入力では何もせず、本体の確認に任せる
for (const input of ["", "not json", "{}"]) {
  const r = run(input);
  check(r.status === 0 && r.stdout === "", `不正な入力: ${JSON.stringify(input)}`, r);
}

if (failed) process.exit(1);
console.log(`rm の書き直し: ${DENY.length + PASS.length + 4} 件のテストに成功しました`);
