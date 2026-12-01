import { randomBytes } from "node:crypto";
import type { FastifyInstance, FastifyRequest } from "fastify";
import type pg from "pg";
import { transaction } from "../db.ts";
import type { Theme } from "../validation.ts";
import { applePusher, buildApplePass, type PassCard, type PassPusher, type WalletConfig } from "./pass.ts";

// Apple Wallet passes for the website's cards (migration 0008_web_wallet). A diner adds one pass
// per business; it always shows their open card there. Each pass names Apple's web service
// (/v1/web/passkit) and carries a secret, so it updates itself:
//   1. Adding the pass, Wallet registers the device and its push token for it.
//   2. A stamp, a redemption or a sign-in merge calls `enqueue` inside its own transaction: a pass
//      whose card changed gets a new change tag and a push job for each device that holds it, so
//      the push is saved with the stamp. `flush` sends the jobs, now and from the worker, and retries
//      with backoff until Apple accepts them (the pattern of services/api/src/native/wallet.ts).
//   3. Wallet asks which of its passes changed, then downloads each one.
// https://developer.apple.com/documentation/walletpasses/adding-a-web-service-to-update-passes

/** Retry waits: 30 s, then doubling, at most an hour. */
const backoffMs = (attempts: number) => Math.min(3_600_000, 30_000 * 2 ** Math.min(attempts, 7));

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

interface PassRow {
    serial: string;
    customer_id: string;
    business_id: string;
    auth_token: string;
    shown: string | null;
    updated_at: Date;
    change_tag: string;
}

/** What a pass shows, for comparing: everything but its serial and secret. */
const snapshot = ({ serial: _serial, authenticationToken: _token, ...shown }: PassCard) => JSON.stringify(shown);

export class WebWallet {
    readonly config: WalletConfig;
    readonly pool: pg.Pool;
    private readonly push: PassPusher;
    private readonly log: (message: string) => void;

    constructor(pool: pg.Pool, config: WalletConfig, options: { push?: PassPusher; log?: (message: string) => void } = {}) {
        this.pool = pool;
        this.config = config;
        this.push = options.push ?? applePusher(config);
        this.log = options.log ?? ((message) => console.warn(`[wallet] ${message}`));
    }

    /** The diner's open card at the pass's business, as the pass shows it. Undefined once they have no card there. */
    private async card(db: pg.Pool | pg.PoolClient, pass: PassRow): Promise<PassCard | undefined> {
        const found = await db.query<{
            id: string;
            punches: number;
            name: string;
            location: string;
            time_zone: string;
            required_punches: number;
            reward_description: string;
            theme: Theme;
        }>(
            `SELECT c.id, c.punches, b.name, b.location, b.time_zone, v.required_punches, v.reward_description, v.theme
             FROM cards c JOIN businesses b ON b.id = c.business_id JOIN program_versions v ON v.id = c.program_version_id
             WHERE c.customer_id = $1 AND c.business_id = $2
             ORDER BY (c.status = 'active') DESC, c.created_at DESC, c.id DESC LIMIT 1`,
            [pass.customer_id, pass.business_id],
        );
        const card = found.rows[0];
        if (!card) return undefined;
        const extra = await db.query<{ ready: number; dates: Date[] }>(
            `SELECT (SELECT COUNT(*) FROM rewards WHERE customer_id = $1 AND business_id = $2 AND redeemed_at IS NULL)::int AS ready,
                    ARRAY(SELECT occurred_at FROM punches WHERE card_id = $3 ORDER BY occurred_at, id) AS dates`,
            [pass.customer_id, pass.business_id, card.id],
        );
        const { ready, dates } = extra.rows[0]!;
        return {
            serial: pass.serial,
            authenticationToken: pass.auth_token,
            businessId: pass.business_id,
            name: card.name,
            location: card.location,
            timeZone: card.time_zone,
            reward: card.reward_description,
            punches: card.punches,
            required: card.required_punches,
            rewardsReady: ready,
            paper: card.theme.lightPaper,
            ink: card.theme.lightInk,
            dates: dates.map((date) => date.toISOString()),
        };
    }

