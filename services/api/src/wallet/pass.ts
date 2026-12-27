import { createPrivateKey, X509Certificate } from "node:crypto";
import { connect, type ClientHttp2Session } from "node:http2";
import { PKPass } from "passkit-generator";
import { initials, joeyyIcon, monogram, strip } from "./art.ts";

// Apple Wallet passes for the website's cards: signing a .pkpass, and the empty push that tells
// Wallet a pass changed. Signing needs an Apple Pass Type ID certificate (WALLET_* in .env.example).

export interface WalletConfig {
    passTypeIdentifier: string;
    teamIdentifier: string;
    /** HTTPS origin of this API, e.g. https://api-dev.thejoeyy.site. Wallet calls its web service here. */
    publicBaseURL: string;
    signerCert: Buffer;
    signerKey: Buffer;
    signerKeyPassphrase?: string;
    wwdr: Buffer;
    /** When the signing certificate stops working; pushes fail after it. */
    certificateExpires?: Date;
}

/** A PEM, or the PEM in base64 (easier to keep in one environment variable). */
function pem(value: string, name: string): Buffer {
    const text = value.includes("-----BEGIN") ? value : Buffer.from(value, "base64").toString("utf8");
    if (!text.includes("-----BEGIN")) throw new Error(`${name} must be a PEM, or a PEM in base64`);
    return Buffer.from(text);
}

const NAMES = ["WALLET_PASS_TYPE_ID", "WALLET_TEAM_ID", "WALLET_SIGNER_CERT", "WALLET_SIGNER_KEY", "WALLET_WWDR_CERT", "PUBLIC_BASE_URL"] as const;

/**
 * Apple Wallet is on when WALLET_PASS_TYPE_ID is set; it then needs all of NAMES. Without it the
 * website's "Add to Apple Wallet" answers with no link and the page says Wallet is coming.
 */
export function walletFromEnv(env: NodeJS.ProcessEnv = process.env): WalletConfig | undefined {
    if (!env.WALLET_PASS_TYPE_ID) return undefined;
    const missing = NAMES.filter((name) => !env[name]);
    if (missing.length) throw new Error(`Apple Wallet needs ${missing.join(", ")}`);
    const config: WalletConfig = {
        passTypeIdentifier: env.WALLET_PASS_TYPE_ID,
        teamIdentifier: env.WALLET_TEAM_ID!,
        publicBaseURL: env.PUBLIC_BASE_URL!.replace(/\/$/, ""),
        signerCert: pem(env.WALLET_SIGNER_CERT!, "WALLET_SIGNER_CERT"),
        signerKey: pem(env.WALLET_SIGNER_KEY!, "WALLET_SIGNER_KEY"),
        ...(env.WALLET_SIGNER_KEY_PASSPHRASE ? { signerKeyPassphrase: env.WALLET_SIGNER_KEY_PASSPHRASE } : {}),
        wwdr: pem(env.WALLET_WWDR_CERT!, "WALLET_WWDR_CERT"),
    };
    if (!/^pass\.[A-Za-z0-9.-]+$/.test(config.passTypeIdentifier)) throw new Error("WALLET_PASS_TYPE_ID must look like pass.com.example.card");
    if (!/^[A-Z0-9]{10}$/.test(config.teamIdentifier)) throw new Error("WALLET_TEAM_ID must be the 10-character Apple team ID");
    if (!/^https:\/\/[^/]+$/.test(config.publicBaseURL)) throw new Error("PUBLIC_BASE_URL must be an https:// origin (Wallet only calls HTTPS)");
    let cert: X509Certificate;
    try {
        cert = new X509Certificate(config.signerCert);
        new X509Certificate(config.wwdr);
        if (!cert.checkPrivateKey(createPrivateKey({ key: config.signerKey, passphrase: config.signerKeyPassphrase }))) throw new Error();
    } catch {
        throw new Error("The Wallet certificate, key and passphrase don't match, or one isn't readable");
    }
    if (Date.parse(cert.validTo) <= Date.now()) throw new Error(`The Wallet certificate expired on ${cert.validTo}`);
    return { ...config, certificateExpires: new Date(Date.parse(cert.validTo)) };
}

