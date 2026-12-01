import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, before, describe, test } from "node:test";
import { buildApp } from "../src/app.ts";
import { tagVerifier } from "../src/tags.ts";
import { walletFromEnv, type WalletConfig } from "../src/wallet/pass.ts";
import { WebWallet } from "../src/wallet/service.ts";
import { Browser, businessWithStand, setUp, TEST_WEB_ORIGIN, type TestContext } from "./helpers.ts";

// Apple Wallet passes for the website's cards (/v1/web/cards/:id/wallet, /v1/web/passkit).
// A self-signed certificate stands in for Apple's: it signs passes the same way.

const PASS_TYPE = "pass.com.joeyy.test";
let ctx: TestContext;
let walletCtx: TestContext;
let wallet: WebWallet;
let pem: { cert: string; key: string };
const pushes: string[] = [];
let pushStatus = 200;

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
    const config = walletFromEnv(env()) as WalletConfig;
    wallet = new WebWallet(ctx.pool, config, {
        push: async (token) => {
            pushes.push(token);
            return { status: pushStatus };
        },
        log: () => {},
    });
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
    walletCtx = { ...ctx, app };
});
after(async () => {
    await walletCtx?.app.close();
    await ctx?.close();
});

let counter = 100;
const next = () => ++counter;

/** Waits for the pushes a tap sends after it answers. */
async function pushed(count: number) {
    for (let i = 0; i < 100 && pushes.length < count; i++) await new Promise((done) => setTimeout(done, 20));
    return pushes.length;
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
        assert.equal(download.rawPayload.subarray(0, 2).toString(), "PK", "a .pkpass is a zip");

        const serial = url.match(/([0-9a-f-]{36})/)![1]!;
        const row = await walletCtx.pool.query<{ auth_token: string; shown: string }>("SELECT auth_token, shown FROM web_wallet_passes WHERE serial = $1", [serial]);
        const { auth_token: token } = row.rows[0]!;
        assert.equal(JSON.parse(row.rows[0]!.shown).punches, 1);
        const apple = (method: "GET" | "POST" | "DELETE", route: string, secret = token, body?: object, headers: Record<string, string> = {}) =>
            walletCtx.app.inject({
                method,
                url: `/v1/web/passkit/v1${route}`,
                headers: { authorization: `ApplePass ${secret}`, ...headers },
                ...(body ? { payload: body } : {}),
            });

        // Downloaded but not yet registered: Wallet doesn't update it, and it's current.
        assert.deepEqual((await browser.call("GET", "/v1/web/me/cards")).body.cards[0].walletPass, { outOfDate: false, autoUpdates: false });

        // Wallet registers the device; a wrong secret or pass type is refused.
        const registration = `/devices/device-1/registrations/${PASS_TYPE}/${serial}`;
        assert.equal((await apple("POST", registration, "0".repeat(48), { pushToken: "push-1" })).statusCode, 401);
        assert.equal((await apple("POST", `/devices/device-1/registrations/pass.other/${serial}`, token, { pushToken: "push-1" })).statusCode, 401);
        assert.equal((await apple("POST", registration, token, {})).statusCode, 400);
        assert.equal((await apple("POST", registration, token, { pushToken: "push-1" })).statusCode, 201);
        assert.equal((await apple("POST", registration, token, { pushToken: "push-1" })).statusCode, 200);
        assert.deepEqual((await browser.call("GET", "/v1/web/me/cards")).body.cards[0].walletPass, { outOfDate: false, autoUpdates: true });

        const list = await apple("GET", `/devices/device-1/registrations/${PASS_TYPE}`);
        assert.equal(list.statusCode, 200);
        assert.deepEqual(list.json().serialNumbers, [serial]);
        const since = list.json().lastUpdated as string;
        assert.equal((await apple("GET", `/devices/device-1/registrations/${PASS_TYPE}?passesUpdatedSince=${since}`)).statusCode, 204);
        assert.equal((await apple("GET", `/devices/unknown/registrations/${PASS_TYPE}`)).statusCode, 404);

        // A stamp changes the pass: one push, then Wallet sees it changed and downloads it.
        await browser.tap(tagUid, next());
        assert.equal(await pushed(1), 1);
        assert.deepEqual(pushes, ["push-1"]);
        await new Promise((done) => setTimeout(done, 5));
        const changed = await apple("GET", `/devices/device-1/registrations/${PASS_TYPE}?passesUpdatedSince=${since}`);
        assert.deepEqual(changed.json().serialNumbers, [serial]);
        const fresh = await apple("GET", `/passes/${PASS_TYPE}/${serial}`);
        assert.equal(fresh.statusCode, 200);
        assert.equal(fresh.rawPayload.subarray(0, 2).toString(), "PK");
        const lastModified = fresh.headers["last-modified"] as string;
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${serial}`, token, undefined, { "if-modified-since": lastModified })).statusCode, 304);
        assert.equal((await apple("GET", `/passes/${PASS_TYPE}/${serial}`, "f".repeat(48))).statusCode, 401);

        // A replay changes nothing on the pass, so nothing is pushed.
        await browser.tap(tagUid, counter);
        await new Promise((done) => setTimeout(done, 100));
        assert.equal(pushes.length, 1);

        // Apple says the device dropped the pass: it's no longer pushed to.
        pushStatus = 410;
        await browser.tap(tagUid, next());
        assert.equal(await pushed(2), 2);
        for (let i = 0; i < 50; i++) {
            const left = await walletCtx.pool.query("SELECT 1 FROM web_wallet_registrations WHERE serial = $1", [serial]);
            if (left.rowCount === 0) break;
            await new Promise((done) => setTimeout(done, 20));
        }
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_registrations WHERE serial = $1", [serial])).rowCount, 0);
        pushStatus = 200;

        // A push Apple doesn't accept stays queued, waits, and is sent by a later flush.
        assert.equal((await apple("POST", registration, token, { pushToken: "push-3" })).statusCode, 201);
        pushStatus = 503;
        await browser.tap(tagUid, next());
        assert.equal(await pushed(3), 3);
        let job;
        for (let i = 0; i < 50; i++) {
            job = (await walletCtx.pool.query<{ attempts: number; waits: boolean }>(
                "SELECT attempts, next_attempt > now() AS waits FROM web_wallet_jobs WHERE device_id = 'device-1'",
            )).rows[0];
            if (job?.attempts === 1) break;
            await new Promise((done) => setTimeout(done, 20));
        }
        assert.deepEqual(job, { attempts: 1, waits: true });
        assert.deepEqual(await wallet.flush(), { sent: 0, failed: 0 }, "not due yet");
        pushStatus = 200;
        await walletCtx.pool.query("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = 'device-1'");
        assert.deepEqual(await wallet.flush(), { sent: 1, failed: 0 });
        assert.equal(pushes.at(-1), "push-3");
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_jobs")).rowCount, 0);

        // Wallet's log endpoint takes its reports; unregistering works with the secret.
        assert.equal((await apple("POST", "/log", token, { logs: ["something"] })).statusCode, 200);
        assert.equal((await apple("DELETE", registration)).statusCode, 200);
        assert.equal((await walletCtx.pool.query("SELECT 1 FROM web_wallet_registrations WHERE serial = $1", [serial])).rowCount, 0);
    });
});
