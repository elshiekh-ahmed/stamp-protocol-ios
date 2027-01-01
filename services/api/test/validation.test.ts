import assert from "node:assert/strict";
import { test } from "node:test";
import { ApiError } from "../src/errors.ts";
import { characterCount, contrast, parseBusiness, parseProgram, parseTheme, PRODUCTS, sameProgram, timeZones } from "../src/validation.ts";
import { validTheme } from "./helpers.ts";

const code = (fn: () => unknown) => {
    try {
        fn();
    } catch (error) {
        assert.ok(error instanceof ApiError);
        return error.code;
    }
    assert.fail("expected an ApiError");
};

test("every CardPalette preset in the app passes the 4.5:1 contrast rule", () => {
    // JOEYY/BusinessModels.swift CardPalette.all
    const presets = [
        ["#F7EFD9", "#2F241E", "#2F241E", "#F7EFD9"],
        ["#F5A174", "#351B13", "#5C2C20", "#FFE6D5"],
        ["#DDE9F2", "#213849", "#223844", "#DCE8F2"],
        ["#E8DFC8", "#353E2D", "#31382D", "#F0E7D2"],
        ["#F2CB58", "#443015", "#49391D", "#FFE6A5"],
        ["#CED9BA", "#283B2B", "#293D30", "#E0EACF"],
        ["#D6C9EC", "#342545", "#392A49", "#EEDFFB"],
    ] as const;
    for (const [lightPaper, lightInk, darkPaper, darkInk] of presets) {
        assert.doesNotThrow(() => parseTheme({ ...validTheme, lightPaper, lightInk, darkPaper, darkInk }));
    }
    assert.equal(Math.round(contrast("#000000", "#FFFFFF")), 21);
});

test("themes are normalized and rejected when invalid", () => {
    assert.equal(parseTheme({ ...validTheme, lightPaper: "#f7efd9" }).lightPaper, "#F7EFD9");
    assert.equal(code(() => parseTheme({ ...validTheme, lightInk: "#EEEEEE" })), "invalidTheme");
    assert.equal(code(() => parseTheme({ ...validTheme, darkInk: "F7EFD9" })), "invalidTheme");
    assert.equal(code(() => parseTheme({ ...validTheme, typeface: "comic" })), "invalidTheme");
    assert.equal(code(() => parseTheme({ ...validTheme, artwork: "paper" })), "invalidTheme");
    assert.equal(code(() => parseTheme({ ...validTheme, allowsMotion: "yes" })), "invalidTheme");
    assert.equal(code(() => parseTheme({ ...validTheme, punch: "surfboard" })), "invalidTheme");
    assert.equal(parseTheme({ ...validTheme, punch: "book" }).punch, "book");
    assert.deepEqual(parseTheme({ ...validTheme, punch: "bean" }), parseTheme(validTheme));
    assert.equal(code(() => parseTheme({ ...validTheme, look: "steps" })), "invalidTheme");
    assert.equal(code(() => parseTheme({ ...validTheme, mood: "gloomy" })), "invalidTheme");
    const styled = parseTheme({ ...validTheme, look: "cutOut", mood: "light" });
    assert.deepEqual([styled.look, styled.mood], ["cutOut", "light"]);
    assert.deepEqual(parseTheme({ ...validTheme, look: null, mood: "dark" }), parseTheme(validTheme));
    assert.deepEqual(parseTheme({ ...validTheme, products: ["cookieChip", "latteHeart"] }).products, ["cookieChip", "latteHeart"]);
    for (const product of PRODUCTS) assert.deepEqual(parseTheme({ ...validTheme, products: [product] }).products, [product]);
    assert.deepEqual(parseTheme({ ...validTheme, products: null }), parseTheme(validTheme));
    for (const products of [[], ["pizza"], [3], [null], "latteHeart", {}, ["latteHeart", "latteHeart"], PRODUCTS.slice(0, 5)]) {
        assert.equal(code(() => parseTheme({ ...validTheme, products })), "invalidTheme");
    }
    assert.equal(code(() => parseTheme({ ...validTheme, coverURL: "https://example.com/a.jpg" })), "invalidTheme");
});

