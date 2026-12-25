import { spawnSync } from "node:child_process";
import { mkdir } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { checkNativeService } from "./check-native-service.mjs";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");

export async function archiveLiveTap(origin, {
    request = fetch,
    run = spawnSync,
    archivePath = resolve(root, ".build/native-release/JOEYY.xcarchive"),
    allowTemporaryTunnel = false,
} = {}) {
    const health = await checkNativeService(origin, request, { requirePrototype: true, allowTemporaryTunnel });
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
        "LOYALTY_PROTOTYPE_MODE=YES",
    ];
    const result = run("xcodebuild", args, { cwd: root, stdio: "inherit", shell: false });
    if (result.error) throw result.error;
    if (result.status !== 0) throw new Error(`The signed archive failed (exit ${result.status ?? "unknown"}).`);
    return { archivePath, ...health };
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
    try {
        const [origin, ...flags] = process.argv.slice(2);
        // An account build never calls this server, so the tool only makes the prototype and has the caller say so.
        if (new Set(flags).size !== flags.length || !flags.includes("--prototype") ||
            flags.some((flag) => !["--prototype", "--allow-temporary-tunnel"].includes(flag))) {
            throw new Error("Usage: node Tools/archive-live-tap.mjs HTTPS_ORIGIN --prototype [--allow-temporary-tunnel]");
        }
        if (flags.includes("--allow-temporary-tunnel")) {
            console.warn("ONE-SESSION TEST ONLY: keep this Mac and tunnel running. If the address changes, rebuild the app and replace its Wallet pass.");
        }
        const result = await archiveLiveTap(origin, { allowTemporaryTunnel: flags.includes("--allow-temporary-tunnel") });
        console.log(`Signed native Tap archive: ${result.archivePath}`);
        console.log("Anonymous NFC prototype; no customer sign-in. Not for production.");
        if (result.factoryKeyTest) console.log("Hardware-test service only; factory-key tags are not valid for valuable rewards.");
    } catch (error) {
        console.error(error instanceof Error ? error.message : "Native Tap archive failed.");
        process.exitCode = 1;
    }
}
