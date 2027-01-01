// Side-by-side check of the Node API (this folder) and the ASP.NET api (services/api-dotnet).
//
// Starts both servers against their own fresh databases on one PostgreSQL, sends each the same requests in the same
// order, and compares the answers: status, the headers the apps and browsers read, and the JSON body. IDs, tokens and
// times are replaced by placeholders first ("<id 3>", "<token>", "<time>"), so two servers that made different random
// IDs still match, as long as each uses its IDs in the same places.
//
//   npm run parity                       (from services/api; build the .NET api first: dotnet build -c Release)
//
// Needs the PG* settings of a throwaway server whose user can create databases, `dotnet`, and `openssl`. Optional:
// PARITY_DOTNET_DLL (default ../api-dotnet/Joeyy.Api/bin/Release/net10.0/Joeyy.Api.dll), PARITY_KEEP_LOGS=1.
// Exits 1 when an answer differs, and prints both. Differences that are on purpose are listed in KNOWN below, each
// with its reason; keep that list short, since every entry is something the cut-over to .NET must decide.
import { spawn, execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync, rmSync, readFileSync, existsSync, openSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import pg from "pg";
import { devSigner } from "../src/auth.ts";
import { createPool } from "../src/db.ts";
import { migrate } from "../src/migrate.ts";

const here = path.dirname(fileURLToPath(import.meta.url));
const nodeDir = path.resolve(here, "..");
const dotnetProject = path.resolve(nodeDir, "../api-dotnet/Joeyy.Api");
const dotnetDll = path.resolve(process.env.PARITY_DOTNET_DLL ?? path.join(dotnetProject, "bin/Release/net10.0/Joeyy.Api.dll"));
const work = mkdtempSync(path.join(tmpdir(), "joeyy-parity-"));

// Answers that differ on purpose, each with its reason. `steps` names the requests (a list or a pattern). With `drop`,
// only those fields are left out of both answers (`cards.*.punch` reaches into every item of a list) and the rest is
// still compared; without it, the whole answer is allowed to differ. Every entry is something the cut-over decides.
const KNOWN = [
    {
        steps: /^native: /,
        drop: ["card.punch", "cards.*.punch"],
        why: "only .NET sends a chip cafe's punch shape (migration 0011); Node's src/native was never updated",
    },
    {
        steps: ["native: use a reward", "native: use a reward, same request again"],
        why: "only .NET has POST /api/v1/redemptions (migration 0010); Node answers 404",
    },
    {
        steps: ["app: account cards", "app: account cards without a token"],
        why: "only .NET has /v1/customer (the app's account cards); Node answers 404",
    },
    {
        steps: ["stands before any", "open pairing", "stands while pairing", "stands after linking", "close pairing"],
        drop: ["paused", "request"],
        why: "only .NET sends whether stamps are paused and the owner's stand request (PUT /v1/partner/stands/request); Node's partner stands were never updated",
    },
    {
        steps: ["dashboard"],
        drop: ["oneStampAway", "returningCardholders"],
        why: "only .NET's dashboard counts customers one stamp away and returning cardholders; Node's was never updated",
    },
];

// Fixed test data, the same in both databases.
const CAFE = "6f1c0d1e-1111-4a4a-9b9b-000000000001";
const CHIP = "04DE5F1EACC040";
const STAND = "04AABBCCDDEE01";
const ORIGIN = "https://joeyy.test";
const BASE = "https://native.example.test";

// --- Setup -----------------------------------------------------------------------------------------------------

function freePort() {
    return new Promise((resolve) => {
        const server = createServer();
        server.listen(0, "127.0.0.1", () => {
            const { port } = server.address();
            server.close(() => resolve(port));
        });
    });
}

/** A test-only signing identity (never Apple's): a root that stands in for WWDR, and a signer it issued. */
function certificates() {
    const file = (name) => path.join(work, name);
    const run = (...args) => execFileSync("openssl", args, { stdio: ["ignore", "ignore", "pipe"] });
    run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", file("root-key.pem"), "-out", file("root.pem"),
        "-days", "2", "-subj", "/CN=Parity Fixture Root");
    run("req", "-newkey", "rsa:2048", "-nodes", "-keyout", file("signer-key.pem"), "-out", file("signer.csr"),
        "-subj", "/CN=Parity Fixture Signer");
    run("x509", "-req", "-in", file("signer.csr"), "-CA", file("root.pem"), "-CAkey", file("root-key.pem"),
        "-CAcreateserial", "-out", file("signer.pem"), "-days", "1");
    return { SIGNER_CERT_PATH: file("signer.pem"), SIGNER_KEY_PATH: file("signer-key.pem"), WWDR_CERT_PATH: file("root.pem") };
}

