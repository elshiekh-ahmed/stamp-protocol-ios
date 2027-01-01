#!/usr/bin/env node
// Checks that every copy of a shared list matches shared/card-options.json, the one source of truth.
//
//   node .github/scripts/shared-lists.mjs check     exits non-zero and names each copy that differs
//
// The app, the website, both APIs and the database each keep their own copy (Swift, TypeScript, C#, SQL). They can't
// share one file at build time, so this check is what keeps them the same. Order doesn't matter, only which values.
import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const read = (file, dir = root) => readFileSync(join(dir, file), "utf8");
const quoted = (text) => [...text.matchAll(/["']([^"']*)["']/g)].map((match) => match[1]);

function must(match, what) {
  if (!match) throw new Error(`can't find ${what}`);
  return match;
}

/** `export const NAME = ["a", "b"] as const;` in TypeScript. */
export function tsArray(source, name) {
  return quoted(must(source.match(new RegExp(`\\b${name}\\s*=\\s*\\[([^\\]]*)\\]`)), `const ${name}`)[1]);
}

/** `export type Name = 'a' | 'b';` in TypeScript. */
export function tsUnion(source, name) {
  return quoted(must(source.match(new RegExp(`\\btype ${name}\\s*=([^;]*);`)), `type ${name}`)[1]);
}

/** `Name = ["a", Const];` in C#, where a bare name is a `const string Const = "c";` in the same file. */
export function csArray(source, name) {
  const body = must(source.match(new RegExp(`\\b${name}\\s*=\\s*\\[([^\\]]*)\\]`)), `array ${name}`)[1];
  return body.split(",").map((item) => item.trim()).filter(Boolean).map((item) => {
    if (/^".*"$/.test(item)) return item.slice(1, -1);
    return must(source.match(new RegExp(`const string ${item}\\s*=\\s*"([^"]*)"`)), `const string ${item}`)[1];
  });
}

/** The `["key"] = …` entries of a C# dictionary named `name`. */
export function csDictionaryKeys(source, name) {
  const start = must(source.match(new RegExp(`\\b${name}\\s*=\\s*new\\(\\)\\s*\\{`)), `dictionary ${name}`);
  const end = source.indexOf("};", start.index);
  return [...source.slice(start.index, end).matchAll(/^\s*\["([^"]+)"\]\s*=/gm)].map((match) => match[1]);
}

/** The cases of `enum Name: String` in Swift, which must be plain cases whose raw value is their name. */
export function swiftEnum(source, name) {
  const header = must(source.match(new RegExp(`enum ${name}\\s*:\\s*String\\b[^{]*\\{`)), `enum ${name}`);
  const values = [];
  for (const line of source.slice(header.index + header[0].length).split("\n")) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("//")) continue;
    const cases = trimmed.match(/^case\s+(.+)$/);
    if (!cases) break;
    if (cases[1].includes("=") || cases[1].includes("(")) throw new Error(`enum ${name}: give every case its plain name as its raw value`);
    values.push(...cases[1].split(",").map((value) => value.trim()));
  }
  if (!values.length) throw new Error(`enum ${name} has no cases on the lines after its opening brace`);
  return values;
}

/** The newest migration's `punch IN (…)` check: a later migration that changes the list replaces 0011's. */
export function sqlPunchCheck(migrationsDir) {
  const files = readdirSync(migrationsDir).filter((file) => /^\d{4}_.+\.sql$/.test(file)).sort().reverse();
  for (const file of files) {
    const match = readFileSync(join(migrationsDir, file), "utf8").match(/\bpunch\s+IN\s*\(([^)]*)\)/i);
    if (match) return { file, values: quoted(match[1]) };
  }
  throw new Error("no migration has a punch IN (…) check");
}

