import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, before, beforeEach, describe, test } from "node:test";
import type pg from "pg";
import { buildApp } from "../src/app.ts";
import { tagVerifier } from "../src/tags.ts";
import { walletFromEnv, type PushResult, type WalletConfig } from "../src/wallet/pass.ts";
import { WebWallet } from "../src/wallet/service.ts";
import { asPartner, Browser, businessWithStand, setUp, TEST_WEB_ORIGIN, type TestContext } from "./helpers.ts";

// Apple Wallet passes for the website's cards (/v1/web/cards/:id/wallet, /v1/web/passkit).
// A self-signed certificate stands in for Apple's: it signs passes the same way.

const PASS_TYPE = "pass.com.joeyy.test";
let ctx: TestContext;
let walletCtx: TestContext;
let wallet: WebWallet;
let config: WalletConfig;
let pem: { cert: string; key: string };
const pushes: string[] = [];
let pushStatus: PushResult = { status: 200 };
/** What a push does; tests swap it to make Apple slow or picky. */
let pushWith: (token: string) => Promise<PushResult> = async (token) => {
    pushes.push(token);
    return pushStatus;
};
const quiet = { warn: () => {}, error: () => {} };

/** A push token as Apple makes them: hex. */
const token = (n: number) => n.toString(16).padStart(64, "a");

function selfSigned() {
    const dir = mkdtempSync(path.join(tmpdir(), "joeyy-wallet-"));
    const key = path.join(dir, "key.pem");
    const cert = path.join(dir, "cert.pem");
    execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert, "-days", "2", "-subj", "/CN=JOEYY test pass"], {
        stdio: "ignore",
    });
    return { cert: readFileSync(cert, "utf8"), key: readFileSync(key, "utf8") };
}

const env = (overrides: Record<string, string | undefined> = {}) => ({
    WALLET_PASS_TYPE_ID: PASS_TYPE,
    WALLET_TEAM_ID: "ABCDE12345",
    WALLET_SIGNER_CERT: Buffer.from(pem.cert).toString("base64"),
    WALLET_SIGNER_KEY: pem.key,
    WALLET_WWDR_CERT: pem.cert,
    PUBLIC_BASE_URL: "https://joeyy.test/",
    ...overrides,
});

before(async () => {
    pem = selfSigned();
    ctx = await setUp();
    config = walletFromEnv(env()) as WalletConfig;
    wallet = new WebWallet(ctx.pool, config, { push: (pushToken) => pushWith(pushToken), logger: quiet });
    const app = buildApp({
        pool: ctx.pool,
        auth: ctx.signer.config,
        images: ctx.images,
        signIn: ctx.signInOptions,
        tags: tagVerifier("dev"),
        webOrigins: [TEST_WEB_ORIGIN],
        devRoutes: true,
        wallet,
    });
    await app.ready();
    wallet.logger = quiet;
    walletCtx = { ...ctx, app };
});
after(async () => {
    await wallet?.idle();
    await walletCtx?.app.close();
    await ctx?.close();
});
beforeEach(async () => {
    await wallet.idle();
    pushStatus = { status: 200 };
    pushWith = async (pushToken) => {
        pushes.push(pushToken);
        return pushStatus;
    };
});

let counter = 100;
const next = () => ++counter;

const sleep = (ms: number) => new Promise((done) => setTimeout(done, ms));

/**
 * A second WebWallet on the same database whose queries stop at the first one containing `pausedAt`
 * until `resume`, to line up races. Queries matching `fails` throw instead.
 */
function steppedWallet(pausedAt?: string, fails?: (sql: string, params?: unknown[]) => boolean) {
    let paused!: () => void;
    let resume!: () => void;
    const reached = new Promise<void>((done) => (paused = done));
    const gate = new Promise<void>((done) => (resume = done));
    const query = async (run: (sql: string, params?: unknown[]) => Promise<pg.QueryResult>, sql: string, params?: unknown[]) => {
        if (fails?.(sql, params)) throw new Error("broken pass");
        if (pausedAt && sql.includes(pausedAt)) {
            paused();
            await gate;
        }
        return run(sql, params);
    };
    const pool = {
        query: (sql: string, params?: unknown[]) => query((...args) => walletCtx.pool.query(...args), sql, params),
        connect: async () => {
            const client = await walletCtx.pool.connect();
            return { query: (sql: string, params?: unknown[]) => query((...args) => client.query(...args), sql, params), release: () => client.release() };
        },
    } as unknown as pg.Pool;
    return { wallet: new WebWallet(pool, config, { push: (pushToken) => pushWith(pushToken), logger: quiet }), reached, resume };
}

/** Lets the worker finish everything a request started. */
async function settle() {
    await wallet.idle();
    await wallet.kick();
}