/**
 * Stands in for the private chip verifier. The chip link's `e` is the UID (14 hex digits) then the read counter
 * (6 hex digits), so every link verifies the same way on both servers; `e=ff` fails verification.
 */
async function stubVerifier() {
    const server = createServer((request, response) => {
        const url = new URL(request.url, "http://verifier");
        const answer = (body) => { response.setHeader("content-type", "application/json"); response.end(JSON.stringify(body)); };
        if (url.pathname === "/healthz") return answer({ status: "ok" });
        const e = url.searchParams.get("e") ?? "";
        if (url.pathname !== "/api/tagtt" || e.length !== 20) return answer({ error: "fixture signature mismatch" });
        return answer({ uid: e.slice(0, 14), read_ctr: parseInt(e.slice(14), 16), enc_mode: "AES" });
    });
    await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
    return { server, url: `http://127.0.0.1:${server.address().port}/` };
}

async function freshDatabase(name) {
    const admin = new pg.Client({ ...connection(process.env.PGDATABASE ?? "postgres") });
    await admin.connect();
    await admin.query(`DROP DATABASE IF EXISTS ${name} WITH (FORCE)`);
    await admin.query(`CREATE DATABASE ${name}`);
    await admin.end();
    const pool = createPool({ ...process.env, PGDATABASE: name }, { max: 1 });
    await migrate(pool);
    await pool.query("INSERT INTO native_cafes (id, name, target, punch) VALUES ($1, 'Parity Cafe', 3, 'star')", [CAFE]);
    await pool.query("INSERT INTO native_tags (uid, cafe_id) VALUES ($1, $2)", [CHIP, CAFE]);
    await pool.end();
}

function connection(database) {
    return {
        host: process.env.PGHOST, port: Number(process.env.PGPORT ?? 5432), user: process.env.PGUSER,
        password: process.env.PGPASSWORD, database, ssl: process.env.PGSSLMODE === "disable" ? false : undefined,
    };
}

async function dropDatabase(name) {
    const admin = new pg.Client(connection(process.env.PGDATABASE ?? "postgres"));
    await admin.connect();
    await admin.query(`DROP DATABASE IF EXISTS ${name} WITH (FORCE)`);
    await admin.end();
}

/** Starts one server and waits until its /healthz answers. */
async function start(label, command, args, cwd, env) {
    const port = await freePort();
    const log = path.join(work, `${label}.log`);
    const out = openSync(log, "w");
    const child = spawn(command, args, { cwd, env: { ...env, HOST: "127.0.0.1", PORT: String(port) }, stdio: ["ignore", out, out] });
    const origin = `http://127.0.0.1:${port}`;
    const deadline = Date.now() + 90_000;
    while (Date.now() < deadline) {
        if (child.exitCode !== null) break;
        try {
            if ((await fetch(`${origin}/healthz`)).ok) return { label, origin, child, log };
        } catch { /* not listening yet */ }
        await new Promise((resolve) => setTimeout(resolve, 300));
    }
    child.kill();
    throw new Error(`${label} didn't start. Its log:\n${readFileSync(log, "utf8").slice(-4000)}`);
}

// --- Comparing -------------------------------------------------------------------------------------------------

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TIME = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$/;
const JWT = /^[\w-]{10,}\.[\w-]{10,}\.[\w-]{10,}$/;
const TOKEN_KEYS = new Set(["token", "accessToken", "refreshToken", "authenticationToken"]);
// Headers the apps, Wallet or browsers act on. Others (date, server, request IDs, content-length) are left out.
const HEADERS = ["content-type", "cache-control", "location", "x-content-type-options", "referrer-policy", "vary",
    "access-control-allow-origin", "access-control-allow-credentials", "access-control-allow-methods",
    "access-control-allow-headers", "access-control-max-age"];

