// The NFC backend's guest cards, reached through this site's own address (/nfc/ is passed on to the
// NFC API by nginx, deploy/nginx.conf), so the browser makes no cross-site calls. A stand programmed
// for the JOEYY app (picc_data in its link) is checked, stamped and turned into an Apple Wallet card
// by that backend, the same one the app uses. The browser keeps one secret guest token, like the app.

const BASE = '/nfc/api/v1';
const TOKEN_KEY = 'joeyy.nfc.guest';

/** One stamp card as the NFC backend describes it. */
export interface NfcCard {
  id: string;
  cafeId: string;
  cafeName: string;
  stamps: number;
  target: number;
  rewardsAvailable: number;
  updatedAt: string;
}

export class NfcError extends Error {
  /** HTTP status, or 0 when the request never reached the server. */
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

function savedToken(): string | null {
  try { return localStorage.getItem(TOKEN_KEY); } catch { return null; }
}

function saveToken(token: string | null) {
  try {
    if (token) localStorage.setItem(TOKEN_KEY, token);
    else localStorage.removeItem(TOKEN_KEY);
  } catch { /* Private browsing: the card still works for this visit. */ }
}

async function call<T>(method: string, path: string, options: { token?: string | null; body?: unknown } = {}): Promise<T> {
  let response: Response;
  try {
    response = await fetch(`${BASE}${path}`, {
      method,
      headers: {
        ...(options.token ? { Authorization: `Bearer ${options.token}` } : {}),
        ...(options.body === undefined ? {} : { 'Content-Type': 'application/json' }),
      },
      body: options.body === undefined ? undefined : JSON.stringify(options.body),
    });
  } catch {
    throw new NfcError(0, 'No connection');
  }
  if (!response.ok) {
    const detail = (await response.json().catch(() => ({}))) as { error?: string };
    throw new NfcError(response.status, typeof detail.error === 'string' ? detail.error : `HTTP ${response.status}`);
  }
  return (await response.json()) as T;
}

/** This browser's guest token: the saved one if the server still knows it, otherwise a new guest. */
async function guestToken(): Promise<string> {
  const saved = savedToken();
  if (saved) {
    try {
      return (await call<{ token: string }>('POST', '/prototype/session', { token: saved })).token;
    } catch (error) {
      if (!(error instanceof NfcError) || error.status !== 401) throw error;
      saveToken(null);
    }
  }
  const created = await call<{ token: string }>('POST', '/prototype/session');
  saveToken(created.token);
  return created.token;
}

/**
 * Sends the stand's link to be verified and stamped. The same `requestId` is safe to send again after a
 * dropped connection: the server returns the same stamp instead of adding another.
 */
export async function tap(url: string, requestId: string): Promise<{ card: NfcCard; duplicate: boolean }> {
  const token = await guestToken();
  return call('POST', '/taps', { token, body: { url, requestId } });
}

/** This browser's cards, or none if it has never tapped. */
export async function myCards(): Promise<NfcCard[]> {
  if (!savedToken()) return [];
  const token = await guestToken();
  return (await call<{ cards: NfcCard[] }>('GET', '/cards', { token })).cards;
}

/**
 * A short-lived address that opens this card's pass in Safari, which then offers Add to Apple Wallet.
 * Safari can't send the guest token with a plain link, so the server hands out this link instead.
 */
export async function walletPassPath(cardId: string): Promise<string> {
  const token = await guestToken();
  const { path } = await call<{ path: string }>('POST', `/cards/${encodeURIComponent(cardId)}/pass-link`, { token });
  return `/nfc${path}`;
}
