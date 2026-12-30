import { spawnSync } from "node:child_process";
import { mkdir } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { checkAccountCards, checkNativeService } from "./check-native-service.mjs";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");

export async function archiveLiveTap(origin, {
    request = fetch,
    run = spawnSync,
    archivePath = resolve(root, ".build/native-release/JOEYY.xcarchive"),
    prototypeMode = false,
    allowTemporaryTunnel = false,
    // More xcodebuild arguments, for example DEVELOPMENT_TEAM=…, CURRENT_PROJECT_VERSION=… or the App Store
    // Connect API key flags (.github/workflows/testflight.yml). Added last, so they win over the defaults.
    extraArgs = [],
} = {}) {
    if (typeof prototypeMode !== "boolean") throw new Error("prototypeMode must be true or false.");
    if (!Array.isArray(extraArgs) || extraArgs.some((arg) => typeof arg !== "string")) {
        throw new Error("extraArgs must be a list of strings.");
    }
    if (extraArgs.some((arg) => /^(LOYALTY_API_BASE_URL|LOYALTY_PROTOTYPE_MODE|JOEYY_API_BASE_URL)=/.test(arg))) {
        throw new Error("The service address and prototype mode come from the checked server, not extra arguments.");
    }
    const health = await checkNativeService(origin, request, { requirePrototype: prototypeMode, allowTemporaryTunnel });
    if (!prototypeMode) await checkAccountCards(health.origin, request);
    await mkdir(dirname(archivePath), { recursive: true });
    const args = [
        "-project", "JOEYY.xcodeproj", "-scheme", "JOEYY",
        "-configuration", "Release", "-destination", "generic/platform=iOS",
        "-archivePath", archivePath,
        "-derivedDataPath", resolve(root, ".build/native-release/DerivedData"),
        "-jobs", "1", "-allowProvisioningUpdates", "archive",
        "CODE_SIGN_STYLE=Automatic", "COMPILER_INDEX_STORE_ENABLE=NO",
        "OTHER_SWIFT_FLAGS=$(inherited) -j1",
        `LOYALTY_API_BASE_URL=${health.origin}`,
        `LOYALTY_PROTOTYPE_MODE=${prototypeMode ? "YES" : "NO"}`,
        // An account build signs in and reads its cards here, so it must be the server just checked.
        ...(prototypeMode ? [] : [`JOEYY_API_BASE_URL=${health.origin}`]),
        ...extraArgs,
    ];
    const result = run("xcodebuild", args, { cwd: root, stdio: "inherit", shell: false });
    if (result.error) throw result.error;
    if (result.status !== 0) throw new Error(`The signed archive failed (exit ${result.status ?? "unknown"}).`);
    return { archivePath, ...health, prototypeMode };
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
    try {
        const argv = process.argv.slice(2);
        const split = argv.indexOf("--");
        const [origin, ...flags] = split === -1 ? argv : argv.slice(0, split);
        const extraArgs = split === -1 ? [] : argv.slice(split + 1);
        if (new Set(flags).size !== flags.length || flags.some((flag) => !["--prototype", "--allow-temporary-tunnel"].includes(flag))) {
            throw new Error("Usage: node Tools/archive-live-tap.mjs HTTPS_ORIGIN [--prototype [--allow-temporary-tunnel]] [-- XCODEBUILD_ARGS...]");
        }
        if (flags.includes("--allow-temporary-tunnel")) {
            console.warn("ONE-SESSION TEST ONLY: keep this Mac and tunnel running. If the address changes, rebuild the app and replace its Wallet pass.");
        }
        const result = await archiveLiveTap(origin, {
            prototypeMode: flags.includes("--prototype"),
            allowTemporaryTunnel: flags.includes("--allow-temporary-tunnel"),
            extraArgs,
        });
        console.log(`Signed native Tap archive: ${result.archivePath}`);
        if (result.prototypeMode) console.log("Anonymous NFC prototype; no customer sign-in. Not for production.");
        if (result.factoryKeyTest) console.log("Hardware-test service only; factory-key tags are not valid for valuable rewards.");
    } catch (error) {
        console.error(error instanceof Error ? error.message : "Native Tap archive failed.");
        process.exitCode = 1;
    }
}