/** Replaces what's random or time-based with placeholders. `ids` numbers each server's IDs in the order they appear. */
function normalize(value, ids, key) {
    if (Array.isArray(value)) return value.map((item) => normalize(item, ids));
    if (value && typeof value === "object") {
        return Object.fromEntries(Object.keys(value).sort().map((name) => [name, normalize(value[name], ids, name)]));
    }
    if (typeof value !== "string") return value;
    if (TOKEN_KEYS.has(key) || JWT.test(value)) return "<token>";
    if (TIME.test(value)) return "<time>";
    if (/^nfc-[0-9a-f]{32}$/.test(value)) return "nfc-<random>";
    if (UUID.test(value)) {
        const id = value.toLowerCase();
        if (!ids.has(id)) ids.set(id, ids.size + 1);
        return `<id ${ids.get(id)}>`;
    }
    return value.replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi, (id) => {
        const lower = id.toLowerCase();
        if (!ids.has(lower)) ids.set(lower, ids.size + 1);
        return `<id ${ids.get(lower)}>`;
    });
}

function headers(response) {
    const picked = {};
    for (const name of HEADERS) {
        let value = response.headers.get(name);
        if (value === null) continue;
        if (name === "content-type") value = value.toLowerCase().replace(/\s+/g, "");
        if (name === "vary") value = value.split(",").map((part) => part.trim().toLowerCase()).sort().join(", ");
        picked[name] = value;
    }
    // Cookies: names and attributes, not their values.
    const cookies = response.headers.getSetCookie().map((cookie) => {
        const [pair, ...attributes] = cookie.split(";").map((part) => part.trim());
        const name = pair.slice(0, pair.indexOf("="));
        const cleared = pair.endsWith("=");
        const kept = attributes.map((attribute) => attribute.toLowerCase())
            .filter((attribute) => !attribute.startsWith("expires=")).sort();
        return [`${name}=${cleared ? "" : "<value>"}`, ...kept].join("; ");
    }).sort();
    if (cookies.length) picked["set-cookie"] = cookies;
    return picked;
}

/** One server's view of the run: its origin, its IDs, the cookie jar of each browser, and saved values. */
class Side {
    constructor(server) {
        this.server = server;
        this.ids = new Map();
        this.cookies = new Map();
        this.saved = {};
    }

    async send(step) {
        const request = typeof step.request === "function" ? step.request(this.saved) : step.request;
        const sent = { ...(request.headers ?? {}) };
        if (request.token) sent.authorization = `Bearer ${request.token(this.saved)}`;
        if (request.browser && this.cookies.get(request.browser)) sent.cookie = this.cookies.get(request.browser);
        let body = request.raw;
        if (request.json !== undefined) {
            body = JSON.stringify(request.json);
            sent["content-type"] ??= "application/json";
        }
        const response = await fetch(this.server.origin + request.path, { method: request.method ?? "GET", headers: sent, body, redirect: "manual" });
        if (request.browser) {
            const jar = new Map((this.cookies.get(request.browser) ?? "").split("; ").filter(Boolean).map((pair) => [pair.split("=")[0], pair]));
            for (const cookie of response.headers.getSetCookie()) {
                const pair = cookie.split(";")[0];
                const name = pair.split("=")[0];
                if (pair.endsWith("=")) jar.delete(name); else jar.set(name, pair);
            }
            this.cookies.set(request.browser, [...jar.values()].join("; "));
        }
        const bytes = Buffer.from(await response.arrayBuffer());
        const type = response.headers.get("content-type") ?? "";
        let parsed;
        if (type.includes("json") && bytes.length) parsed = JSON.parse(bytes.toString("utf8"));
        else if (bytes.length) parsed = type.includes("pkpass") || type.includes("zip") ? `<${bytes.length > 0 && bytes[0] === 0x50 && bytes[1] === 0x4b ? "zip file" : "not a zip"}>` : bytes.toString("utf8");
        step.save?.(this.saved, parsed, response);
        return { status: response.status, headers: headers(response), body: normalize(parsed, this.ids) };
    }
}

// --- The requests ----------------------------------------------------------------------------------------------

const partner = (subject) => (saved) => saved.tokens[`partner:${subject}`];
const theme = {
    lightPaper: "#F7EFD9", lightInk: "#2F241E", darkPaper: "#2F241E", darkInk: "#F7EFD9",
    typeface: "serif", artwork: "cloud", allowsMotion: true, punch: "star", look: "waves", mood: "light", products: ["bobaMatcha", "latteHeart"],
};
const chipLink = (counter) => `${BASE}/tagtt?e=${CHIP}${counter.toString(16).padStart(6, "0")}`;
const requestId = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

