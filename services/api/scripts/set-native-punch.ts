import { createPool, transaction } from "../src/db.ts";
import { normalizeUUID } from "../src/native/store.ts";
import { PUNCHES } from "../src/validation.ts";

// Explicit provisioning only: sets the shape a native cafe's stamps are drawn in, and redraws its Wallet passes.
const args = process.argv.slice(2);
const apply = args.includes("--apply");
const [cafeIDInput, punch] = args.filter((arg) => arg !== "--apply");
if (!cafeIDInput || !PUNCHES.includes(punch as (typeof PUNCHES)[number])) {
    throw new Error(`Usage: npm run native:set-punch -- CAFE_UUID SHAPE [--apply]. SHAPE is one of ${PUNCHES.join(", ")}; default dry-run.`);
}
const cafeID = normalizeUUID(cafeIDInput);
const pool = createPool(process.env, { max: 1 });
try {
    const cards = await transaction(pool, async (db) => {
        const cafe = await db.query("SELECT punch FROM native_cafes WHERE id=$1 FOR UPDATE", [cafeID]);
        if (!cafe.rowCount) throw new Error("Unknown native cafe.");
        const { rows } = await db.query<{ id: string }>("SELECT id FROM native_cards WHERE cafe_id=$1 ORDER BY id FOR UPDATE", [cafeID]);
        if (apply) {
            await db.query("UPDATE native_cafes SET punch=$2 WHERE id=$1", [cafeID, punch]);
            // A pass is redrawn when its card's version changes. Versions come from the events sequence, so the next
            // scan's version is still higher than this one.
            await db.query("UPDATE native_cards SET version=nextval(pg_get_serial_sequence('native_events','seq')) WHERE cafe_id=$1", [cafeID]);
        }
        return rows.length;
    });
    console.log(JSON.stringify({ mode: apply ? "applied" : "dry-run", punch, cards }));
} finally { await pool.end(); }
