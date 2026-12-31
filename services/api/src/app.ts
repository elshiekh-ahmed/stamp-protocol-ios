import Fastify, { LogController, type FastifyServerOptions } from "fastify";
import type pg from "pg";
import type { AuthConfig } from "./auth.ts";
import { ApiError } from "./errors.ts";
import { imageTooLarge, unsupportedImageType, type ImageStore } from "./images.ts";
import { devRoutes } from "./routes/dev.ts";
import { partnerRoutes } from "./routes/partner.ts";
import type { NativeServices } from "./native/index.ts";
import { nativeRoutes } from "./native/routes.ts";
import { placesRoutes } from "./routes/places.ts";
import { webRoutes, type TapLimits } from "./routes/web.ts";
import { signInRoutes, type SignInOptions } from "./signIn.ts";
import { tagVerifier, type TagVerifier } from "./tags.ts";
import { passkitRoutes, type WebWallet } from "./wallet/service.ts";

export interface AppOptions {
    pool: pg.Pool;
    auth: AuthConfig;
    images: ImageStore;
    /** Sign-in routes and the public signing key. Left out by tests that only need tokens. */
    signIn?: SignInOptions;
    /** Fastify's trustProxy, so rate limits see the client's IP behind a load balancer. */
    trustProxy?: FastifyServerOptions["trustProxy"];
    logger?: FastifyServerOptions["logger"];
    /** Verifies stand tap links (TAG_MODE). Left out, no tap verifies: production can't fall back to dev links. */
    tags?: TagVerifier;
    /** Website origins allowed to call CORS_PREFIXES with credentials (WEB_ORIGINS). */
    webOrigins?: string[];
    /** The web cookie's Secure flag. Off only with AUTH_MODE=dev, on plain http://localhost. */
    secureCookie?: boolean;
    /** Registers /v1/dev (AUTH_MODE=dev only). */
    devRoutes?: boolean;
    native?: NativeServices;
    /** Apple Wallet passes for the website's cards (WALLET_*). */
    wallet?: WebWallet;
    /** Limits on the website's taps and redeem windows; the defaults suit production. */
    tapLimits?: TapLimits;
}

/** Routes the website calls from its own origin, so CORS applies to them and nothing else. */
const CORS_PREFIXES = ["/v1/web", "/v1/places", "/v1/auth", "/v1/partner"];

const MAX_PROXY_HOPS = 10;

/**
 * TRUST_PROXY as Fastify's trustProxy, so rate limits see each phone's address instead of the proxy's. Unset or
 * "false": no proxy. "true": every proxy. A whole number: that many proxy hops (Azure's ingress is 1). Anything else:
 * comma-separated proxy addresses or CIDRs. A number goes in as a function, because Fastify reads the text "1" as the
 * address 0.0.0.1 and, since 5.12.8, a number as trusting nobody.
 */
export function trustProxyFromEnv(value: string | undefined): FastifyServerOptions["trustProxy"] {
    const text = value?.trim();
    if (!text || text === "false") return false;
    if (text === "true") return true;
    if (/^\d+$/.test(text)) {
        const hops = Number(text);
        if (hops > MAX_PROXY_HOPS) {
            throw new Error(`TRUST_PROXY must be true, false, a number of proxy hops (1-${MAX_PROXY_HOPS}), or comma-separated IP addresses and CIDR ranges.`);
        }
        return hops === 0 ? false : (_address: string, hop: number) => hop < hops;
    }
    return text;
}