/** Every request, in order. `save` keeps values from an answer for later requests on the same server. */
const steps = [
    // Health and unknown routes
    { name: "health", request: { path: "/healthz" } },
    { name: "unknown route", request: { path: "/v1/nothing-here" } },
    { name: "native health", request: { path: "/api/v1/healthz" } },

    // Sign-in (/v1/auth)
    { name: "sign-in methods", request: { path: "/v1/auth/methods" } },
    { name: "refresh without a token", request: { method: "POST", path: "/v1/auth/refresh", json: {} } },
    { name: "refresh with an unknown token", request: { method: "POST", path: "/v1/auth/refresh", json: { refreshToken: "not-a-real-token" } } },
    { name: "sign out with an unknown token", request: { method: "POST", path: "/v1/auth/sign-out", json: { refreshToken: "not-a-real-token" } } },
    { name: "email code: bad address", request: { method: "POST", path: "/v1/auth/email/start", json: { email: "not an address" } } },
    { name: "email code: sent", request: { method: "POST", path: "/v1/auth/email/start", json: { email: "parity@example.com" } } },
    { name: "email code: too soon", request: { method: "POST", path: "/v1/auth/email/start", json: { email: "parity@example.com" } } },
    { name: "email verify: wrong code", request: { method: "POST", path: "/v1/auth/email/verify", json: { role: "customer", email: "parity@example.com", code: "000000" } } },
    { name: "apple sign-in while off", request: { method: "POST", path: "/v1/auth/apple", json: { role: "customer", identityToken: "x", nonce: "n" } } },
    { name: "phone code while off", request: { method: "POST", path: "/v1/auth/phone/start", json: { phone: "+12065550100" } } },
    { name: "body that isn't JSON", request: { method: "POST", path: "/v1/auth/refresh", raw: "{not json", headers: { "content-type": "application/json" } } },
    { name: "CORS preflight from the website", request: { method: "OPTIONS", path: "/v1/places", headers: { origin: ORIGIN, "access-control-request-method": "GET" } } },
    { name: "CORS from another site", request: { path: "/v1/places", headers: { origin: "https://elsewhere.test" } } },

    // A business owner (/v1/partner)
    { name: "business without a token", request: { path: "/v1/partner/business" } },
    { name: "business with a bad token", request: { path: "/v1/partner/business", headers: { authorization: "Bearer nope" } } },
    { name: "business before it exists", request: { path: "/v1/partner/business", token: partner("owner-1") } },
    { name: "program before the business", request: { path: "/v1/partner/program", token: partner("owner-1") } },
    { name: "save business: empty", request: { method: "PUT", path: "/v1/partner/business", token: partner("owner-1"), json: {} } },
    { name: "save business: name too long", request: { method: "PUT", path: "/v1/partner/business", token: partner("owner-1"), json: { name: "x".repeat(41), location: "Seattle", timeZone: "America/Los_Angeles" } } },
    { name: "save business: unknown time zone", request: { method: "PUT", path: "/v1/partner/business", token: partner("owner-1"), json: { name: "Cafe", location: "Seattle", timeZone: "Mars/Olympus" } } },
    {
        name: "save business", request: { method: "PUT", path: "/v1/partner/business", token: partner("owner-1"), json: { name: "  Parity Cafe ", location: "Seattle", timeZone: "America/Los_Angeles" } },
        save: (saved, body) => { saved.businessId = body?.id; },
    },
    { name: "save business again", request: { method: "PUT", path: "/v1/partner/business", token: partner("owner-1"), json: { name: "Parity Cafe", location: "Capitol Hill, Seattle", timeZone: "America/Los_Angeles" } } },
    { name: "business", request: { path: "/v1/partner/business", token: partner("owner-1") } },
    { name: "program before one is published", request: { path: "/v1/partner/program", token: partner("owner-1") } },
    { name: "publish impact before a card", request: { path: "/v1/partner/program/publish-impact", token: partner("owner-1") } },
    { name: "publish: too few punches", request: { method: "POST", path: "/v1/partner/program/versions", token: partner("owner-1"), json: { requiredPunches: 2, rewardDescription: "Drink", theme } } },
    { name: "publish: unknown punch shape", request: { method: "POST", path: "/v1/partner/program/versions", token: partner("owner-1"), json: { requiredPunches: 5, rewardDescription: "Drink", theme: { ...theme, punch: "moon" } } } },
    { name: "publish: bad colour", request: { method: "POST", path: "/v1/partner/program/versions", token: partner("owner-1"), json: { requiredPunches: 5, rewardDescription: "Drink", theme: { ...theme, lightInk: "red" } } } },
    { name: "publish", request: { method: "POST", path: "/v1/partner/program/versions", token: partner("owner-1"), json: { requiredPunches: 3, rewardDescription: "One drink", theme, minMinutesBetweenStamps: null } } },
    { name: "program", request: { path: "/v1/partner/program", token: partner("owner-1") } },
    { name: "publish impact", request: { path: "/v1/partner/program/publish-impact", token: partner("owner-1") } },
    { name: "program versions", request: { path: "/v1/partner/program/versions", token: partner("owner-1") } },
    { name: "image: unknown kind", request: { method: "POST", path: "/v1/partner/images?kind=banner", token: partner("owner-1"), raw: Buffer.from("x"), headers: { "content-type": "image/png" } } },
    { name: "image: not an image type", request: { method: "POST", path: "/v1/partner/images?kind=logo", token: partner("owner-1"), raw: "hello", headers: { "content-type": "text/plain" } } },
    { name: "image: not really a PNG", request: { method: "POST", path: "/v1/partner/images?kind=logo", token: partner("owner-1"), raw: Buffer.from("not a png"), headers: { "content-type": "image/png" } } },
    { name: "stands before any", request: { path: "/v1/partner/stands", token: partner("owner-1") } },
    { name: "dev: allocate a stand", request: { method: "POST", path: "/v1/dev/stands", token: partner("owner-1"), json: { tagUid: STAND } } },
    { name: "dev: allocate it twice", request: { method: "POST", path: "/v1/dev/stands", token: partner("owner-1"), json: { tagUid: STAND } } },
    { name: "open pairing", request: { method: "POST", path: "/v1/partner/stands/pairing", token: partner("owner-1") } },
    { name: "stands while pairing", request: { path: "/v1/partner/stands", token: partner("owner-1") } },

    // The website (/v1/web) and places
    { name: "web: owner's tap links the stand", request: { method: "POST", path: "/v1/web/taps", browser: "owner", json: { picc: `${STAND}.1`, cmac: "dev" } } },
    { name: "stands after linking", request: { path: "/v1/partner/stands", token: partner("owner-1") } },
    { name: "web: tap without a signature", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: `${STAND}.2` } } },
    { name: "web: first stamp", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: `${STAND}.2`, cmac: "dev" } } },
    { name: "web: same link again", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: `${STAND}.2`, cmac: "dev" } } },
    { name: "web: older link", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: `${STAND}.1`, cmac: "dev" } } },
    { name: "web: unknown stand", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: "04FFFFFFFFFFFF.5", cmac: "dev" } } },
    { name: "web: second stamp", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: `${STAND}.3`, cmac: "dev" } } },
    { name: "web: third stamp fills the card", request: { method: "POST", path: "/v1/web/taps", browser: "diner", json: { picc: `${STAND}.4`, cmac: "dev" } } },
    {
        name: "web: my cards", request: { path: "/v1/web/me/cards", browser: "diner" },
        save: (saved, body) => { saved.rewardId = body?.cards?.[0]?.rewardsAvailable?.[0]?.rewardId; },
    },
    { name: "web: one card", request: (saved) => ({ path: `/v1/web/me/cards/${saved.businessId}`, browser: "diner" }) },
    { name: "web: a card I don't have", request: { path: "/v1/web/me/cards/00000000-0000-4000-8000-000000000000", browser: "diner" } },
    { name: "web: my cards, new browser", request: { path: "/v1/web/me/cards", browser: "stranger" } },
    { name: "web: order cards", request: (saved) => ({ method: "PUT", path: "/v1/web/me/cards/order", browser: "diner", json: { businessIds: [saved.businessId] } }) },
    { name: "web: order cards, bad body", request: { method: "PUT", path: "/v1/web/me/cards/order", browser: "diner", json: { businessIds: "x" } } },
    {
        name: "web: start redeeming", request: (saved) => ({ method: "POST", path: "/v1/web/redeem-intents", browser: "diner", json: { rewardId: saved.rewardId } }),
        save: (saved, body) => { saved.intentId = body?.intentId ?? body?.id; },
    },
    { name: "web: redeem window", request: (saved) => ({ path: `/v1/web/redeem-intents/${saved.intentId}`, browser: "diner" }) },
    { name: "web: cancel redeeming", request: (saved) => ({ method: "DELETE", path: `/v1/web/redeem-intents/${saved.intentId}`, browser: "diner" }) },
    { name: "web: redeem someone else's reward", request: (saved) => ({ method: "POST", path: "/v1/web/redeem-intents", browser: "stranger", json: { rewardId: saved.rewardId } }) },
    { name: "web: profile while a guest", request: { method: "PUT", path: "/v1/web/me/profile", browser: "diner", json: { name: "Pat" } } },
    { name: "web: email code, bad address", request: { method: "POST", path: "/v1/web/email/start", browser: "diner", json: { email: "nope" } } },
    { name: "web: CORS on a tap", request: { method: "POST", path: "/v1/web/taps", browser: "stranger", headers: { origin: ORIGIN }, json: { picc: `${STAND}.4`, cmac: "dev" } } },
    { name: "places", request: { path: "/v1/places" } },
    { name: "places search", request: { path: "/v1/places?query=parity" } },
    { name: "place", request: (saved) => ({ path: `/v1/places/${saved.businessId}` }) },
    { name: "place that doesn't exist", request: { path: "/v1/places/00000000-0000-4000-8000-000000000000" } },
    { name: "place with a bad ID", request: { path: "/v1/places/not-an-id" } },
    { name: "dashboard", request: { path: "/v1/partner/dashboard?from=2026-01-01T00:00:00Z&to=2099-01-01T00:00:00Z", token: partner("owner-1") } },
    { name: "dashboard without a range", request: { path: "/v1/partner/dashboard", token: partner("owner-1") } },
    { name: "dashboard: reversed range", request: { path: "/v1/partner/dashboard?from=2026-12-02T00:00:00Z&to=2026-12-01T00:00:00Z", token: partner("owner-1") } },
    { name: "notifications", request: { path: "/v1/partner/notifications", token: partner("owner-1") } },
    { name: "notifications: bad limit", request: { path: "/v1/partner/notifications?limit=0", token: partner("owner-1") } },
    { name: "activity", request: { path: "/v1/partner/activity?from=2026-01-01T00:00:00Z&to=2099-01-01T00:00:00Z", token: partner("owner-1") } },
    { name: "close pairing", request: { method: "DELETE", path: "/v1/partner/stands/pairing", token: partner("owner-1") } },
    { name: "web: sign out", request: { method: "POST", path: "/v1/web/sign-out", browser: "diner" } },

    // The iPhone app's chip cards (/api/v1, prototype mode) and Apple Wallet (/wallet/v1)
    {
        name: "native: guest session", request: { method: "POST", path: "/api/v1/prototype/session" },
        save: (saved, body) => { saved.guest = body?.token; },
    },
    { name: "native: guest session with a body", request: { method: "POST", path: "/api/v1/prototype/session", json: {} } },
    { name: "native: cards without a token", request: { path: "/api/v1/cards" } },
    { name: "native: guest's cards", request: { path: "/api/v1/cards", token: (saved) => saved.guest } },
    { name: "native: tap without a request ID", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: chipLink(1) } } },
    { name: "native: tap a link that isn't a chip", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: "https://example.com/menu", requestId: requestId(1) } } },
    { name: "native: tap that fails verification", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: `${BASE}/tagtt?e=ff`, requestId: requestId(2) } } },
    { name: "native: first stamp", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: chipLink(10), requestId: requestId(3) } } },
    { name: "native: same request again", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: chipLink(10), requestId: requestId(3) } } },
    { name: "native: replayed link", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: chipLink(10), requestId: requestId(4) } } },
    { name: "native: second stamp", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: chipLink(11), requestId: requestId(5) } } },
    { name: "native: third stamp earns a reward", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.guest, json: { url: chipLink(12), requestId: requestId(6) } } },
    {
        name: "native: guest's cards after stamps", request: { path: "/api/v1/cards", token: (saved) => saved.guest },
        save: (saved, body) => { saved.nativeCardId = body?.cards?.[0]?.id; },
    },
    { name: "native: resume the guest session", request: { method: "POST", path: "/api/v1/prototype/session", headers: {}, token: (saved) => saved.guest } },
    { name: "native: sign up, short password", request: { method: "POST", path: "/api/v1/accounts", json: { username: "parity", password: "short" } } },
    {
        name: "native: sign up", request: { method: "POST", path: "/api/v1/accounts", json: { username: "parity-user", password: "parity-fixture-password" } },
        save: (saved, body) => { saved.account = body?.token; },
    },
    { name: "native: sign up, name taken", request: { method: "POST", path: "/api/v1/accounts", json: { username: "parity-user", password: "parity-fixture-password" } } },
    { name: "native: sign in, wrong password", request: { method: "POST", path: "/api/v1/sessions", json: { username: "parity-user", password: "wrong-password-here" } } },
    { name: "native: sign in", request: { method: "POST", path: "/api/v1/sessions", json: { username: "parity-user", password: "parity-fixture-password" } } },
    {
        name: "native: account's first stamp", request: { method: "POST", path: "/api/v1/taps", token: (saved) => saved.account, json: { url: chipLink(20), requestId: requestId(7) } },
        save: (saved, body) => { saved.accountCardId = body?.card?.id; },
    },
    { name: "native: account's Wallet pass", request: (saved) => ({ path: `/api/v1/cards/${saved.accountCardId}/pass`, token: (s) => s.account }) },
    { name: "native: someone else's pass", request: (saved) => ({ path: `/api/v1/cards/${saved.accountCardId}/pass`, token: (s) => s.guest }) },
    { name: "native: use a reward", request: (saved) => ({ method: "POST", path: "/api/v1/redemptions", token: (s) => s.guest, json: { url: chipLink(13), requestId: requestId(8), cardId: saved.nativeCardId } }) },
    { name: "native: use a reward, same request again", request: (saved) => ({ method: "POST", path: "/api/v1/redemptions", token: (s) => s.guest, json: { url: chipLink(13), requestId: requestId(8), cardId: saved.nativeCardId } }) },
    { name: "app: account cards without a token", request: { path: "/v1/customer/cards" } },
    { name: "app: account cards", request: { path: "/v1/customer/cards", token: (saved) => saved.tokens["customer:diner-1"] } },
    { name: "wallet: diagnostics", request: { method: "POST", path: "/wallet/v1/log", json: { logs: ["parity"] } } },
    { name: "wallet: bad diagnostics", request: { method: "POST", path: "/wallet/v1/log", json: { logs: [1] } } },
    { name: "wallet: pass without its token", request: { path: "/wallet/v1/passes/pass.com.example.parity/whatever" } },
    { name: "wallet: changes for an unknown device", request: { path: "/wallet/v1/devices/device-1/registrations/pass.com.example.parity" } },
    { name: "native: sign out", request: { method: "DELETE", path: "/api/v1/session", token: (saved) => saved.account } },
    { name: "native: cards after signing out", request: { path: "/api/v1/cards", token: (saved) => saved.account } },
];