const apple = (method: "GET" | "POST" | "DELETE", route: string, secret: string, body?: object, headers: Record<string, string> = {}) =>
    walletCtx.app.inject({
        method,
        url: `/v1/web/passkit/v1${route}`,
        headers: { authorization: `ApplePass ${secret}`, ...headers },
        ...(body ? { payload: body } : {}),
    });

/** Downloads a pass the way Safari does: a plain GET with the browser's cookie. */
const downloadPass = (browser: Browser, url: string) => walletCtx.app.inject({ method: "GET", url, headers: { cookie: `joeyy_web=${browser.cookie}` } });

/** A diner with a stamp at a new business, and their pass downloaded. */
async function dinerWithPass(owner: string) {
    const { tagUid, businessId } = await businessWithStand(walletCtx, owner, 5);
    const browser = new Browser(walletCtx);
    const tapped = await browser.tap(tagUid, next());
    const url = (await browser.call("POST", `/v1/web/cards/${tapped.body.state.card.cardId}/wallet`, { platform: "apple" })).body.url as string;
    assert.equal((await downloadPass(browser, url)).statusCode, 200);
    const serial = url.match(/([0-9a-f-]{36})/)![1]!;
    const secret = (await walletCtx.pool.query<{ auth_token: string }>("SELECT auth_token FROM web_wallet_passes WHERE serial = $1", [serial])).rows[0]!
        .auth_token;
    const register = (device: string, pushToken: string) => apple("POST", `/devices/${device}/registrations/${PASS_TYPE}/${serial}`, secret, { pushToken });
    return { tagUid, businessId: businessId as string, browser, url, serial, secret, register };
}

