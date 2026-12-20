import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readlinkSync, rmSync, symlinkSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("../", import.meta.url));
const roots = [".config/opencode/skills", ".agents/skills"];

function fixture(t) {
  const home = mkdtempSync(join(tmpdir(), "agent-kit-home-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  function run(...args) {
    const result = spawnSync("bash", ["install.sh", "--force", ...args], {
      cwd: repo, env: { PATH: process.env.PATH, HOME: home }, encoding: "utf8",
    });
    assert.ifError(result.error);
    return result;
  }
  return { home, run };
}

for (const root of roots) {
  for (const dangling of [false, true]) {
    test(`refuses a ${dangling ? "dangling" : "live"} foreign link in ${root} before writing`, (t) => {
      const { home, run } = fixture(t);
      const target = join(home, "other skill");
      if (!dangling) mkdirSync(target);
      mkdirSync(join(home, root), { recursive: true });
      const link = join(home, root, "workstation");
      symlinkSync(target, link);

      assert.equal(run("--check").status, 1);
      assert.equal(readlinkSync(link), target);
      const result = run("--apply");
      assert.equal(result.status, 1, result.stderr);
      assert.match(result.stderr, /refusing.*skill/i);
      assert.equal(readlinkSync(link), target);
      assert.ok(!existsSync(join(home, ".config/opencode/AGENTS.md")));
      for (const dir of roots) assert.ok(!existsSync(join(home, dir, "data-csv")));
    });
  }
}

test("uninstall preserves a link with a trailing newline in its target", (t) => {
  const { home, run } = fixture(t);
  const link = join(home, roots[0], "data-csv");
  const target = join(repo, "skills", "data-csv") + "\n";
  mkdirSync(join(home, roots[0]), { recursive: true });
  symlinkSync(target, link);
  assert.equal(run("--apply").status, 1);
  assert.equal(run("--uninstall").status, 0);
  assert.equal(readlinkSync(link), target);
});

test("reapply is idempotent and uninstall keeps a link to a different skill", (t) => {
  const { home, run } = fixture(t);
  assert.equal(run("--apply").status, 0);
  assert.equal(run("--apply").status, 0);
  assert.equal(run("--check").status, 0);
  const link = join(home, roots[0], "data-csv");
  const other = join(repo, "skills", "workstation");
  unlinkSync(link);
  symlinkSync(other, link);
  assert.equal(run("--uninstall").status, 0);
  assert.equal(readlinkSync(link), other);
  assert.ok(!existsSync(join(home, roots[1], "data-csv")));
});

const guard = ".config/opencode/plugins/hierarchy-guard";
const legacy = join(repo, "plugins/hierarchy-guard");

test("clean installs and repeat applies do not create the retired plugin", (t) => {
  const { home, run } = fixture(t);
  assert.equal(run("--apply").status, 0);
  assert.equal(run("--apply").status, 0);
  assert.equal(run("--check").status, 0);
  assert.equal(lstatSync(join(home, guard), { throwIfNoEntry: false }), undefined);
  assert.ok(existsSync(join(home, ".config/opencode/plugins/tailshare")));
  const rules = readFileSync(join(home, ".config/opencode/AGENTS.md"), "utf8");
  assert.doesNotMatch(rules, /hierarchy-guard|monarch|mercenary/i);
});

test("retirement requires a choice and removes only the exact old link", (t) => {
  const { home, run } = fixture(t);
  const link = join(home, guard);
  const config = join(home, ".config/opencode/opencode.json");
  const saved = '{"model":"example/model"}';
  assert.equal(run("--apply").status, 0);
  writeFileSync(config, saved);
  symlinkSync(legacy, link);
  assert.equal(run("--check").status, 1);
  assert.equal(run("--apply").status, 1);
  assert.equal(run("--dry-run", "--retire-guard").status, 2);
  assert.equal(readlinkSync(link), legacy);
  assert.equal(run("--retire-guard").status, 0);
  assert.equal(run("--retire-guard").status, 0);
  assert.equal(lstatSync(link, { throwIfNoEntry: false }), undefined);
  assert.equal(readFileSync(config, "utf8"), saved);
  assert.equal(run("--check").status, 0);
  symlinkSync(legacy, link);
  assert.equal(run("--uninstall").status, 0);
  assert.equal(lstatSync(link, { throwIfNoEntry: false }), undefined);
});

test("keep unrelated links and real directories at the old plugin path", (t) => {
  const { home, run } = fixture(t);
  const link = join(home, guard);
  const other = join(repo, "plugins/tailshare");
  mkdirSync(join(home, ".config/opencode/plugins"), { recursive: true });
  symlinkSync(other, link);
  for (const mode of ["--apply", "--check", "--retire-guard", "--uninstall"]) {
    assert.equal(run(mode).status, 0);
    assert.equal(readlinkSync(link), other);
  }
  unlinkSync(link);
  mkdirSync(link);
  assert.equal(run("--retire-guard").status, 0);
  assert.ok(lstatSync(link).isDirectory());
});
