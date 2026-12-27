import assert from "node:assert/strict";
import test from "node:test";
import { archiveLiveTap } from "./archive-live-tap.mjs";

/** A healthy server; `cards` is what /v1/customer/cards answers without a sign-in (401 when it is switched on). */
const server = (cards = 401) => async (url) => url.endsWith("/v1/customer/cards")
    ? new Response(null, { status: cards })
    : Response.json({ status: "ok", factoryKeyTest: true, publicBaseURL: "https://joeyy.example.com" });

test("archive pins the checked service origin instead of an old local build setting", async () => {
    let runs = 0;
    const result = await archiveLiveTap("https://joeyy.example.com/", {
        request: server(),
        run: (command, args, options) => {
            runs++;
            assert.equal(command, "xcodebuild");
            assert.ok(args.includes("LOYALTY_API_BASE_URL=https://joeyy.example.com"));
            assert.ok(args.includes("LOYALTY_PROTOTYPE_MODE=NO"));
            assert.ok(args.includes("JOEYY_API_BASE_URL=https://joeyy.example.com"));
            assert.ok(args.includes("Release"));
            assert.equal(options.shell, false);
            return { status: 0 };
        },
    });

    assert.equal(runs, 1);
    assert.equal(result.origin, "https://joeyy.example.com");
});

test("an account archive needs a server with account cards switched on", async () => {
    let runs = 0;
    const run = () => { runs++; return { status: 0 }; };
    await assert.rejects(archiveLiveTap("https://joeyy.example.com", { request: server(404), run }), /account cards switched on \(HTTP 404\)/);
    assert.equal(runs, 0);
});

test("prototype archives pin no-account mode only after checking server capability", async () => {
    let runs = 0;
    const run = (_command, args) => {
        runs++;
        assert.ok(args.includes("LOYALTY_PROTOTYPE_MODE=YES"));
        assert.ok(!args.some((arg) => arg.startsWith("JOEYY_API_BASE_URL=")));
        return { status: 0 };
    };
    const request = async () => Response.json({
        status: "ok", factoryKeyTest: true, publicBaseURL: "https://joeyy.example.com", prototypeMode: true,
    });
    const result = await archiveLiveTap("https://joeyy.example.com", { prototypeMode: true, request, run });
    assert.equal(result.prototypeMode, true);
    await assert.rejects(archiveLiveTap("https://joeyy.example.com", {
        prototypeMode: true, run, request: async () => Response.json({
            status: "ok", factoryKeyTest: true, publicBaseURL: "https://joeyy.example.com", prototypeMode: false,
        }),
    }), /NATIVE_PROTOTYPE_MODE=1/);
    assert.equal(runs, 1);
});

test("unready or disposable endpoints cannot produce an apparently shippable archive", async () => {
    let runs = 0;
    const run = () => { runs++; return { status: 0 }; };
    await assert.rejects(
        archiveLiveTap("https://expired.trycloudflare.com", { run }),
        /disposable/,
    );
    await assert.rejects(
        archiveLiveTap("https://joeyy.example.com", {
            run, request: async () => new Response(null, { status: 503 }),
        }),
        /HTTP 503/,
    );
    await assert.rejects(
        archiveLiveTap("https://joeyy.example.com", {
            run, request: async () => Response.json({
                status: "ok", factoryKeyTest: true, publicBaseURL: "https://stale.example.com",
            }),
        }),
        /PUBLIC_BASE_URL must match/,
    );
    assert.equal(runs, 0);
});

test("extra xcodebuild arguments come last but cannot replace the checked service settings", async () => {
    const request = server();
    let seen;
    await archiveLiveTap("https://joeyy.example.com", {
        request,
        extraArgs: ["DEVELOPMENT_TEAM=TEAM123", "CURRENT_PROJECT_VERSION=101"],
        run: (_command, args) => { seen = args; return { status: 0 }; },
    });
    assert.deepEqual(seen.slice(-2), ["DEVELOPMENT_TEAM=TEAM123", "CURRENT_PROJECT_VERSION=101"]);
    let runs = 0;
    const run = () => { runs++; return { status: 0 }; };
    await assert.rejects(archiveLiveTap("https://joeyy.example.com", {
        request, run, extraArgs: ["LOYALTY_API_BASE_URL=https://other.example.com"],
    }), /checked server/);
    await assert.rejects(archiveLiveTap("https://joeyy.example.com", {
        request, run, extraArgs: ["LOYALTY_PROTOTYPE_MODE=YES"],
    }), /checked server/);
    await assert.rejects(archiveLiveTap("https://joeyy.example.com", {
        request, run, extraArgs: ["JOEYY_API_BASE_URL=https://other.example.com"],
    }), /checked server/);
    assert.equal(runs, 0);
});

test("one-session tunnel archives require both explicit opt-in and a ready prototype server", async () => {
    const origin = "https://single-session.trycloudflare.com";
    let runs = 0;
    const run = () => { runs++; return { status: 0 }; };
    const request = async () => Response.json({
        status: "ok", factoryKeyTest: true, publicBaseURL: origin, prototypeMode: true,
    });
    await assert.rejects(archiveLiveTap(origin, { prototypeMode: true, request, run }), /disposable/);
    await assert.rejects(archiveLiveTap(origin, { allowTemporaryTunnel: true, request, run }), /only for an explicit/);
    await archiveLiveTap(origin, { prototypeMode: true, allowTemporaryTunnel: true, request, run });
    assert.equal(runs, 1);
    await assert.rejects(archiveLiveTap(origin, {
        prototypeMode: true, allowTemporaryTunnel: true, run,
        request: async () => Response.json({
            status: "ok", factoryKeyTest: true, publicBaseURL: origin, prototypeMode: false,
        }),
    }), /NATIVE_PROTOTYPE_MODE=1/);
    assert.equal(runs, 1);
});