    /** The pass for one of the diner's cards, made the first time. Undefined when the card isn't theirs. */
    async passFor(customerId: string, cardId: string): Promise<string | undefined> {
        if (!UUID.test(cardId)) return undefined;
        const result = await this.pool.query<{ serial: string }>(
            `WITH card AS (SELECT business_id FROM cards WHERE id = $2 AND customer_id = $1)
             INSERT INTO web_wallet_passes (customer_id, business_id, auth_token)
             SELECT $1, business_id, $3 FROM card
             ON CONFLICT (customer_id, business_id) DO UPDATE SET customer_id = EXCLUDED.customer_id
             RETURNING serial`,
            [customerId, cardId.toLowerCase(), randomBytes(24).toString("hex")],
        );
        return result.rows[0]?.serial;
    }

    /** The signed pass, built from the card as it is now. `customerId` limits it to the diner's own pass. */
    async render(where: { serial: string; customerId?: string; authToken?: string }): Promise<{ bytes: Buffer; updatedAt: Date } | undefined> {
        if (!UUID.test(where.serial)) return undefined;
        const found = await this.pool.query<PassRow>("SELECT * FROM web_wallet_passes WHERE serial = $1", [where.serial.toLowerCase()]);
        const pass = found.rows[0];
        if (!pass) return undefined;
        if (where.customerId !== undefined && pass.customer_id !== where.customerId) return undefined;
        if (where.authToken !== undefined && pass.auth_token !== where.authToken) return undefined;
        const card = await this.card(this.pool, pass);
        if (!card) return undefined;
        const shown = snapshot(card);
        // Something changed without a stamp (the business renamed itself): record it, so other
        // devices holding this pass hear about it too.
        const updatedAt = shown === pass.shown ? pass.updated_at : await transaction(this.pool, (db) => this.changed(db, pass.serial, shown));
        return { bytes: await buildApplePass(this.config, card), updatedAt };
    }

    /** For each business the diner has a pass for: whether Wallet keeps it updated, and whether it's behind. */
    async status(db: pg.Pool | pg.PoolClient, customerId: string): Promise<Map<string, { outOfDate: boolean; autoUpdates: boolean }>> {
        const passes = await db.query<PassRow & { registered: boolean }>(
            `SELECT p.*, EXISTS (SELECT 1 FROM web_wallet_registrations r WHERE r.serial = p.serial) AS registered
             FROM web_wallet_passes p WHERE p.customer_id = $1`,
            [customerId],
        );
        const status = new Map<string, { outOfDate: boolean; autoUpdates: boolean }>();
        for (const pass of passes.rows) {
            if (pass.registered) {
                status.set(pass.business_id, { outOfDate: false, autoUpdates: true });
                continue;
            }
            // Never downloaded: the diner didn't add it, so the page still offers Add to Wallet.
            if (pass.shown === null) continue;
            const card = await this.card(db, pass);
            status.set(pass.business_id, { outOfDate: !card || snapshot(card) !== pass.shown, autoUpdates: false });
        }
        return status;
    }

    /**
     * Records what a pass now shows, gives it the next change tag, and queues a push for every device
     * that holds it. Tags come from one lock held until commit, so Wallet's "changed since" can't skip
     * a change that commits late.
     */
    private async changed(db: pg.PoolClient, serial: string, shown: string | null): Promise<Date> {
        await db.query("SELECT pg_advisory_xact_lock(hashtextextended('joeyy.web-wallet.change-tag', 0))");
        const updated = await db.query<{ updated_at: Date }>(
            `UPDATE web_wallet_passes SET shown = $2, updated_at = now(), change_tag = nextval('web_wallet_change_seq')
             WHERE serial = $1 RETURNING updated_at`,
            [serial, shown],
        );
        await db.query(
            `INSERT INTO web_wallet_jobs (device_id) SELECT device_id FROM web_wallet_registrations WHERE serial = $1
             ON CONFLICT (device_id) DO UPDATE SET generation = web_wallet_jobs.generation + 1, attempts = 0, next_attempt = now()`,
            [serial],
        );
        return updated.rows[0]!.updated_at;
    }