/** The single backend application (spec section 2). Handlers are modules registered under /v1. */
export function buildApp({
    pool,
    auth,
    images,
    signIn,
    trustProxy = false,
    logger = false,
    tags = tagVerifier("sun"),
    webOrigins = [],
    secureCookie = true,
    devRoutes: dev = false,
    native,
    wallet,
    tapLimits,
}: AppOptions) {
    const app = Fastify({
        logger,
        trustProxy,
        // Every request gets its own ID for structured logs; client-supplied IDs are not trusted.
        genReqId: () => crypto.randomUUID(),
        requestIdHeader: false,
        bodyLimit: 64 * 1024,
        // Wallet path parameters contain device identifiers and pass serials. Never emit raw access URLs.
        logController: new LogController({
            disableRequestLogging: (request) =>
                ["/wallet/", "/api/v1/", "/v1/web/passkit/", "/v1/web/wallet/"].some((prefix) => request.url.startsWith(prefix)),
        }),
    });

    app.addHook("onSend", async (request, reply) => {
        reply.header("x-request-id", request.id);
    });

    // CORS for the website (docs/web-connect.md, decision 3): only the listed origins, with
    // credentials, and only on the routes it calls. Other origins get no CORS headers, so browsers
    // refuse to show them the response. Preflights are answered here, before routing.
    app.addHook("onRequest", async (request, reply) => {
        const path = request.url.split("?")[0]!;
        if (!CORS_PREFIXES.some((prefix) => path === prefix || path.startsWith(`${prefix}/`))) return;
        reply.header("vary", "Origin");
        const origin = request.headers.origin;
        if (!origin || !webOrigins.includes(origin)) return;
        reply.header("access-control-allow-origin", origin);
        reply.header("access-control-allow-credentials", "true");
        if (request.method === "OPTIONS") {
            reply.header("access-control-allow-methods", "GET, POST, PUT, DELETE");
            reply.header("access-control-allow-headers", "authorization, content-type");
            reply.header("access-control-max-age", "600");
            return reply.code(204).send();
        }
    });

    app.setErrorHandler((error, request, reply) => {
        if (error instanceof ApiError) {
            return reply.code(error.status).send({ error: error.code, message: error.message });
        }
        const status = (error as { statusCode?: number }).statusCode;
        if (request.routeOptions.config.imageUpload && (status === 413 || status === 415)) {
            const mapped = status === 413 ? imageTooLarge() : unsupportedImageType();
            return reply.code(mapped.status).send({ error: mapped.code, message: mapped.message });
        }
        if (status && status >= 400 && status < 500) {
            // Malformed JSON, wrong content type, or a body over the limit.
            return reply.code(status).send({ error: "invalidBody", message: "The request body couldn't be read." });
        }
        request.log.error({ err: error }, "unhandled error");
        return reply.code(500).send({ error: "internal", message: "Something went wrong. Try again." });
    });

    app.setNotFoundHandler((request, reply) => reply.code(404).send({ error: "notFound", message: "No such route." }));

    app.get("/healthz", async (request, reply) => {
        try {
            await pool.query("SELECT 1");
            return { status: "ok", nativeNfc: native ? { enabled: true, factoryKeyTest: native.factoryTest } : { enabled: false } };
        } catch (error) {
            request.log.error({ err: error }, "database health check failed");
            return reply.code(503).send({ status: "unavailable" });
        }
    });

    if (signIn) {
        app.register(signInRoutes, { prefix: "/v1/auth", ...signIn, pool });
        app.get("/.well-known/jwks.json", async (request, reply) => {
            reply.header("cache-control", "public, max-age=3600");
            return signIn.signer.jwks;
        });
    }
    app.register(partnerRoutes, { prefix: "/v1/partner", pool, auth, images, wallet });
    app.register(placesRoutes, { prefix: "/v1/places", pool, images });
    app.register(webRoutes, { prefix: "/v1/web", pool, images, tags, signIn, secureCookie, origins: webOrigins, claimUnknownStands: dev, wallet, tapLimits });
    if (wallet) app.register(passkitRoutes, { prefix: "/v1/web/passkit", wallet });
    if (dev) app.register(devRoutes, { prefix: "/v1/dev", pool, auth });
    if (images.routes) app.register(images.routes);
    if (native) app.register(nativeRoutes, native);

    // The Wallet worker logs through the app, like everything else.
    if (wallet) wallet.logger = app.log;
    return app;
}
