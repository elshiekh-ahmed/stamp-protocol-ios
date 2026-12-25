import assert from "node:assert/strict";
import test from "node:test";
import { archiveLiveTap } from "./archive-live-tap.mjs";

test("the archive is the no-account prototype, pinned to the checked server only if it has prototype mode on", async () => {
    let runs = 0;
    const run = (command, args, options) => {
        runs++;
        assert.equal(command, "xcodebuild");
        assert.ok(args.includes("LOYALTY_API_BASE_URL=https://joeyy.example.com"));
        assert.ok(args.includes("LOYALTY_PROTOTYPE_MODE=YES"));
        assert.ok(args.includes("Release"));
        assert.equal(options.shell, false);
        return { status: 0 };
    };
    const result = await archiveLiveTap("https://joeyy.example.com/", {
        run, request: async () => Response.json({
            status: "ok", factoryKeyTest: true, publicBaseURL: "https://joeyy.example.com", prototypeMode: true,
        }),
    });
    assert.equal(result.origin, "https://joeyy.example.com");
    // An account build never calls this server, so a server without prototype mode gets no archive.
    await assert.rejects(archiveLiveTap("https://joeyy.example.com", {
        run, request: async () => Response.json({
            status: "ok", factoryKeyTest: true, publicBaseURL: "https://joeyy.example.com",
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

test("one-session tunnel archives require explicit opt-in and a ready prototype server", async () => {
    const origin = "https://single-session.trycloudflare.com";
    let runs = 0;
    const run = () => { runs++; return { status: 0 }; };
    const request = async () => Response.json({
        status: "ok", factoryKeyTest: true, publicBaseURL: origin, prototypeMode: true,
    });
    await assert.rejects(archiveLiveTap(origin, { request, run }), /disposable/);
    await archiveLiveTap(origin, { allowTemporaryTunnel: true, request, run });
    assert.equal(runs, 1);
    await assert.rejects(archiveLiveTap(origin, {
        allowTemporaryTunnel: true, run,
        request: async () => Response.json({
            status: "ok", factoryKeyTest: true, publicBaseURL: origin, prototypeMode: false,
        }),
    }), /NATIVE_PROTOTYPE_MODE=1/);
    assert.equal(runs, 1);
});