    /**
     * Queues pushes for every registered pass of these diners whose card changed. Call it inside the
     * transaction that changed the cards, so the push is saved with the stamp; then call `flush`.
     */
    async enqueue(db: pg.PoolClient, customerIds: string[]): Promise<void> {
        const passes = await db.query<PassRow>(
            `SELECT p.* FROM web_wallet_passes p
             WHERE p.customer_id = ANY($1) AND EXISTS (SELECT 1 FROM web_wallet_registrations r WHERE r.serial = p.serial)`,
            [customerIds],
        );
        for (const pass of passes.rows) {
            const card = await this.card(db, pass);
            const shown = card ? snapshot(card) : null;
            if (shown !== pass.shown) await this.changed(db, pass.serial, shown);
        }
    }

    /**
     * Sends the pushes that are due. A failed one stays queued and is tried again later; one Apple
     * says is for a removed pass drops that device. Never throws: the worker calls it again.
     */
    async flush(): Promise<{ sent: number; failed: number }> {
        let sent = 0;
        let failed = 0;
        try {
            const due = await this.pool.query<{ device_id: string }>(
                "SELECT device_id FROM web_wallet_jobs WHERE next_attempt <= now() ORDER BY next_attempt LIMIT 50",
            );
            for (const { device_id: device } of due.rows) {
                // The job stays locked while Apple answers. SKIP LOCKED lets several servers flush
                // without sending one push twice or deleting a newer job.
                await transaction(this.pool, async (db) => {
                    const job = await db.query<{ generation: string; attempts: number }>(
                        "SELECT generation, attempts FROM web_wallet_jobs WHERE device_id = $1 AND next_attempt <= now() FOR UPDATE SKIP LOCKED",
                        [device],
                    );
                    const row = job.rows[0];
                    if (!row) return;
                    const token = await db.query<{ push_token: string }>(
                        "SELECT push_token FROM web_wallet_registrations WHERE device_id = $1 ORDER BY created_at DESC LIMIT 1",
                        [device],
                    );
                    const pushToken = token.rows[0]?.push_token;
                    const result = pushToken ? await this.push(pushToken) : { status: 410 };
                    // 410, or a token Apple doesn't know: the pass is gone from that device.
                    if (result.status === 410 || (result.status === 400 && result.reason === "BadDeviceToken")) {
                        await db.query("DELETE FROM web_wallet_registrations WHERE device_id = $1", [device]);
                        await db.query("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2", [device, row.generation]);
                        return;
                    }
                    if (result.status === 200) {
                        await db.query("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2", [device, row.generation]);
                        sent++;
                        return;
                    }
                    failed++;
                    this.log(`push failed (${result.status} ${result.reason ?? ""}), retrying later`);
                    await db.query(
                        "UPDATE web_wallet_jobs SET attempts = attempts + 1, next_attempt = now() + make_interval(secs => $3) WHERE device_id = $1 AND generation = $2",
                        [device, row.generation, backoffMs(row.attempts) / 1000],
                    );
                });
            }
        } catch (error) {
            this.log(`flush failed: ${(error as Error).message}`);
        }
        return { sent, failed };
    }

    /** The pass an Apple web service request is about, if its type, serial and secret all match. */
    async authorised(request: FastifyRequest, passType: string, serial: string): Promise<PassRow | undefined> {
        if (passType !== this.config.passTypeIdentifier || !UUID.test(serial)) return undefined;
        const secret = /^ApplePass ([0-9a-f]{48})$/.exec(request.headers.authorization ?? "")?.[1];
        if (!secret) return undefined;
        const found = await this.pool.query<PassRow>("SELECT * FROM web_wallet_passes WHERE serial = $1 AND auth_token = $2", [serial.toLowerCase(), secret]);
        return found.rows[0];
    }
}

