#!/usr/bin/env node
// Which post-merge test areas a merge needs, from the paths it changed (one per line on stdin).
// Prints shell assignments for post-merge.yml's plan job: IOS=true API=false DOTNET=true WEB=false.
// When in doubt it runs more: any .github/ file not listed below turns on every area.
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const AREAS = ["ios", "api", "dotnet", "web"];

// Each rule is a path prefix (ending in "/") or an exact path.
const RULES = {
  ios: ["apps/ios/", ".github/workflows/ios.yml", ".github/scripts/ios-build.sh", ".github/scripts/ios-test.sh",
    ".github/scripts/ios-prod-check.sh", ".github/scripts/ui-tests.mjs"],
  api: ["services/api/", "docs/setup/see-signed-up-users.sql", ".github/workflows/api.yml"],
  // The .NET api applies the shared migrations and reads the Node API's time-zone list.
  dotnet: ["services/api-dotnet/", "services/api/db/migrations/", "services/api/src/time-zones.txt",
    ".github/workflows/api-dotnet.yml"],
  web: ["apps/web/", ".github/workflows/web.yml"],
};

// .github/ files that change no post-merge test (deploys and releases).
const NO_TESTS = [".github/dependabot.yml", ".github/workflows/deploy-backend.yml", ".github/workflows/deploy-web.yml",
  ".github/workflows/infra.yml", ".github/workflows/migrate-database.yml", ".github/workflows/release.yml",
  ".github/workflows/testflight.yml"];

const matches = (path, rule) => (rule.endsWith("/") ? path.startsWith(rule) : path === rule);

export function areasFor(paths) {
  const areas = Object.fromEntries(AREAS.map((a) => [a, false]));
  for (const path of paths.map((p) => p.trim()).filter(Boolean)) {
    const hit = AREAS.filter((a) => RULES[a].some((rule) => matches(path, rule)));
    for (const a of hit) areas[a] = true;
    if (!hit.length && path.startsWith(".github/") && !NO_TESTS.includes(path)) {
      for (const a of AREAS) areas[a] = true;
    }
  }
  return areas;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const areas = areasFor(readFileSync(0, "utf8").split("\n"));
  for (const a of AREAS) console.log(`${a.toUpperCase()}=${areas[a]}`);
}