export interface PassCard {
    serial: string;
    /** The secret Wallet sends back to the web service for this pass. */
    authenticationToken: string;
    businessId: string;
    name: string;
    location: string;
    timeZone: string;
    reward: string;
    punches: number;
    required: number;
    rewardsReady: number;
    paper: string;
    ink: string;
    /** Visit dates for the stamps on the open card, oldest first (ISO). */
    dates: string[];
}

function hex(color: string): [number, number, number] {
    const value = parseInt(color.replace("#", ""), 16);
    return [(value >> 16) & 255, (value >> 8) & 255, value & 255];
}

const rgb = (color: string, alpha = 1, over = "#FFFFFF") => {
    const [r, g, b] = hex(color);
    const [br, bg, bb] = hex(over);
    const mix = (front: number, back: number) => Math.round(front * alpha + back * (1 - alpha));
    return `rgb(${mix(r, br)}, ${mix(g, bg)}, ${mix(b, bb)})`;
};

/** The pass in the passport look: the business's paper and ink, a strip of stamps, the reward. */
export async function buildApplePass(config: WalletConfig, card: PassCard): Promise<Buffer> {
    const left = card.required - card.punches;
    const lastVisit = card.dates.at(-1);
    const ready = card.rewardsReady > 0;
    const passJson = {
        formatVersion: 1,
        passTypeIdentifier: config.passTypeIdentifier,
        teamIdentifier: config.teamIdentifier,
        organizationName: "JOEYY",
        serialNumber: card.serial,
        webServiceURL: `${config.publicBaseURL}/v1/web/passkit`,
        authenticationToken: card.authenticationToken,
        description: `${card.name} stamp card`,
        logoText: card.name,
        backgroundColor: rgb(card.paper),
        foregroundColor: rgb(card.ink),
        // Labels a step quieter than values: the ink, faded toward the paper.
        labelColor: rgb(card.ink, 0.62, card.paper),
        sharingProhibited: true,
        storeCard: {
            // The header is all that shows while the pass sits in the Wallet stack, so a ready reward
            // takes it over from the visit count.
            headerFields: [
                ready
                    ? { key: "status", label: "Reward", value: "Ready" }
                    : { key: "status", label: "Visits", value: `${card.punches}/${card.required}` },
            ],
            secondaryFields: [
                { key: "reward", label: ready ? "Ready to use" : "Next reward", value: card.reward },
                ready
                    ? {
                          key: "count",
                          label: card.rewardsReady > 1 ? "Rewards" : "Visits",
                          value: card.rewardsReady > 1 ? String(card.rewardsReady) : `${card.punches}/${card.required}`,
                          textAlignment: "PKTextAlignmentRight",
                      }
                    : { key: "count", label: "To go", value: String(left), textAlignment: "PKTextAlignmentRight" },
            ],
            backFields: [
                {
                    key: "open",
                    label: "Your card",
                    value: `${config.publicBaseURL}/c?open=${card.businessId}`,
                    attributedValue: `<a href="${config.publicBaseURL}/c?open=${card.businessId}">Open my JOEYY card</a>`,
                },
                ...(lastVisit
                    ? [{ key: "last", label: "Last visit", value: new Intl.DateTimeFormat("en-US", { month: "short", day: "numeric", timeZone: card.timeZone }).format(new Date(lastVisit)) }]
                    : []),
                ...(card.location ? [{ key: "place", label: "Where", value: card.location }] : []),
                // When the pass updates, Wallet shows changeMessage as a notification. It's only set while a
                // reward is ready, and the value stays the same until it's used, so later stamps stay quiet.
                ready
                    ? { key: "news", label: "Reward", value: `${card.reward} is ready at ${card.name}. Use it at the counter.`, changeMessage: "%@" }
                    : { key: "news", label: "Progress", value: `${left} ${left === 1 ? "stamp" : "stamps"} to your next reward.` },
                { key: "how", label: "How it works", value: "Tap the JOEYY stand at the counter after you pay. Each visit adds a stamp." },
                { key: "honoured", label: "Rewards", value: `Set and honoured by ${card.name}.` },
            ],
        },
    };
    const art = { businessId: card.businessId, punches: card.punches, required: card.required, paper: card.paper, ink: card.ink, dates: card.dates, timeZone: card.timeZone };
    const pass = new PKPass(
        {
            "pass.json": Buffer.from(JSON.stringify(passJson)),
            "icon.png": joeyyIcon(29),
            "icon@2x.png": joeyyIcon(58),
            "icon@3x.png": joeyyIcon(87),
            "logo.png": monogram(initials(card.name), card.ink, 1),
            "logo@2x.png": monogram(initials(card.name), card.ink, 2),
            "logo@3x.png": monogram(initials(card.name), card.ink, 3),
            "strip.png": strip(art, 1),
            "strip@2x.png": strip(art, 2),
            "strip@3x.png": strip(art, 3),
        },
        {
            wwdr: config.wwdr,
            signerCert: config.signerCert,
            signerKey: config.signerKey,
            ...(config.signerKeyPassphrase ? { signerKeyPassphrase: config.signerKeyPassphrase } : {}),
        },
    );
    return pass.getAsBuffer();
}

