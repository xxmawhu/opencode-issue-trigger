// Release check for the npm package. Zero dependencies: runs on the Node
// version shipped by CI and on a clean checkout after `npm ci`.
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (path) => readFileSync(join(root, path), "utf8");

const pkg = JSON.parse(read("package.json"));
if (pkg.name !== "opencode-issue-trigger") throw new Error(`unexpected package name: ${pkg.name}`);
if (typeof pkg.version !== "string" || !/^\d+\.\d+\.\d+$/.test(pkg.version)) {
  throw new Error(`invalid package version: ${pkg.version}`);
}
if (pkg.repository?.url !== "git+https://github.com/xxmawhu/opencode-issue-trigger.git") {
  throw new Error(`repository.url must match the GitHub repository: ${pkg.repository?.url}`);
}

const entry = pkg.exports?.["."] ?? pkg.main;
if (typeof entry !== "string" || !existsSync(join(root, entry))) {
  throw new Error(`package entry is missing or does not exist: ${entry}`);
}

const libDir = join(root, "issue-trigger-lib");
for (const file of pkg.files) {
  if (!existsSync(join(root, file))) throw new Error(`files entry does not exist: ${file}`);
}

for (const name of readdirSync(libDir)) {
  if (!name.endsWith(".mjs")) continue;
  execFileSync(process.execPath, ["--check", join(libDir, name)], { stdio: "inherit" });
}

const entryCheck = spawnSync(process.execPath, ["--input-type=module", "--check"], {
  input: read(entry),
  encoding: "utf8",
});
if (entryCheck.status !== 0) {
  process.stderr.write(entryCheck.stderr);
  throw new Error(`syntax check failed for ${entry}`);
}

const lib = await import(pathToFileURL(join(libDir, "index.mjs")).href);
for (const name of [
  "createIssueTrigger",
  "createIssueInputHandler",
  "createGoalResume",
  "createIssueWatcher",
  "createInjector",
  "createSessionTracker",
  "createLogger",
  "createFileSink",
  "matchesIssueCommand",
  "parseIssueCommand",
]) {
  if (typeof lib[name] !== "function") throw new Error(`missing library export: ${name}`);
}
if (lib.parseIssueCommand("issue check") !== "check") throw new Error("parseIssueCommand check failed");
if (lib.parseIssueCommand("issue-trigger is prose") !== undefined) throw new Error("command boundary check failed");

console.log(`package check: PASS (${pkg.name}@${pkg.version})`);
