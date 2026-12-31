# Business site: backend contract

The business site (`/business`, code in `src/business/`) is where a restaurant owner signs in, makes
their card, links their stands and sees each day's visits. It calls the shared API in
`services/api`, as the partner app does. The full route list and rules are in
[services/api/README.md](../../../services/api/README.md) and
[docs/backend-spec.md](../../../docs/backend-spec.md) §3.1, §8.1, §8.4 and §8.5; stands and activity
are new in [docs/web-connect.md](../../../docs/web-connect.md). This page lists only what the site
uses and how.

The types are in `src/business/types.ts`, the client in `src/business/api.ts`, and the demo backend
that answers the same routes in `server/demo/partner.ts`. A route change updates all three and this
page together.

## Sign-in and session

- `POST /v1/auth/email/start` `{ email }` answers 202 `{ expiresIn, resendAfter }` and emails a
  6-digit code (the demo's is always 123456 and sends nothing).
- `POST /v1/auth/email/verify` `{ role: "partner", email, code }` answers
  `{ accessToken, tokenType, expiresIn, refreshToken }`.
- The access token stays in memory; the refresh token is kept in `localStorage`
  (`joeyy-partner-refresh`). After a reload, or on any 401, the client calls
  `POST /v1/auth/refresh` `{ refreshToken }` once and retries. Refresh tokens rotate and a reused
  one ends the session, so a refresh is shared within the page and serialized across tabs with a
  Web Lock.
- Signing out calls `POST /v1/auth/sign-out` `{ refreshToken }` and forgets both tokens.
- Every partner call sends `Authorization: Bearer <accessToken>`. Errors are `{ error, message }`;
  the site shows `message` for a refused change (4xx) and a connection hint otherwise.

## Screens

| Screen | Route |
| --- | --- |
| Any signed-in page | `GET /v1/partner/business` (404 `businessNotFound` means setup hasn't started), then `GET /v1/partner/program` (404 `programNotFound`) and `GET /v1/partner/stands` |
| Make your card | Nothing. The draft stays in `localStorage` (`joeyy-business-draft`) until it's published or the owner signs out |
| Setup: publish, Card page | `PUT /v1/partner/business` `{ name, location, timeZone }`, then `POST /v1/partner/program/versions` `{ requiredPunches, rewardDescription, theme, minMinutesBetweenStamps }`. The Card page leaves the wait out, which keeps the live one. The time zone is the browser's on first save and kept after that, since leaving it out resets it to UTC. `theme.coverKey` carries the live cover forward. `409 unchangedProgram` reads as "nothing changed" |
| Setup: ask for a stand | `PUT /v1/partner/stands/request` `{ address }` (1 to 200 characters). Asking again replaces the address, and linking a stand closes the request |
| Setup: link a stand | `POST` / `DELETE /v1/partner/stands/pairing`, then `GET /v1/partner/stands` every 2 seconds until a new stand shows up |
| Today | `GET /v1/partner/dashboard?from&to` for the last 7 days and the 7 before, and `GET /v1/partner/activity?from&to` for today's list. Ranges are in the browser's time zone, sent as UTC instants |
| Settings | `POST /v1/partner/stands/{standId}/turn-off`, `PUT` / `DELETE /v1/partner/pause`, and a publish of the live card, read again first, with a new `minMinutesBetweenStamps` |

Every stands answer carries `request` (the open one, `{ address, requestedAt }`, or null) and `paused`.

## Stand requests

A request is saved on the business and nothing is sent to anyone. Linking a stand closes it and clears the address.
Until there's a tool for it, whoever sends stands reads the ones not packed yet from the database:

```sql
SELECT name, stand_address, stand_requested_at FROM businesses b
WHERE stand_requested_at IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM readers r WHERE r.business_id = b.id AND r.kind = 'stand' AND r.status = 'allocated')
ORDER BY stand_requested_at;
```

The API log says that a request came in, never the address.

## Preview buttons

- **Preview: touch the stand** calls `POST /v1/dev/stands/touch`, which only the development API
  (`AUTH_MODE=dev`) and the demo answer. Shown in the demo build and the Vite dev server, never in a
  prod build.
- **Preview: a customer taps** calls the demo-only `POST /api/demo/stamp` with the business ID, because
  the partner API doesn't reveal a stand's tag UID. Demo build only.

## Rules worth knowing

- **A card must be readable.** `requiredPunches` 3 to 12, the reward 1 to 60 characters, the name 1
  to 40, the location at most 120, and the light and dark paper/ink pairs at least 4.5:1. The site
  only offers papers that pass, but the server decides.
- **Publishing makes a new version.** Cards with stamps keep their version until they're full; empty
  cards move to the new one.
- **The wait between stamps** applies to every card as soon as it's saved. Leaving `minMinutesBetweenStamps` out of a
  publish keeps the live wait, as the Card page does and the iPhone partner app must, since it doesn't know the setting;
  null removes it.
- **Pausing** stops new stamps. A tap answers `tagNotActive` with `paused: true`. Cards are kept, and rewards already
  earned still work.
- **Diners stay anonymous.** Activity lists visits by time and stamp number, never who.

## Not built yet

- Taking payment, trials, and telling the owner a stand has been sent.
- Closing an account from the site.
- Logo and cover uploads (`POST /v1/partner/images`) and notifications on the web.
- Kit claim codes, staff accounts, opening hours, more than one location, renaming a stand. A turned-off stand
  stays off for good: JOEYY sends a replacement.