test("Wallet settings: off without a pass type, and all or nothing with one", () => {
    assert.equal(walletFromEnv({}), undefined);
    assert.throws(() => walletFromEnv(env({ WALLET_SIGNER_KEY: undefined })), /WALLET_SIGNER_KEY/);
    assert.throws(() => walletFromEnv(env({ PUBLIC_BASE_URL: "http://joeyy.test" })), /https/);
    assert.throws(() => walletFromEnv(env({ WALLET_TEAM_ID: "short" })), /10-character/);
    assert.throws(() => walletFromEnv(env({ WALLET_SIGNER_KEY: selfSigned().key })), /don't match/);
    const config = walletFromEnv(env())!;
    assert.equal(config.publicBaseURL, "https://joeyy.test");
    assert.ok(config.signerCert.toString().startsWith("-----BEGIN CERTIFICATE"));
    assert.ok(config.certificateExpires! > new Date());
});

describe("Apple Wallet", () => {
    test("without Wallet set up, the button gets no link", async () => {
        const { tagUid } = await businessWithStand(ctx, "owner-nowallet", 5);
        const browser = new Browser(ctx);
        const tapped = await browser.tap(tagUid, next());
        const answer = await browser.call("POST", `/v1/web/cards/${tapped.body.state.card.cardId}/wallet`, { platform: "apple" });
        assert.deepEqual(answer.body, { url: "" });
    });

    test("a diner adds their card, Wallet registers it, and a stamp pushes the update", async () => {
        pushes.length = 0;
        const { tagUid } = await businessWithStand(walletCtx, "owner-wallet", 5);
        const browser = new Browser(walletCtx);
        const tapped = await browser.tap(tagUid, next());
        const cardId = tapped.body.state.card.cardId as string;
        assert.equal(tapped.body.state.walletPass, undefined);

        assert.deepEqual((await browser.call("POST", `/v1/web/cards/${cardId}/wallet`, { platform: "google" })).body, { url: "" });
        assert.equal((await browser.call("POST", `/v1/web/cards/${cardId}/wallet`, { platform: "other" })).status, 400);
        const added = await browser.call("POST", `/v1/web/cards/${cardId}/wallet`, { platform: "apple" });
        const url = added.body.url as string;
        assert.match(url, /^\/v1\/web\/wallet\/[0-9a-f-]{36}\.pkpass$/);
        // Asking again gives the same pass.
        assert.equal((await browser.call("POST", `/v1/web/cards/${cardId}/wallet`, { platform: "apple" })).body.url, url);
        // Another browser can't ask for this card's pass, or download it.
        assert.equal((await new Browser(walletCtx).call("POST", `/v1/web/cards/${cardId}/wallet`, { platform: "apple" })).status, 404);
        assert.equal((await new Browser(walletCtx).call("GET", url)).status, 404);

        const download = await walletCtx.app.inject({ method: "GET", url, headers: { cookie: `joeyy_web=${browser.cookie}` } });
        assert.equal(download.statusCode, 200);
        assert.equal(download.headers["content-type"], "application/vnd.apple.pkpass");
        assert.equal(download.headers["cache-control"], "no-store");
        assert.equal(download.rawPayload.subarray(0, 2).toString(), "PK", "a .pkpass is a zip");

        const serial = url.match(/([0-9a-f-]{36})/)![1]!;
        const row = await walletCtx.pool.query<{ auth_token: string; shown: string }>("SELECT auth_token, shown FROM web_wallet_passes WHERE serial = $1", [serial]);
        const { auth_token: secret } = row.rows[0]!;
        assert.equal(JSON.parse(row.rows[0]!.shown).punches, 1);

        // Downloaded but not registered: the diner may have cancelled Safari's preview, so the page
        // still offers Add to Wallet (Wallet always registers a pass it really adds).
        assert.equal((await browser.call("GET", "/v1/web/me/cards")).body.cards[0].walletPass, undefined);

        // Wallet registers the device; a wrong secret, pass type or token is refused.
        const registration = `/devices/device-1/registrations/${PASS_TYPE}/${serial}`;
        assert.equal((await apple("POST", registration, "0".repeat(48), { pushToken: token(1) })).statusCode, 401);
        assert.equal((await apple("POST", `/devices/device-1/registrations/pass.other/${serial}`, secret, { pushToken: token(1) })).statusCode, 401);
        assert.equal((await apple("POST", registration, secret, {})).statusCode, 400);
        assert.equal((await apple("POST", registration, secret, { pushToken: "push-1/../x" })).statusCode, 400, "tokens are hex");
        assert.equal((await apple("POST", registration, secret, { pushToken: token(1) })).statusCode, 201);
        assert.equal((await apple("POST", registration, secret, { pushToken: token(1) })).statusCode, 200);
        assert.deepEqual((await browser.call("GET", "/v1/web/me/cards")).body.cards[0].walletPass, { outOfDate: false, autoUpdates: true });
        await settle();
        assert.deepEqual(pushes, [token(1)], "a new registration gets one push, so Wallet checks for anything newer");
        pushes.length = 0;

        const list = await apple("GET", `/devices/device-1/registrations/${PASS_TYPE}`, secret);
        assert.equal(list.statusCode, 200);
        assert.deepEqual(list.json().serialNumbers, [serial]);
        const since = list.json().lastUpdated as string;
        assert.equal((await apple("GET", `/devices/device-1/registrations/${PASS_TYPE}?passesUpdatedSince=${since}`, secret)).statusCode, 204);
        assert.equal((await apple("GET", `/devices/unknown/registrations/${PASS_TYPE}`, secret)).statusCode, 404);

        // A stamp changes the pass: one push, then Wallet sees it changed and downloads it.
        await browser.tap(tagUid, next());
        await settle();
        assert.deepEqual(pushes, [token(1)]);
        const changed = await apple("GET", `/devices/device-1/registrations/${PASS_TYPE}?passesUpdatedSince=${since}`, secret);
        assert.deepEqual(changed.json().serialNumbers, [serial]);
        const fresh = await apple("GET", `/passes/${PASS_TYPE}/${serial}`, secret);
        assert.equal(fresh.statusCode, 200);
        assert.equal(fresh.rawPayload.subarray(0, 2).toString(), "PK");
        assert.equal(fresh.headers["cache-control"], "no-store");
        const lastModified = fresh.headers["last-modified"] as string;
        const etag = fresh.headers.etag as string;
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${serial}`, secret, undefined, { "if-modified-since": lastModified })).statusCode, 304);
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${serial}`, secret, undefined, { "if-none-match": etag })).statusCode, 304);
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${serial}`, "f".repeat(48))).statusCode, 401);

        // A replay changes nothing on the pass, so nothing is pushed.
        await browser.tap(tagUid, counter);
        await settle();
        assert.equal(pushes.length, 1);

        // Apple says the device dropped the pass: it's no longer pushed to.
        pushStatus = { status: 410 };
        await browser.tap(tagUid, next());
        await settle();
        assert.equal(pushes.length, 2);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_registrations WHERE serial = $1", [serial])).rowCount, 0);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_devices WHERE device_id = 'device-1'")).rowCount, 0);
        pushStatus = { status: 200 };

        // A push Apple doesn't accept stays queued, waits, and is sent by a later flush.
        assert.equal((await apple("POST", registration, secret, { pushToken: token(3) })).statusCode, 201);
        await settle();
        pushStatus = { status: 503 };
        await browser.tap(tagUid, next());
        await settle();
        const job = (await walletCtx.pool.query<{ attempts: number; waits: boolean }>(
            "SELECT attempts, next_attempt > now() AS waits FROM web_wallet_jobs WHERE device_id = 'device-1'",
        )).rows[0];
        assert.deepEqual(job, { attempts: 1, waits: true });
        assert.deepEqual(await wallet.flush(), { sent: 0, failed: 0 }, "not due yet");
        pushStatus = { status: 200 };
        await walletCtx.pool.query("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = 'device-1'");
        assert.deepEqual(await wallet.flush(), { sent: 1, failed: 0 });
        assert.equal(pushes.at(-1), token(3));
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_jobs WHERE device_id = 'device-1'")).rowCount, 0);

        // Unregistering works with the secret, and forgets the device once it holds no passes.
        assert.equal((await apple("DELETE", registration, secret)).statusCode, 200);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_registrations WHERE serial = $1", [serial])).rowCount, 0);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_devices WHERE device_id = 'device-1'")).rowCount, 0);
    });

    test("a slow or unreachable Apple never holds up stamps", async () => {
        // Two diners, each with a pass on their own phone.
        const one = await dinerWithPass("owner-slow-1");
        const two = await dinerWithPass("owner-slow-2");
        assert.equal((await one.register("slow-1", token(11))).statusCode, 201);
        assert.equal((await two.register("slow-2", token(12))).statusCode, 201);
        await settle();

        // Apple stops answering.
        let release!: () => void;
        const stuck = new Promise<void>((done) => (release = done));
        let waiting = 0;
        pushWith = async (pushToken) => {
            waiting++;
            await stuck;
            pushes.push(pushToken);
            return { status: 200 };
        };
        try {
            await one.browser.tap(one.tagUid, next());
            for (let i = 0; i < 100 && waiting === 0; i++) await new Promise((done) => setTimeout(done, 10));
            assert.equal(waiting, 1, "a push to Apple is in flight");

            // Meanwhile both diners tap, each answered straight away and stamped.
            const started = Date.now();
            assert.equal((await one.browser.tap(one.tagUid, next())).body.outcome, "stamped");
            assert.equal((await two.browser.tap(two.tagUid, next())).body.outcome, "stamped");
            // And a burst of other taps, more than the pool's 4 connections, all get answers. (Sent all
            // at once on one stand they can arrive out of order, making an earlier counter a replay.)
            const burst = await Promise.all(Array.from({ length: 15 }, () => new Browser(walletCtx).tap(two.tagUid, next())));
            assert.ok(burst.every((answer) => answer.status === 200 && ["stamped", "replayed"].includes(answer.body.outcome)));
            assert.ok(Date.now() - started < 2000, `taps took ${Date.now() - started} ms while Apple hung`);
        } finally {
            release();
        }
        await settle();
        // Once Apple answers, both phones hear about their stamps.
        assert.ok(pushes.includes(token(11)));
        assert.ok(pushes.includes(token(12)));
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_jobs WHERE device_id IN ('slow-1', 'slow-2')")).rowCount, 0);
    });

    test("a business renaming itself or changing its card updates passes, never answered with 304", async () => {
        const diner = await dinerWithPass("owner-rename");
        assert.equal((await diner.register("rename-1", token(21))).statusCode, 201);
        await settle();
        const first = await apple("GET", `/passes/${PASS_TYPE}/${diner.serial}`, diner.secret);
        const before = first.headers["last-modified"] as string;
        pushes.length = 0;

        // The owner renames the place: the pass is pushed and downloads again.
        await asPartner(walletCtx, "owner-rename", "PUT", "/v1/partner/business", { name: "Cafe renamed", location: "Seattle" });
        await settle();
        assert.deepEqual(pushes, [token(21)]);
        const renamed = await apple("GET", `/passes/${PASS_TYPE}/${diner.serial}`, diner.secret, undefined, { "if-modified-since": before });
        assert.equal(renamed.statusCode, 200);
        const shown = (await walletCtx.pool.query<{ shown: string }>("SELECT shown FROM web_wallet_passes WHERE serial = $1", [diner.serial])).rows[0]!;
        assert.equal(JSON.parse(shown.shown).name, "Cafe renamed");

        // Even a change nothing marked (made straight in the database) is noticed when Wallet asks.
        const marked = renamed.headers["last-modified"] as string;
        await walletCtx.pool.query("UPDATE businesses SET location = 'Tacoma' WHERE id = $1", [diner.businessId]);
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${diner.serial}`, diner.secret, undefined, { "if-modified-since": marked })).statusCode, 200);
    });

    test("two changes in the same second still give a newer Last-Modified", async () => {
        const diner = await dinerWithPass("owner-second");
        assert.equal((await diner.register("second-1", token(31))).statusCode, 201);
        await diner.browser.tap(diner.tagUid, next());
        await settle();
        const first = (await apple("GET", `/passes/${PASS_TYPE}/${diner.serial}`, diner.secret)).headers["last-modified"] as string;
        await diner.browser.tap(diner.tagUid, next());
        await settle();
        const second = await apple("GET", `/passes/${PASS_TYPE}/${diner.serial}`, diner.secret, undefined, { "if-modified-since": first });
        assert.equal(second.statusCode, 200);
        assert.ok(Date.parse(second.headers["last-modified"] as string) > Date.parse(first));
    });

    test("a stamp between downloading a pass and Wallet registering it still reaches the phone", async () => {
        const diner = await dinerWithPass("owner-catchup");
        // Stamped before any device registered: nothing to push to yet.
        await diner.browser.tap(diner.tagUid, next());
        await settle();
        pushes.length = 0;
        assert.equal((await diner.register("catchup-1", token(41))).statusCode, 201);
        await settle();
        assert.deepEqual(pushes, [token(41)], "the new registration gets a push");
        // Wallet then lists the device's passes and downloads this one: it has the missed stamp.
        assert.deepEqual((await apple("GET", `/devices/catchup-1/registrations/${PASS_TYPE}`, diner.secret)).json().serialNumbers, [diner.serial]);
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${diner.serial}`, diner.secret)).statusCode, 200);
        const shown = (await walletCtx.pool.query<{ shown: string }>("SELECT shown FROM web_wallet_passes WHERE serial = $1", [diner.serial])).rows[0]!;
        assert.equal(JSON.parse(shown.shown).punches, 2);
    });

    test("a stamp that commits while Wallet registers the pass still reaches the phone", async () => {
        const diner = await dinerWithPass("owner-race");
        const { customer_id: customerId } = (await walletCtx.pool.query<{ customer_id: string }>("SELECT customer_id FROM web_wallet_passes WHERE serial = $1", [
            diner.serial,
        ])).rows[0]!;
        // A tap's transaction: the stamp is written and the pass marked, but not committed yet.
        const tap = await walletCtx.pool.connect();
        try {
            await tap.query("BEGIN");
            await tap.query("UPDATE cards SET punches = punches + 1 WHERE customer_id = $1", [customerId]);
            await wallet.markChanged(tap, { customerIds: [customerId] });
            // Meanwhile Wallet registers the pass, and the worker runs.
            const registered = diner.register("race-1", token(45));
            await new Promise((done) => setTimeout(done, 100));
            pushes.length = 0;
            await tap.query("COMMIT");
            assert.equal((await registered).statusCode, 201);
        } finally {
            tap.release();
        }
        await settle();
        await settle();
        // The stamp's change was published after it committed, so the pass shows it.
        const shown = (await walletCtx.pool.query<{ shown: string }>("SELECT shown FROM web_wallet_passes WHERE serial = $1", [diner.serial])).rows[0]!;
        assert.equal(JSON.parse(shown.shown).punches, 2);
        assert.ok(pushes.includes(token(45)));
    });

    test("a device's newest push token is used, and a dead token removes the device", async () => {
        const diner = await dinerWithPass("owner-token");
        assert.equal((await diner.register("token-1", token(51))).statusCode, 201);
        assert.equal((await diner.register("token-1", token(52))).statusCode, 200);
        await settle();
        pushes.length = 0;
        await diner.browser.tap(diner.tagUid, next());
        await settle();
        assert.deepEqual(pushes, [token(52)]);

        pushStatus = { status: 400, reason: "BadDeviceToken" };
        await diner.browser.tap(diner.tagUid, next());
        await settle();
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_devices WHERE device_id = 'token-1'")).rowCount, 0);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_registrations WHERE device_id = 'token-1'")).rowCount, 0);
    });

    test("two servers flushing at once send each push once", async () => {
        const diner = await dinerWithPass("owner-twoservers");
        assert.equal((await diner.register("two-1", token(61))).statusCode, 201);
        await settle();
        const other = new WebWallet(walletCtx.pool, config, { push: (pushToken) => pushWith(pushToken), logger: quiet });
        // Apple is down for the first try, so the job stays queued.
        pushStatus = { status: 503 };
        await diner.browser.tap(diner.tagUid, next());
        await settle();
        pushStatus = { status: 200 };
        pushes.length = 0;
        // Both servers find the same job due.
        await walletCtx.pool.query("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = 'two-1'");
        const [a, b] = await Promise.all([wallet.flush(), other.flush()]);
        assert.equal(a.sent + b.sent, 1);
        assert.deepEqual(pushes, [token(61)]);
    });

    test("a pass takes at most 10 devices, and Wallet's log takes only short lists of strings", async () => {
        const diner = await dinerWithPass("owner-limits");
        for (let i = 0; i < 10; i++) assert.equal((await diner.register(`limit-${i}`, token(100 + i))).statusCode, 201);
        assert.equal((await diner.register("limit-10", token(110))).statusCode, 400);
        assert.equal((await diner.register("limit-3", token(111))).statusCode, 200, "a device already there can still update its token");
        assert.equal((await diner.register("limit-3", "a".repeat(201))).statusCode, 400, "push tokens are at most 200 characters");

        const log = (body: object) => apple("POST", "/log", diner.secret, body);
        assert.equal((await log({ logs: ["something went wrong"] })).statusCode, 200);
        assert.equal((await log({ logs: "not a list" })).statusCode, 400);
        assert.equal((await log({ logs: [{ nested: true }] })).statusCode, 400);
        assert.equal((await log({ logs: Array.from({ length: 101 }, () => "x") })).statusCode, 400);
    });

    test("Wallet's log reports never reach the app's log", async () => {
        const written: string[] = [];
        const logged = buildApp({
            pool: ctx.pool,
            auth: ctx.signer.config,
            images: ctx.images,
            tags: tagVerifier("dev"),
            wallet: new WebWallet(ctx.pool, config, { push: async () => ({ status: 200 }), logger: quiet }),
            logger: { level: "trace", stream: { write: (line: string) => void written.push(line) } },
        });
        try {
            const sent = await logged.inject({
                method: "POST",
                url: "/v1/web/passkit/v1/log",
                payload: { logs: ["device secret-device-id pass 11111111-2222-3333-4444-555555555555"] },
            });
            assert.equal(sent.statusCode, 200);
            assert.doesNotMatch(written.join(""), /secret-device-id|11111111-2222/);
        } finally {
            await logged.close();
        }
    });

    test("adding a pass while a sign-in moves a guest's pass into the account doesn't fail", async () => {
        const { tagUid } = await businessWithStand(walletCtx, "owner-merge-race", 5);
        const account = new Browser(walletCtx);
        const accountCard = (await account.tap(tagUid, next())).body.state.card.cardId as string;
        const guest = new Browser(walletCtx);
        const guestCard = (await guest.tap(tagUid, next())).body.state.card.cardId as string;
        const guestSerial = ((await guest.call("POST", `/v1/web/cards/${guestCard}/wallet`, { platform: "apple" })).body.url as string).match(
            /([0-9a-f-]{36})/,
        )![1]!;
        const owner = async (cardId: string) =>
            (await walletCtx.pool.query<{ customer_id: string }>("SELECT customer_id FROM cards WHERE id = $1", [cardId])).rows[0]!.customer_id;
        const [accountId, guestId] = [await owner(accountCard), await owner(guestCard)];

        // A sign-in holds the account's row, as signInBrowser does, then moves the guest's pass over.
        const signIn = await walletCtx.pool.connect();
        try {
            await signIn.query("BEGIN");
            await signIn.query("SELECT 1 FROM customers WHERE id = $1 FOR UPDATE", [accountId]);
            const adding = wallet.passFor(accountId, accountCard);
            await sleep(200);
            await signIn.query(
                `UPDATE web_wallet_passes p SET customer_id = $1, superseded = p.superseded OR EXISTS (
                     SELECT 1 FROM web_wallet_passes o WHERE o.customer_id = $1 AND o.business_id = p.business_id AND NOT o.superseded)
                 WHERE p.customer_id = $2`,
                [accountId, guestId],
            );
            await signIn.query("COMMIT");
            // The account's download gets the pass that moved in, already on the guest's phone.
            assert.equal(await adding, guestSerial);
        } finally {
            signIn.release();
        }
    });

    test("signing in keeps a guest's pass on the phone working, showing the account's card", async () => {
        const NUMBER = "+12065550177";
        const signIn = async (browser: Browser) => {
            ctx.clockOffsetMs += 60_000;
            assert.equal((await browser.call("POST", "/v1/web/phone/start", { phone: "(206) 555-0177" })).status, 200);
            return browser.call("POST", "/v1/web/phone/verify", { code: walletCtx.sms.lastCode(NUMBER) });
        };
        // The account already has a pass for this business, on its own phone.
        const account = await dinerWithPass("owner-merge");
        assert.equal((await signIn(account.browser)).status, 200);
        assert.equal((await account.register("merge-account", token(71))).statusCode, 201);

        // A guest browser at the same business adds its own pass.
        const guest = new Browser(walletCtx);
        const tapped = await guest.tap(account.tagUid, next());
        const guestUrl = (await guest.call("POST", `/v1/web/cards/${tapped.body.state.card.cardId}/wallet`, { platform: "apple" })).body.url as string;
        assert.equal((await downloadPass(guest, guestUrl)).statusCode, 200);
        const guestSerial = guestUrl.match(/([0-9a-f-]{36})/)![1]!;
        const guestSecret = (await walletCtx.pool.query<{ auth_token: string }>("SELECT auth_token FROM web_wallet_passes WHERE serial = $1", [guestSerial]))
            .rows[0]!.auth_token;
        assert.equal(
            (await apple("POST", `/devices/merge-guest/registrations/${PASS_TYPE}/${guestSerial}`, guestSecret, { pushToken: token(72) })).statusCode,
            201,
        );
        await settle();
        pushes.length = 0;

        // The guest signs in: their stamp moves to the account, and both phones hear about it.
        assert.equal((await signIn(guest)).status, 200);
        await settle();
        assert.deepEqual(pushes.sort(), [token(71), token(72)].sort());
        const moved = (await walletCtx.pool.query<{ customer_id: string; superseded: boolean }>(
            "SELECT customer_id, superseded FROM web_wallet_passes WHERE serial = $1",
            [guestSerial],
        )).rows[0]!;
        assert.equal(moved.superseded, true);
        const accountPass = (await walletCtx.pool.query<{ customer_id: string }>("SELECT customer_id FROM web_wallet_passes WHERE serial = $1", [account.serial]))
            .rows[0]!;
        assert.equal(moved.customer_id, accountPass.customer_id);
        // The guest's pass still downloads, now with the account's two stamps.
        const fresh = await apple("GET", `/passes/${PASS_TYPE}/${guestSerial}`, guestSecret);
        assert.equal(fresh.statusCode, 200);
        const shown = (await walletCtx.pool.query<{ shown: string }>("SELECT shown FROM web_wallet_passes WHERE serial = $1", [guestSerial])).rows[0]!;
        assert.equal(JSON.parse(shown.shown).punches, 2);
        // New downloads get the account's own pass.
        const card = (await guest.call("GET", "/v1/web/me/cards")).body.cards[0];
        assert.equal((await guest.call("POST", `/v1/web/cards/${card.card.cardId}/wallet`, { platform: "apple" })).body.url, account.url);
    });
    test("Wallet registering a pass while the diner taps never deadlocks", async () => {
        const diner = await dinerWithPass("owner-deadlock");
        assert.equal((await diner.register("deadlock-1", token(81))).statusCode, 201);
        await settle();
        // A second phone registers: it has locked the pass, and stops there while the diner taps.
        const stepped = steppedWallet("FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE");
        const registering = stepped.wallet.register(diner.serial, "deadlock-2", token(82));
        await stepped.reached;
        const tapping = diner.browser.tap(diner.tagUid, next());
        await Promise.race([tapping, sleep(500)]);
        stepped.resume();
        const [registered, tapped] = await Promise.allSettled([registering, tapping]);
        assert.deepEqual(registered, { status: "fulfilled", value: "created" });
        assert.equal(tapped.status === "fulfilled" && tapped.value.body.outcome, "stamped");
    });

    test("a phone removing one pass while adding another keeps its push token", async () => {
        const first = await dinerWithPass("owner-swap-1");
        const second = await dinerWithPass("owner-swap-2");
        assert.equal((await first.register("swap-1", token(85))).statusCode, 201);
        // Removing the first pass stops just before it forgets the phone, while the phone adds the second.
        const stepped = steppedWallet("DELETE FROM web_wallet_devices");
        const removing = stepped.wallet.unregister(first.serial, "swap-1");
        await stepped.reached;
        const adding = second.register("swap-1", token(85));
        await Promise.race([adding, sleep(300)]);
        stepped.resume();
        await removing;
        assert.equal((await adding).statusCode, 201);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_devices WHERE device_id = 'swap-1'")).rowCount, 1);
    });

    test("the worker gets through every marked pass and every due push, past one that fails", async () => {
        const diner = await dinerWithPass("owner-many");
        const passes = await walletCtx.pool.query<{ serial: string }>(
            `INSERT INTO web_wallet_passes (customer_id, business_id, auth_token, superseded)
             SELECT customer_id, business_id, md5(random()::text) || left(md5(random()::text), 16), true FROM web_wallet_passes, generate_series(1, 150)
             WHERE serial = $1 RETURNING serial`,
            [diner.serial],
        );
        const serials = passes.rows.map((row) => row.serial);
        await walletCtx.pool.query("INSERT INTO web_wallet_dirty (serial, since) SELECT serial, now() - interval '1 hour' FROM unnest($1::uuid[]) serial", [serials]);
        // The oldest mark is for a pass that always fails.
        const broken = serials[0]!;
        await walletCtx.pool.query("UPDATE web_wallet_dirty SET since = since - interval '1 minute' WHERE serial = $1", [broken]);
        const stepped = steppedWallet(undefined, (sql, params) => sql.includes("FROM web_wallet_passes WHERE serial = $1") && params?.[0] === broken);
        assert.ok((await stepped.wallet.publish()) >= 149);
        assert.deepEqual((await walletCtx.pool.query<{ serial: string }>("SELECT serial FROM web_wallet_dirty WHERE serial = ANY($1::uuid[])", [serials])).rows, [
            { serial: broken },
        ]);

        // 60 phones waiting for a push: one flush sends them all.
        const devices = Array.from({ length: 60 }, (_, i) => `many-${i}`);
        await walletCtx.pool.query(
            "INSERT INTO web_wallet_devices (device_id, push_token) SELECT device, lpad(to_hex(n), 64, 'b') FROM unnest($1::text[]) WITH ORDINALITY AS t(device, n)",
            [devices],
        );
        await walletCtx.pool.query("INSERT INTO web_wallet_jobs (device_id) SELECT unnest($1::text[])", [devices]);
        assert.ok((await wallet.flush()).sent >= 60);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_jobs WHERE device_id = ANY($1::text[])", [devices])).rowCount, 0);
    });

    test("a kick just as a run finishes starts another run", async () => {
        const kicked = new WebWallet(walletCtx.pool, config, { push: (pushToken) => pushWith(pushToken), logger: quiet });
        let runs = 0;
        kicked.publish = async () => {
            runs++;
            return 0;
        };
        let first = true;
        kicked.flush = async () => {
            // Lands after the run's last check for another round, before the run's promise settles.
            if (first) queueMicrotask(() => queueMicrotask(() => void kicked.kick()));
            first = false;
            return { sent: 0, failed: 0 };
        };
        await kicked.kick();
        await kicked.idle();
        assert.equal(runs, 2);
    });

    test("deleting an account forgets the phones that held only its passes", async () => {
        const NUMBER = "+12065550188";
        const diner = await dinerWithPass("owner-forget");
        ctx.clockOffsetMs += 60_000;
        assert.equal((await diner.browser.call("POST", "/v1/web/phone/start", { phone: "(206) 555-0188" })).status, 200);
        assert.equal((await diner.browser.call("POST", "/v1/web/phone/verify", { code: walletCtx.sms.lastCode(NUMBER) })).status, 200);
        const other = await dinerWithPass("owner-forget-other");
        assert.equal((await diner.register("forget-1", token(91))).statusCode, 201);
        assert.equal((await diner.register("forget-shared", token(92))).statusCode, 201);
        assert.equal((await other.register("forget-shared", token(92))).statusCode, 201);
        await walletCtx.pool.query("INSERT INTO web_wallet_jobs (device_id, next_attempt) VALUES ('forget-1', now() + interval '1 hour')");

        assert.equal((await diner.browser.call("DELETE", "/v1/web/me")).status, 204);
        const left = await walletCtx.pool.query<{ device_id: string }>(
            "SELECT device_id FROM web_wallet_devices WHERE device_id LIKE 'forget-%' UNION ALL SELECT device_id FROM web_wallet_jobs WHERE device_id = 'forget-1'",
        );
        assert.deepEqual(left.rows, [{ device_id: "forget-shared" }], "a phone with another diner's pass keeps its token");
    });

    test("a guest's pass on the phone that moved into an account counts as updating", async () => {
        const NUMBER = "+12065550199";
        const signIn = async (browser: Browser) => {
            ctx.clockOffsetMs += 60_000;
            assert.equal((await browser.call("POST", "/v1/web/phone/start", { phone: "(206) 555-0199" })).status, 200);
            return browser.call("POST", "/v1/web/phone/verify", { code: walletCtx.sms.lastCode(NUMBER) });
        };
        // The account's pass was only downloaded; the guest's is on a phone.
        const account = await dinerWithPass("owner-moved");
        assert.equal((await signIn(account.browser)).status, 200);
        const guest = new Browser(walletCtx);
        const tapped = await guest.tap(account.tagUid, next());
        const url = (await guest.call("POST", `/v1/web/cards/${tapped.body.state.card.cardId}/wallet`, { platform: "apple" })).body.url as string;
        assert.equal((await downloadPass(guest, url)).statusCode, 200);
        const serial = url.match(/([0-9a-f-]{36})/)![1]!;
        const secret = (await walletCtx.pool.query<{ auth_token: string }>("SELECT auth_token FROM web_wallet_passes WHERE serial = $1", [serial])).rows[0]!
            .auth_token;
        assert.equal((await apple("POST", `/devices/moved-1/registrations/${PASS_TYPE}/${serial}`, secret, { pushToken: token(95) })).statusCode, 201);

        assert.equal((await signIn(guest)).status, 200);
        await settle();
        assert.deepEqual((await guest.call("GET", "/v1/web/me/cards")).body.cards[0].walletPass, { outOfDate: false, autoUpdates: true });
    });
});