/** Every copy of every list. `except` leaves values out of the expected list for that copy. */
export function copies(base = root) {
  const file = (path) => ({ path, source: read(path, base) });
  const api = file("services/api/src/validation.ts");
  const web = file("apps/web/src/api/types.ts");
  const partner = file("services/api-dotnet/Joeyy.Api/Partner/PartnerValidation.cs");
  const punchShapes = file("services/api-dotnet/Joeyy.Api/Infrastructure/PunchShapes.cs");
  const walletArt = file("services/api-dotnet/Joeyy.Api/Native/WalletCardArt.cs");
  const punchSwift = file("apps/ios/JOEYY/Shared/Design/PunchShape.swift");
  const lookSwift = file("apps/ios/JOEYY/Shared/Design/CardLook.swift");
  const themeSwift = file("apps/ios/JOEYY/Shared/Design/MerchantBranding.swift");
  const productSwift = "apps/ios/JOEYY/Shared/Design/CardProducts.swift";
  const migrations = join(base, "services/api/db/migrations");
  const at = (copy, what, read) => ({ where: `${copy.path} (${what})`, read: () => read(copy.source) });
  return {
    punch: [
      at(api, "PUNCHES", (s) => tsArray(s, "PUNCHES")),
      at(web, "type Punch", (s) => tsUnion(s, "Punch")),
      at(punchShapes, "PunchShapes.All", (s) => csArray(s, "All")),
      { ...at(walletArt, "Punches, every shape but the bean", (s) => csDictionaryKeys(s, "Punches")), except: ["bean"] },
      at(punchSwift, "enum PunchShape", (s) => swiftEnum(s, "PunchShape")),
      {
        where: "services/api/db/migrations (newest punch IN check)",
        read: () => { const found = sqlPunchCheck(migrations); return found.values; },
      },
    ],
    look: [
      at(api, "LOOKS", (s) => tsArray(s, "LOOKS")),
      at(web, "type Look", (s) => tsUnion(s, "Look")),
      at(partner, "Looks", (s) => csArray(s, "Looks")),
      at(lookSwift, "enum CardLook", (s) => swiftEnum(s, "CardLook")),
    ],
    mood: [
      at(api, "MOODS", (s) => tsArray(s, "MOODS")),
      at(web, "type Mood", (s) => tsUnion(s, "Mood")),
      at(partner, "Moods", (s) => csArray(s, "Moods")),
      at(lookSwift, "enum CardMood", (s) => swiftEnum(s, "CardMood")),
    ],
    product: [
      at(api, "PRODUCTS", (s) => tsArray(s, "PRODUCTS")),
      at(web, "type Product", (s) => tsUnion(s, "Product")),
      at(partner, "Products", (s) => csArray(s, "Products")),
      { where: `${productSwift} (enum CardProduct)`, read: () => swiftEnum(read(productSwift, base), "CardProduct") },
    ],
    typeface: [
      at(api, "TYPEFACES", (s) => tsArray(s, "TYPEFACES")),
      at(web, "type Typeface", (s) => tsUnion(s, "Typeface")),
      at(partner, "Typefaces", (s) => csArray(s, "Typefaces")),
      at(themeSwift, "enum Typeface", (s) => swiftEnum(s, "Typeface")),
    ],
    artwork: [
      at(api, "ARTWORKS", (s) => tsArray(s, "ARTWORKS")),
      at(web, "type Artwork", (s) => tsUnion(s, "Artwork")),
      at(partner, "Artworks", (s) => csArray(s, "Artworks")),
      at(themeSwift, "enum Artwork", (s) => swiftEnum(s, "Artwork")),
    ],
  };
}

/** Compares every copy with the source of truth. Returns one line per problem; none means they all match. */
export function check(base = root) {
  const truth = JSON.parse(read("shared/card-options.json", base)).lists;
  const all = copies(base);
  const problems = [];
  for (const name of new Set([...Object.keys(truth), ...Object.keys(all)])) {
    if (!truth[name]) { problems.push(`${name}: not in shared/card-options.json`); continue; }
    if (!all[name]) { problems.push(`${name}: .github/scripts/shared-lists.mjs doesn't know where its copies are`); continue; }
    const values = truth[name].values;
    if (new Set(values).size !== values.length) problems.push(`${name}: shared/card-options.json lists a value twice`);
    for (const copy of all[name]) {
      const expected = values.filter((value) => !copy.except?.includes(value));
      let actual;
      try { actual = copy.read(); } catch (error) { problems.push(`${name}: ${copy.where}: ${error.message}`); continue; }
      const missing = expected.filter((value) => !actual.includes(value));
      const extra = actual.filter((value) => !expected.includes(value));
      const twice = actual.filter((value, index) => actual.indexOf(value) !== index);
      if (missing.length) problems.push(`${name}: ${copy.where} is missing ${missing.join(", ")}`);
      if (extra.length) problems.push(`${name}: ${copy.where} has ${extra.join(", ")}, which shared/card-options.json doesn't`);
      if (twice.length) problems.push(`${name}: ${copy.where} lists ${twice.join(", ")} twice`);
    }
  }
  return problems;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const [command] = process.argv.slice(2);
  if (command !== "check") {
    console.error("Usage: node .github/scripts/shared-lists.mjs check");
    process.exit(2);
  }
  const problems = check();
  if (problems.length) {
    console.error("These copies don't match shared/card-options.json:");
    for (const problem of problems) console.error(`  - ${problem}`);
    process.exit(1);
  }
  const lists = copies();
  console.log(Object.entries(lists).map(([name, where]) => `${name}: ${where.length} copies match`).join("\n"));
}
