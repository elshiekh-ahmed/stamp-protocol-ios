// Run with: node --test .github/scripts/shared-lists.test.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { cpSync, mkdtempSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";
import { check, swiftEnum, csArray } from "./shared-lists.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const files = [
  "shared/card-options.json",
  "services/api/src/validation.ts",
  "apps/web/src/api/types.ts",
  "services/api-dotnet/Joeyy.Api/Partner/PartnerValidation.cs",
  "services/api-dotnet/Joeyy.Api/Infrastructure/PunchShapes.cs",
  "services/api-dotnet/Joeyy.Api/Native/WalletCardArt.cs",
  "apps/ios/JOEYY/Shared/Design/PunchShape.swift",
  "apps/ios/JOEYY/Shared/Design/CardLook.swift",
  "apps/ios/JOEYY/Shared/Design/CardProducts.swift",
  "apps/ios/JOEYY/Shared/Design/MerchantBranding.swift",
  "services/api/db/migrations",
];

function copyOfRepo() {
  const dir = mkdtempSync(join(tmpdir(), "shared-lists-"));
  for (const file of files) cpSync(join(root, file), join(dir, file), { recursive: true });
  return dir;
}

function edit(dir, file, from, to) {
  const path = join(dir, file);
  const text = readFileSync(path, "utf8");
  assert.ok(text.includes(from), `${file} contains ${from}`);
  writeFileSync(path, text.replace(from, to));
}

test("every copy in the repo matches shared/card-options.json", () => {
  assert.deepEqual(check(), []);
});

test("a shape added to the source of truth but not to the copies names each copy", () => {
  const dir = copyOfRepo();
  try {
    edit(dir, "shared/card-options.json", `"leaf"]`, `"leaf", "moon"]`);
    const problems = check(dir);
    assert.equal(problems.length, 6);
    assert.ok(problems.every((line) => line.startsWith("punch: ") && line.includes("missing moon")));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("a later migration's punch check replaces 0011's, and a copy with an extra value is named", () => {
  const dir = copyOfRepo();
  try {
    writeFileSync(join(dir, "services/api/db/migrations/9999_more_punches.sql"),
      "ALTER TABLE native_cafes ADD CONSTRAINT p CHECK (punch IN ('bean'));\n");
    edit(dir, "apps/web/src/api/types.ts", `'bigName';`, `'bigName' | 'tiles';`);
    const problems = check(dir);
    assert.ok(problems.some((line) => line.startsWith("punch: services/api/db/migrations") && line.includes("missing book")));
    assert.ok(problems.includes("look: apps/web/src/api/types.ts (type Look) has tiles, which shared/card-options.json doesn't"));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test("Swift cases on several lines are read, and raw values that differ from the name are refused", () => {
  assert.deepEqual(swiftEnum("enum A: String, Codable {\n    case x, y\n    // note\n    case z\n\n    var id: Int { 1 }\n}", "A"), ["x", "y", "z"]);
  assert.throws(() => swiftEnum(`enum A: String {\n    case x = "other"\n}`, "A"), /plain name/);
});

test("a C# array entry that names a constant reads the constant's value", () => {
  assert.deepEqual(csArray(`const string Bean = "bean";\nAll = [Bean, "cup"];`, "All"), ["bean", "cup"]);
});
