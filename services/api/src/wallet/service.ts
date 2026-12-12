import { randomBytes, timingSafeEqual } from "node:crypto";
import type { FastifyInstance, FastifyRequest } from "fastify";
import type pg from "pg";
import { transaction } from "../db.ts";
import { RateLimiter } from "../signIn.ts";
import type { Theme } from "../validation.ts";
import { applePusher, buildApplePass, PUSH_TOKEN, type PassCard, type PassPusher, type WalletConfig } from "./pass.ts";

// Apple Wallet passes for the website's cards (migrations 0008, 0009, 0010). A diner adds one pass
// per business; it always shows their open card there. Each pass names Apple's web service
// (/v1/web/passkit) and carries a secret, so it updates itself:
//   1. Adding the pass, Wallet registers the device and its push token for it.
//   2. Anything that can change a pass (a stamp, a redemption, a sign-in merge, the business editing
//      its card) calls `markChanged` in its own transaction. That only writes a row to
//      web_wallet_dirty: no shared lock, no push, nothing that can wait on Apple.
//   3. The worker (`kick`, after a tap and every 15 seconds) works out what each marked pass shows
//      now, gives the changed ones a new change tag, and queues a push for each device that holds
//      them (`publish`). Then it sends the pushes (`flush`), with no database lock held while Apple
//      answers, and retries with backoff until Apple accepts them.
//   4. Wallet asks which of its passes changed, then downloads each one.
// This is the shape of the native Wallet (services/api/src/native/wallet.ts), which publishes in its
// worker too. https://developer.apple.com/documentation/walletpasses/adding-a-web-service-to-update-passes