/** Apple's pass web service, under /v1/web/passkit. Wallet calls these itself; the website never does. */
export async function passkitRoutes(app: FastifyInstance, options: { wallet: WebWallet }) {
    const { wallet } = options;
    const { pool } = wallet;
    type Registration = { Params: { device: string; passType: string; serial: string } };

    app.post<Registration>("/v1/devices/:device/registrations/:passType/:serial", async (request, reply) => {
        const pass = await wallet.authorised(request, request.params.passType, request.params.serial);
        if (!pass) return reply.code(401).send();
        const pushToken = (request.body as { pushToken?: unknown } | undefined)?.pushToken;
        const { device } = request.params;
        if (typeof pushToken !== "string" || !pushToken || pushToken.length > 200 || device.length > 128) return reply.code(400).send();
        const saved = await pool.query<{ created: boolean }>(
            `INSERT INTO web_wallet_registrations (serial, device_id, push_token) VALUES ($1, $2, $3)
             ON CONFLICT (serial, device_id) DO UPDATE SET push_token = EXCLUDED.push_token
             RETURNING (xmax = 0) AS created`,
            [pass.serial, device, pushToken],
        );
        return reply.code(saved.rows[0]!.created ? 201 : 200).send();
    });

    app.delete<Registration>("/v1/devices/:device/registrations/:passType/:serial", async (request, reply) => {
        const pass = await wallet.authorised(request, request.params.passType, request.params.serial);
        if (!pass) return reply.code(401).send();
        await pool.query("DELETE FROM web_wallet_registrations WHERE serial = $1 AND device_id = $2", [pass.serial, request.params.device]);
        return reply.code(200).send();
    });

    app.get<{ Params: { device: string; passType: string }; Querystring: { passesUpdatedSince?: string } }>(
        "/v1/devices/:device/registrations/:passType",
        async (request, reply) => {
            if (request.params.passType !== wallet.config.passTypeIdentifier) return reply.code(404).send();
            const since = Number(request.query.passesUpdatedSince ?? 0) || 0;
            const passes = await pool.query<{ serial: string; change_tag: string }>(
                `SELECT p.serial, p.change_tag::text FROM web_wallet_passes p JOIN web_wallet_registrations r ON r.serial = p.serial
                 WHERE r.device_id = $1 ORDER BY p.change_tag`,
                [request.params.device],
            );
            if (!passes.rowCount) return reply.code(404).send();
            const changed = passes.rows.filter((row) => Number(row.change_tag) > since);
            if (!changed.length) return reply.code(204).send();
            return { serialNumbers: changed.map((row) => row.serial), lastUpdated: changed.at(-1)!.change_tag };
        },
    );

    app.get<{ Params: { passType: string; serial: string } }>("/v1/passes/:passType/:serial", async (request, reply) => {
        const pass = await wallet.authorised(request, request.params.passType, request.params.serial);
        if (!pass) return reply.code(401).send();
        const since = Date.parse(String(request.headers["if-modified-since"] ?? ""));
        // HTTP dates are whole seconds.
        if (!Number.isNaN(since) && Math.floor(pass.updated_at.getTime() / 1000) <= Math.floor(since / 1000)) return reply.code(304).send();
        const rendered = await wallet.render({ serial: pass.serial, authToken: pass.auth_token });
        if (!rendered) return reply.code(401).send();
        return reply
            .header("content-type", "application/vnd.apple.pkpass")
            .header("last-modified", rendered.updatedAt.toUTCString())
            .send(rendered.bytes);
    });

    // Wallet reports problems with this service here. Worth reading when updates don't arrive.
    app.post("/v1/log", async (request, reply) => {
        const logs = (request.body as { logs?: unknown } | undefined)?.logs;
        for (const line of Array.isArray(logs) ? logs.slice(0, 20) : []) request.log.warn({ wallet: String(line).slice(0, 500) }, "Wallet says");
        return reply.code(200).send();
    });
}

/** Sends queued Wallet pushes every `intervalMs`, so a push that failed (or a server that restarted) catches up. */
export function scheduleWalletWorker(wallet: WebWallet, intervalMs = 15_000) {
    let active: Promise<unknown> | undefined;
    let stopped = false;
    const run = () => {
        if (active || stopped) return;
        active = wallet.flush().finally(() => (active = undefined));
    };
    const timer = setInterval(run, intervalMs);
    timer.unref();
    run();
    return {
        async stop() {
            stopped = true;
            clearInterval(timer);
            await active;
        },
    };
}