// --- Run -------------------------------------------------------------------------------------------------------

function show(value) {
    return JSON.stringify(value, null, 2).split("\n").map((line) => `      ${line}`).join("\n");
}

/** Deletes a field such as `card.punch`, or `cards.*.punch` in every item of a list. */
function drop(value, field) {
    const [head, ...rest] = field.split(".");
    if (!value || typeof value !== "object") return;
    const targets = head === "*" ? (Array.isArray(value) ? value : []) : [value];
    for (const target of targets) {
        if (head === "*") { if (rest.length) drop(target, rest.join(".")); continue; }
        if (!rest.length) delete target[head];
        else drop(target[head], rest.join("."));
    }
}

async function main() {
    for (const key of ["PGHOST", "PGUSER"]) if (!process.env[key]) throw new Error(`Set ${key} (and PGPASSWORD, PGPORT, PGSSLMODE=disable) for a throwaway PostgreSQL.`);
    if (!existsSync(dotnetDll)) throw new Error(`Build the .NET api first (cd services/api-dotnet && dotnet build -c Release), or set PARITY_DOTNET_DLL. Missing: ${dotnetDll}`);

    // Both servers sign and accept tokens with services/api/.dev/signing-key.json in AUTH_MODE=dev.
    const signer = await devSigner({ persist: true });
    const tokens = {
        "partner:owner-1": await signer.sign("partner", "owner-1", "1h"),
        "customer:diner-1": await signer.sign("customer", "diner-1", "1h"),
    };

    await Promise.all([freshDatabase("joeyy_parity_node"), freshDatabase("joeyy_parity_dotnet")]);
    const verifier = await stubVerifier();
    const certs = certificates();
    const base = {};
    for (const [key, value] of Object.entries(process.env)) {
        // The servers get only what they need, so a developer's own settings can't change the result.
        if (/^(PATH|Path|HOME|USERPROFILE|SystemRoot|windir|ComSpec|TEMP|TMP|APPDATA|LOCALAPPDATA|ProgramData|ProgramFiles|DOTNET_.*|PG(HOST|PORT|USER|PASSWORD|SSLMODE))$/.test(key)) base[key] = value;
    }
    Object.assign(base, certs, {
        AUTH_MODE: "dev", SIGN_IN_METHODS: "email", TAG_MODE: "dev", WEB_ROUTES: "1", WEB_ORIGINS: ORIGIN,
        IMAGE_STORE: "local", IMAGE_DIRECTORY: path.join(work, "images"), IMAGE_CLEANUP: "off",
        NATIVE_NFC_ENABLED: "1", NATIVE_PROTOTYPE_MODE: "1", PUBLIC_BASE_URL: BASE, SDM_BACKEND_URL: verifier.url,
        NATIVE_NFC_KEY_MODE: "factory-test", FACTORY_KEY_TEST: "1", PASS_TYPE_ID: "pass.com.example.parity", TEAM_ID: "TEAMTEST01",
        LOG_LEVEL: "warn", DOTNET_CLI_TELEMETRY_OPTOUT: "1",
    });

    const servers = [];
    try {
        servers.push(await start("node", process.execPath, ["src/server.ts"], nodeDir, { ...base, PGDATABASE: "joeyy_parity_node" }));
        servers.push(await start("dotnet", process.env.DOTNET_HOST_PATH ?? "dotnet", [dotnetDll], dotnetProject, { ...base, PGDATABASE: "joeyy_parity_dotnet" }));
        const [node, dotnet] = servers.map((server) => Object.assign(new Side(server), { saved: { tokens } }));
        let differ = 0, known = 0;
        const stale = new Set(KNOWN);
        for (const step of steps) {
            const a = await node.send(step);
            const b = await dotnet.send(step);
            const rules = KNOWN.filter((rule) => rule.steps instanceof RegExp ? rule.steps.test(step.name) : rule.steps.includes(step.name));
            const same = JSON.stringify(a) === JSON.stringify(b);
            const whole = rules.find((rule) => !rule.drop);
            for (const rule of rules.filter((rule) => rule.drop)) for (const field of rule.drop) { drop(a.body, field); drop(b.body, field); }
            const sameAfterDrops = JSON.stringify(a) === JSON.stringify(b);
            const used = rules.filter((rule) => (rule.drop ? !same && sameAfterDrops : !sameAfterDrops));
            for (const rule of used) stale.delete(rule);
            if (same) {
                console.log(`  ✓ ${step.name} (${a.status})`);
            } else if (sameAfterDrops || whole) {
                known++;
                console.log(`  ~ ${step.name} (differs on purpose: ${used.map((rule) => rule.why).join("; ")})`);
            } else {
                differ++;
                const note = rules.length ? ` (even after leaving out ${rules.flatMap((rule) => rule.drop ?? []).join(", ")})` : "";
                console.log(`  ✗ ${step.name}${note}\n    Node:\n${show(a)}\n    .NET:\n${show(b)}`);
            }
        }
        for (const rule of stale) console.log(`  ! No request differs any more because ${rule.why}. Remove it from KNOWN in scripts/parity.mjs.`);
        console.log(`\n${steps.length} requests: ${steps.length - differ - known} match, ${known} differ on purpose, ${differ} differ.`);
        if (differ || stale.size) process.exitCode = 1;
    } finally {
        for (const server of servers) server.child.kill();
        verifier.server.close();
        if (process.exitCode && process.env.PARITY_KEEP_LOGS !== "1") {
            for (const server of servers) console.log(`\n--- ${server.label} log (last lines) ---\n${readFileSync(server.log, "utf8").slice(-3000)}`);
        }
        await new Promise((resolve) => setTimeout(resolve, 500));
        await Promise.all(["joeyy_parity_node", "joeyy_parity_dotnet"].map((name) => dropDatabase(name).catch(() => {})));
        if (process.env.PARITY_KEEP_LOGS === "1") console.log(`Logs kept in ${work}`);
        else rmSync(work, { recursive: true, force: true });
    }
}

await main();