/** Retry waits: 30 s, then doubling, at most an hour. */
const backoffMs = (attempts: number) => Math.min(3_600_000, 30_000 * 2 ** Math.min(attempts, 7));
/** A claimed push that never finished (the server stopped mid-push) is tried again after this. */
const LEASE_SECONDS = 120;
/** Pushes claimed at a time: each may wait 10 s for Apple, so a batch always ends within its lease. */
const PUSH_BATCH = 10;
/** Marked passes read at a time. */
const PUBLISH_BATCH = 100;
/** How many devices one pass may be registered on. Every change pushes to each of them. */
const DEVICES_PER_PASS = 10;
/** Recent passes kept already built and signed, so Wallet's repeat downloads don't redo the work. */
const CACHED_PASSES = 200;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** Printable ASCII with no path, query or fragment characters, as the native Wallet requires. */
const DEVICE_ID = /^[\x21-\x7e]{1,128}$/;
const deviceAllowed = (value: string) => DEVICE_ID.test(value) && !/[/\\?#]/.test(value);

interface PassRow {
    serial: string;
    customer_id: string;
    business_id: string;
    auth_token: string;
    shown: string | null;
    updated_at: Date;
    change_tag: string;
    superseded: boolean;
}

/** A push claimed for sending. */
interface Job {
    device_id: string;
    generation: string;
    attempts: number;
    push_token: string | null;
}

/** What a pass shows now, and when that last changed. */
interface PassState {
    card: PassCard | undefined;
    updatedAt: Date;
    changeTag: string;
}

export interface WalletLog {
    warn(detail: object, message: string): void;
    error(detail: object, message: string): void;
}

const consoleLog: WalletLog = {
    warn: (detail, message) => console.warn(`[wallet] ${message}`, detail),
    error: (detail, message) => console.error(`[wallet] ${message}`, detail),
};

/** What a pass shows, for comparing: everything but its serial and secret. */
const snapshot = ({ serial: _serial, authenticationToken: _token, ...shown }: PassCard) => JSON.stringify(shown);

/** Compares two secrets without leaking, through timing, how much of them matched. */
function sameSecret(a: string, b: string) {
    const left = Buffer.from(a);
    const right = Buffer.from(b);
    return left.length === right.length && timingSafeEqual(left, right);
}

/** Which passes a change touches. */
export type WalletChange = { customerIds: string[] } | { businessId: string } | { serial: string };

export class WebWallet {
    readonly config: WalletConfig;
    readonly pool: pg.Pool;
    /** The app's logger once the app is built (buildApp sets it); the console until then. */
    logger: WalletLog;
    private readonly push: PassPusher;
    private readonly built = new Map<string, { changeTag: string; bytes: Buffer }>();
    private running: Promise<void> | undefined;
    private again = false;
    private expiryLoggedAt = 0;

    constructor(pool: pg.Pool, config: WalletConfig, options: { push?: PassPusher; logger?: WalletLog } = {}) {
        this.pool = pool;
        this.config = config;
        this.push = options.push ?? applePusher(config);
        this.logger = options.logger ?? consoleLog;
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
             ON CONFLICT (customer_id, business_id) WHERE NOT superseded DO UPDATE SET customer_id = EXCLUDED.customer_id
             RETURNING serial`,
            [customerId, cardId.toLowerCase(), randomBytes(24).toString("hex")],
        );
        return result.rows[0]?.serial;
    }

    /**
     * Notes that these passes may show something new. Call it in the transaction that made the
     * change, then `kick` after it commits. Only passes a device has registered are noted: one that
     * was only downloaded keeps what it showed, so the page can say it's out of date.
     */
    async markChanged(db: pg.Pool | pg.PoolClient, change: WalletChange): Promise<void> {
        const [where, value] =
            "customerIds" in change
                ? ["p.customer_id = ANY($1::uuid[])", change.customerIds]
                : "businessId" in change
                  ? ["p.business_id = $1", change.businessId]
                  : ["p.serial = $1", change.serial];
        await db.query(
            `INSERT INTO web_wallet_dirty (serial)
             SELECT p.serial FROM web_wallet_passes p
             WHERE ${where} AND EXISTS (SELECT 1 FROM web_wallet_registrations r WHERE r.serial = p.serial)
             ON CONFLICT (serial) DO UPDATE SET since = clock_timestamp()`,
            [value],
        );
    }

    /**
     * Gives a pass that shows something new the next change tag and a later Last-Modified, and
     * queues a push for every device that holds it. Tags come from one lock held until commit, so
     * Wallet's "changed since" can't skip a change that commits late. Last-Modified is whole
     * seconds in HTTP, so it always moves on by at least a second.
     */
    private async changed(db: pg.PoolClient, serial: string, shown: string | null): Promise<{ updatedAt: Date; changeTag: string }> {
        await db.query("SELECT pg_advisory_xact_lock(hashtextextended('joeyy.web-wallet.change-tag', 0))");
        const updated = await db.query<{ updated_at: Date; change_tag: string }>(
            `UPDATE web_wallet_passes
             SET shown = $2, change_tag = nextval('web_wallet_change_seq'),
                 updated_at = GREATEST(date_trunc('second', clock_timestamp()), date_trunc('second', updated_at) + interval '1 second')
             WHERE serial = $1 RETURNING updated_at, change_tag::text`,
            [serial, shown],
        );
        await db.query(
            `INSERT INTO web_wallet_jobs (device_id)
             SELECT r.device_id FROM web_wallet_registrations r JOIN web_wallet_devices d ON d.device_id = r.device_id WHERE r.serial = $1
             ON CONFLICT (device_id) DO UPDATE SET generation = web_wallet_jobs.generation + 1, attempts = 0, next_attempt = now()`,
            [serial],
        );
        const row = updated.rows[0]!;
        return { updatedAt: row.updated_at, changeTag: row.change_tag };
    }

    /** What the pass shows now. Records a change nobody marked yet, so other devices hear about it too. */
    private async state(pass: PassRow): Promise<PassState> {
        const card = await this.card(this.pool, pass);
        const shown = card ? snapshot(card) : null;
        if (shown === pass.shown) return { card, updatedAt: pass.updated_at, changeTag: pass.change_tag };
        const recorded = await transaction(this.pool, async (db) => {
            const now = await db.query<PassRow>("SELECT * FROM web_wallet_passes WHERE serial = $1 FOR NO KEY UPDATE", [pass.serial]);
            const current = now.rows[0];
            // Someone else recorded it first.
            if (!current || current.shown === shown) return current && { updatedAt: current.updated_at, changeTag: current.change_tag };
            return this.changed(db, pass.serial, shown);
        });
        return { card, ...(recorded ?? { updatedAt: pass.updated_at, changeTag: pass.change_tag }) };
    }

    /** The signed pass for this state, from the cache when nothing has changed since it was built. */
    private async bytes(card: PassCard, changeTag: string): Promise<Buffer> {
        const cached = this.built.get(card.serial);
        if (cached?.changeTag === changeTag) return cached.bytes;
        const bytes = await buildApplePass(this.config, card);
        this.built.delete(card.serial);
        this.built.set(card.serial, { changeTag, bytes });
        if (this.built.size > CACHED_PASSES) this.built.delete(this.built.keys().next().value!);
        return bytes;
    }

    private async find(serial: string): Promise<PassRow | undefined> {
        if (!UUID.test(serial)) return undefined;
        const found = await this.pool.query<PassRow>("SELECT * FROM web_wallet_passes WHERE serial = $1", [serial.toLowerCase()]);
        return found.rows[0];
    }

    /** The signed pass as it is now, for its owner's browser. */
    async render(serial: string, customerId: string): Promise<{ bytes: Buffer; updatedAt: Date } | undefined> {
        const pass = await this.find(serial);
        if (!pass || pass.customer_id !== customerId) return undefined;
        const state = await this.state(pass);
        if (!state.card) return undefined;
        return { bytes: await this.bytes(state.card, state.changeTag), updatedAt: state.updatedAt };
    }

    /**
     * For each business the diner has a pass for: whether Wallet keeps it updated, and whether it's
     * behind. A pass on a phone counts even when superseded (a guest's pass that moved to the account).
     */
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
            if (pass.superseded || pass.shown === null || status.has(pass.business_id)) continue;
            const card = await this.card(db, pass);
            status.set(pass.business_id, { outOfDate: !card || snapshot(card) !== pass.shown, autoUpdates: false });
        }
        return status;
    }

    /**
     * Works out what each marked pass shows now; the changed ones get a new tag and pushes queued.
     * Goes through every mark once, oldest first, each pass in its own short transaction. A pass that
     * fails is logged and stays marked for the next run, without holding up the others. A pass marked
     * again while this ran stays marked.
     */
    async publish(): Promise<number> {
        let changed = 0;
        let after = { since: "-infinity", serial: "00000000-0000-0000-0000-000000000000" };
        try {
            for (;;) {
                const marked = await this.pool.query<{ serial: string; since: string }>(
                    `SELECT serial, since::text FROM web_wallet_dirty WHERE (since, serial) > ($1::timestamptz, $2::uuid)
                     ORDER BY since, serial LIMIT $3`,
                    [after.since, after.serial, PUBLISH_BATCH],
                );
                for (const { serial, since } of marked.rows) {
                    const outcome = await this.publishOne(serial, since).catch((error: unknown) => this.logger.error({ err: error, serial }, "wallet publish failed"));
                    if (outcome) changed++;
                }
                if (marked.rows.length < PUBLISH_BATCH) break;
                after = marked.rows.at(-1)!;
            }
        } catch (error) {
            this.logger.error({ err: error }, "wallet publish failed");
        }
        return changed;
    }

    /** One marked pass. True when it shows something new. */
    private publishOne(serial: string, since: string): Promise<boolean> {
        return transaction(this.pool, async (db) => {
            // Lock order is the pass, then its mark, then the shared change-tag lock. The pass lock is
            // FOR NO KEY UPDATE (as in register and state): a tap marking the pass takes FOR KEY SHARE
            // on it (the mark's foreign key) while holding its mark, so it must never wait on this.
            const found = await db.query<PassRow>("SELECT * FROM web_wallet_passes WHERE serial = $1 FOR NO KEY UPDATE", [serial]);
            // Only a mark this run saw: one made again meanwhile has a newer `since` and stays.
            const cleared = await db.query("DELETE FROM web_wallet_dirty WHERE serial = $1 AND since = $2::timestamptz", [serial, since]);
            const pass = found.rows[0];
            if (!cleared.rowCount || !pass) return false;
            const card = await this.card(db, pass);
            const shown = card ? snapshot(card) : null;
            if (shown === pass.shown) return false;
            await this.changed(db, serial, shown);
            return true;
        });
    }

    /**
     * Sends the pushes that are due, a few at a time until none are left. Each is claimed for a
     * couple of minutes in a short transaction, then sent with no lock held, then finished by its
     * generation: a newer change that arrived meanwhile keeps its job, due now. A failed push waits
     * and is tried again; one Apple says is for a removed pass drops that device. A push that throws
     * is logged and stays claimed until its lease ends. Never throws: the worker calls it again.
     */
    async flush(): Promise<{ sent: number; failed: number }> {
        let sent = 0;
        let failed = 0;
        try {
            this.checkCertificate();
            for (;;) {
                const claimed = await this.pool.query<Job>(
                    `UPDATE web_wallet_jobs j SET next_attempt = now() + make_interval(secs => $1)
                     FROM (SELECT device_id FROM web_wallet_jobs WHERE next_attempt <= now() ORDER BY next_attempt LIMIT $2 FOR UPDATE SKIP LOCKED) due
                     WHERE j.device_id = due.device_id
                     RETURNING j.device_id, j.generation::text, j.attempts,
                               (SELECT d.push_token FROM web_wallet_devices d WHERE d.device_id = j.device_id) AS push_token`,
                    [LEASE_SECONDS, PUSH_BATCH],
                );
                for (const job of claimed.rows) {
                    const outcome = await this.pushOne(job).catch((error: unknown) => this.logger.error({ err: error }, "wallet push failed"));
                    if (outcome === "sent") sent++;
                    if (outcome === "failed") failed++;
                }
                if (claimed.rows.length < PUSH_BATCH) break;
            }
        } catch (error) {
            this.logger.error({ err: error }, "wallet flush failed");
        }
        return { sent, failed };
    }

    private async pushOne(job: Job): Promise<"sent" | "failed" | "gone"> {
        const result = job.push_token ? await this.push(job.push_token).catch(() => ({ status: 0, reason: "unreachable" })) : { status: 410 };
        const finish = (sql: string, extra: unknown[] = []) => this.pool.query(sql, [job.device_id, job.generation, ...extra]);
        if (result.status === 200) {
            await finish("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2");
            return "sent";
        }
        if (result.status === 410 || (result.status === 400 && "reason" in result && result.reason === "BadDeviceToken")) {
            // The pass is gone from that device, unless it registered again with a new token meanwhile.
            await transaction(this.pool, async (db) => {
                const gone = await db.query("DELETE FROM web_wallet_devices WHERE device_id = $1 AND push_token IS NOT DISTINCT FROM $2", [
                    job.device_id,
                    job.push_token,
                ]);
                if (gone.rowCount || !job.push_token) {
                    await db.query("DELETE FROM web_wallet_registrations WHERE device_id = $1", [job.device_id]);
                    await db.query("DELETE FROM web_wallet_jobs WHERE device_id = $1 AND generation = $2", [job.device_id, job.generation]);
                } else {
                    await db.query("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = $1 AND generation = $2", [
                        job.device_id,
                        job.generation,
                    ]);
                }
            });
            return "gone";
        }
        this.logger.warn({ status: result.status, reason: "reason" in result ? result.reason : undefined }, "wallet push failed, retrying later");
        await finish(
            "UPDATE web_wallet_jobs SET attempts = attempts + 1, next_attempt = now() + make_interval(secs => $3) WHERE device_id = $1 AND generation = $2",
            [backoffMs(job.attempts) / 1000],
        );
        return "failed";
    }

    /** An expired certificate makes every push fail; say so plainly, at most hourly. */
    private checkCertificate() {
        const expires = this.config.certificateExpires;
        if (!expires || expires.getTime() > Date.now() || Date.now() - this.expiryLoggedAt < 3_600_000) return;
        this.expiryLoggedAt = Date.now();
        this.logger.error({ expired: expires.toISOString() }, "the Wallet certificate has expired: passes can't update until it's renewed");
    }

    /**
     * Publishes marked passes and sends due pushes, one run at a time in this process. A call while
     * a run is going makes it go round once more, so nothing marked meanwhile waits for the timer.
     */
    kick(): Promise<void> {
        if (this.running) {
            this.again = true;
            return this.running;
        }
        this.running = (async () => {
            try {
                do {
                    this.again = false;
                    await this.publish();
                    await this.flush();
                } while (this.again);
            } finally {
                // Cleared right after the last check of `again`, so any kick from here on starts a new run.
                this.running = undefined;
            }
        })();
        return this.running;
    }

    /** Resolves when the run in progress (if any) is done. */
    async idle(): Promise<void> {
        await this.running;
    }

    /** The pass an Apple web service request is about, if its type, serial and secret all match. */
    async authorised(request: FastifyRequest, passType: string, serial: string): Promise<PassRow | undefined> {
        if (passType !== this.config.passTypeIdentifier) return undefined;
        const secret = /^ApplePass ([0-9a-f]{48})$/.exec(request.headers.authorization ?? "")?.[1];
        if (!secret) return undefined;
        const pass = await this.find(serial);
        return pass && sameSecret(pass.auth_token, secret) ? pass : undefined;
    }

    /** For Apple's web service: what the pass shows now, and the signed pass when it's wanted. */
    async current(pass: PassRow) {
        const state = await this.state(pass);
        return { ...state, bytes: () => (state.card ? this.bytes(state.card, state.changeTag) : Promise.resolve(undefined)) };
    }

    /** Keeps a device's push token, and the device's registration for this pass. True when it's new. */
    async register(serial: string, device: string, pushToken: string): Promise<"created" | "updated" | "full"> {
        return transaction(this.pool, async (db) => {
            // FOR NO KEY UPDATE: see publishOne.
            await db.query("SELECT 1 FROM web_wallet_passes WHERE serial = $1 FOR NO KEY UPDATE", [serial]);
            const devices = await db.query<{ n: number; mine: boolean }>(
                "SELECT COUNT(*)::int AS n, bool_or(device_id = $2) AS mine FROM web_wallet_registrations WHERE serial = $1",
                [serial, device],
            );
            const { n, mine } = devices.rows[0]!;
            if (!mine && n >= DEVICES_PER_PASS) return "full";
            const before = await db.query<{ push_token: string }>("SELECT push_token FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE", [device]);
            await db.query(
                `INSERT INTO web_wallet_devices (device_id, push_token) VALUES ($1, $2)
                 ON CONFLICT (device_id) DO UPDATE SET push_token = EXCLUDED.push_token, updated_at = now()`,
                [device, pushToken],
            );
            // A new token for a push still waiting: send it to the new token straight away.
            if (before.rows[0] && before.rows[0].push_token !== pushToken) {
                await db.query("UPDATE web_wallet_jobs SET next_attempt = now() WHERE device_id = $1", [device]);
            }
            await db.query(
                `INSERT INTO web_wallet_registrations (serial, device_id, push_token) VALUES ($1, $2, $3)
                 ON CONFLICT (serial, device_id) DO UPDATE SET push_token = EXCLUDED.push_token`,
                [serial, device, pushToken],
            );
            if (mine) return "updated";
            // The pass may have changed between its download and this registration; check it.
            await this.markChanged(db, { serial });
            return "created";
        });
    }

    async unregister(serial: string, device: string): Promise<void> {
        await transaction(this.pool, async (db) => {
            // The device first, as registering takes it, so a registration made meanwhile is seen.
            await db.query("SELECT 1 FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE", [device]);
            await db.query("DELETE FROM web_wallet_registrations WHERE serial = $1 AND device_id = $2", [serial, device]);
            await dropIfUnused(db, device);
        });
    }
}

/** After passes were deleted: forgets those of their devices that hold no passes anymore (push tokens and pushes). */
export async function forgetUnusedDevices(pool: pg.Pool, devices: string[]): Promise<void> {
    for (const device of devices) {
        await transaction(pool, async (db) => {
            await db.query("SELECT 1 FROM web_wallet_devices WHERE device_id = $1 FOR UPDATE", [device]);
            await dropIfUnused(db, device);
        });
    }
}

/** With the device's row locked: removes it and its push when no registration is left. */
async function dropIfUnused(db: pg.PoolClient, device: string) {
    const left = await db.query("SELECT 1 FROM web_wallet_registrations WHERE device_id = $1 LIMIT 1", [device]);
    if (left.rowCount) return;
    await db.query("DELETE FROM web_wallet_jobs WHERE device_id = $1", [device]);
    await db.query("DELETE FROM web_wallet_devices WHERE device_id = $1", [device]);
}

/** Apple's pass web service, under /v1/web/passkit. Wallet calls these itself; the website never does. */
export async function passkitRoutes(app: FastifyInstance, options: { wallet: WebWallet }) {
    const { wallet } = options;
    const { pool } = wallet;
    const logsPerIp = new RateLimiter(60, 3_600_000);
    type Registration = { Params: { device: string; passType: string; serial: string } };

    // Passes carry their secret: never let anything between here and the phone keep a copy.
    app.addHook("onRequest", async (_request, reply) => {
        reply.header("cache-control", "no-store");
    });

    app.post<Registration>("/v1/devices/:device/registrations/:passType/:serial", async (request, reply) => {
        const pass = await wallet.authorised(request, request.params.passType, request.params.serial);
        if (!pass) return reply.code(401).send();
        const pushToken = (request.body as { pushToken?: unknown } | undefined)?.pushToken;
        const { device } = request.params;
        if (typeof pushToken !== "string" || !PUSH_TOKEN.test(pushToken) || !deviceAllowed(device)) return reply.code(400).send();
        const saved = await wallet.register(pass.serial, device, pushToken);
        if (saved === "full") return reply.code(400).send();
        if (saved === "created") void wallet.kick();
        return reply.code(saved === "created" ? 201 : 200).send();
    });

    app.delete<Registration>("/v1/devices/:device/registrations/:passType/:serial", async (request, reply) => {
        const pass = await wallet.authorised(request, request.params.passType, request.params.serial);
        if (!pass) return reply.code(401).send();
        await wallet.unregister(pass.serial, request.params.device);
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
        // Checks the card first, so a change nobody marked yet (the business edited its card) is
        // never answered with "not modified".
        const now = await wallet.current(pass);
        if (!now.card) return reply.code(401).send();
        const etag = `"${now.changeTag}"`;
        reply.header("etag", etag).header("last-modified", now.updatedAt.toUTCString());
        const match = request.headers["if-none-match"];
        const since = Date.parse(String(request.headers["if-modified-since"] ?? ""));
        // HTTP dates are whole seconds; Last-Modified always moves on by at least one.
        const unchanged = match ? match === etag : !Number.isNaN(since) && Math.floor(now.updatedAt.getTime() / 1000) <= Math.floor(since / 1000);
        if (unchanged) return reply.code(304).send();
        return reply.header("content-type", "application/vnd.apple.pkpass").send(await now.bytes());
    });

    // Wallet reports problems with this service here. Worth reading when updates don't arrive. It
    // needs no secret, so it takes only a short list of strings, logs a few of them, and is limited.
    app.post("/v1/log", async (request, reply) => {
        const logs = (request.body as { logs?: unknown } | undefined)?.logs;
        if (!Array.isArray(logs) || logs.length > 100 || !logs.every((line) => typeof line === "string")) return reply.code(400).send();
        if (logs.length && logsPerIp.hit(request.ip) === undefined) {
            // Printable characters only, so a report can't forge log lines.
            const lines = (logs as string[]).slice(0, 5).map((line) => line.replace(/[^\x20-\x7e]/g, "?").slice(0, 200));
            request.log.warn({ count: logs.length, lines }, "Wallet reported problems");
        }
        return reply.code(200).send();
    });
}

/** Publishes marked passes and sends queued pushes every `intervalMs`, so nothing waits on a tap to catch up. */
export function scheduleWalletWorker(wallet: WebWallet, intervalMs = 15_000) {
    let stopped = false;
    const run = () => {
        if (!stopped) void wallet.kick();
    };
    const timer = setInterval(run, intervalMs);
    timer.unref();
    run();
    return {
        async stop() {
            stopped = true;
            clearInterval(timer);
            await wallet.idle();
        },
    };
}