test("program rules match ProgramDraft.validated()", () => {
    const base = { requiredPunches: 10, rewardDescription: "  One drink  ", theme: validTheme };
    assert.equal(parseProgram(base).rewardDescription, "One drink");
    assert.equal(code(() => parseProgram({ ...base, requiredPunches: 2 })), "invalidPunches");
    assert.equal(code(() => parseProgram({ ...base, requiredPunches: 13 })), "invalidPunches");
    assert.equal(code(() => parseProgram({ ...base, requiredPunches: 4.5 })), "invalidPunches");
    assert.equal(code(() => parseProgram({ ...base, rewardDescription: "   " })), "missingReward");
    assert.equal(code(() => parseProgram({ ...base, rewardDescription: "x".repeat(61) })), "rewardTooLong");
    assert.doesNotThrow(() => parseProgram({ ...base, rewardDescription: "x".repeat(60) }));
    // The business's own repeat-stamp limit is optional; absent or null means none.
    assert.equal(parseProgram(base).minMinutesBetweenStamps, null);
    assert.equal(parseProgram({ ...base, minMinutesBetweenStamps: null }).minMinutesBetweenStamps, null);
    assert.equal(parseProgram({ ...base, minMinutesBetweenStamps: 30 }).minMinutesBetweenStamps, 30);
    for (const minutes of [0, 1441, 2.5, "30"]) {
        assert.equal(code(() => parseProgram({ ...base, minMinutesBetweenStamps: minutes })), "invalidMinMinutes");
    }
});

test("changing only the picture or the stamp area is a change to publish", () => {
    const program = (theme: object) => parseProgram({ requiredPunches: 10, rewardDescription: "One drink", theme: { ...validTheme, ...theme } });
    const live = program({ look: "cutOut", mood: "light" });
    assert.equal(sameProgram(program({ look: "cutOut", mood: "light" }), live), true);
    assert.equal(sameProgram(program({ look: "checks", mood: "light" }), live), false);
    assert.equal(sameProgram(program({ look: "cutOut", mood: "dark" }), live), false);
});

test("changing the products or their order is a change to publish", () => {
    const program = (products?: unknown) => parseProgram({ requiredPunches: 10, rewardDescription: "One drink", theme: { ...validTheme, products } });
    const live = program(["latteHeart", "doughnutPink"]);
    assert.equal(sameProgram(program(["latteHeart", "doughnutPink"]), live), true);
    for (const other of [["doughnutPink", "latteHeart"], ["latteHeart"], undefined]) assert.equal(sameProgram(program(other), live), false);
    assert.equal(sameProgram(program(null), program()), true);
});

test("business rules match PartnerStore.saveBusiness", () => {
    assert.deepEqual(parseBusiness({ name: " Norema ", location: " Seattle " }), {
        name: "Norema",
        location: "Seattle",
        timeZone: "UTC",
    });
    assert.equal(code(() => parseBusiness({ name: "" })), "missingName");
    assert.equal(code(() => parseBusiness({ name: "x".repeat(41) })), "nameTooLong");
    assert.equal(code(() => parseBusiness({ name: "a", location: "x".repeat(121) })), "locationTooLong");
});

test("time zones are IANA names and aliases, saved as sent", () => {
    for (const zone of ["America/Los_Angeles", "Asia/Kolkata", "Asia/Calcutta", "Europe/Kyiv", "Europe/Kiev", "US/Pacific", "UTC"]) {
        assert.equal(parseBusiness({ name: "a", timeZone: zone }).timeZone, zone);
    }
    for (const zone of ["Mars/Olympus", "asia/kolkata", "+05:30", "Pacific Standard Time", "Factory", "", 5]) {
        assert.equal(code(() => parseBusiness({ name: "a", timeZone: zone })), "invalidTimeZone");
    }
    // Wallet art formats dates in the saved zone, so this Node must know every name on the list.
    for (const zone of timeZones) assert.doesNotThrow(() => new Intl.DateTimeFormat("en-US", { timeZone: zone }), zone);
});

test("limits count characters the way Swift does", () => {
    assert.equal(characterCount("☕️"), 1);
    assert.equal(characterCount("👩‍👩‍👧"), 1);
    assert.doesNotThrow(() => parseBusiness({ name: "☕️".repeat(40) }));
});