// Pushes -------------------------------------------------------------------------------------

export interface PushResult {
    status: number;
    reason?: string;
}

/** Sends the empty "this pass changed" push to one device; Wallet then asks which passes changed. */
export type PassPusher = (pushToken: string) => Promise<PushResult>;

/** Apple's push tokens are hex (64 characters today); at most 200, what the database keeps. */
export const PUSH_TOKEN = /^[0-9a-fA-F]{32,200}$/;

/**
 * Pushes through Apple's production push service (Wallet always uses it), authenticated with the
 * Pass Type ID certificate. One HTTP/2 connection, reopened when it drops.
 */
export function applePusher(config: WalletConfig): PassPusher {
    let session: ClientHttp2Session | undefined;
    const apns = () => {
        if (session && !session.closed && !session.destroyed) return session;
        session = connect("https://api.push.apple.com", {
            cert: config.signerCert,
            key: config.signerKey,
            ...(config.signerKeyPassphrase ? { passphrase: config.signerKeyPassphrase } : {}),
        });
        session.on("error", () => (session = undefined));
        session.on("goaway", () => (session = undefined));
        session.unref();
        return session;
    };
    return (pushToken) =>
        new Promise((resolve) => {
            // The token goes into the request path: only ever hex, as Apple's tokens are.
            if (!PUSH_TOKEN.test(pushToken)) {
                resolve({ status: 400, reason: "BadDeviceToken" });
                return;
            }
            let request;
            try {
                request = apns().request({
                    ":method": "POST",
                    ":path": `/3/device/${pushToken}`,
                    "apns-topic": config.passTypeIdentifier,
                    "content-type": "application/json",
                });
            } catch (error) {
                resolve({ status: 0, reason: (error as Error).message });
                return;
            }
            let status = 0;
            let body = "";
            request.setEncoding("utf8");
            request.on("response", (headers) => (status = Number(headers[":status"])));
            request.on("data", (chunk: string) => (body += chunk));
            request.on("end", () => {
                let reason: string | undefined;
                try {
                    reason = body ? (JSON.parse(body) as { reason?: string }).reason : undefined;
                } catch {
                    reason = body || undefined;
                }
                resolve({ status, ...(reason ? { reason } : {}) });
            });
            request.on("error", (error) => resolve({ status: 0, reason: error.message }));
            request.setTimeout(10_000, () => request.close());
            request.end("{}");
        });
}
