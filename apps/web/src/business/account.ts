import { navigate } from '../router';
import { loading } from '../screens/shared';
import { createPartnerApi, PartnerError, type LiveProgram, type PartnerApi, type PartnerBusiness, type Stands } from './api';
import { firstDraft, type Draft } from './card-form';
import { page } from './frame';
import { el } from '../ui/dom';

// Who is signed in, what they've set up, and the card they're still making.

let api: PartnerApi | undefined;
export const partnerApi = () => (api ??= createPartnerApi());

/** What the owner has set up so far. */
export interface Account extends Stands {
  business: PartnerBusiness | null;
  program: LiveProgram | null;
}
/** An owner whose card is published. */
export type OpenAccount = Account & { business: PartnerBusiness; program: LiveProgram };

export const workingStands = (account: Stands) => account.stands.filter((stand) => stand.status === 'active');
export const homeFor = (account: Account) => (account.program ? '/business/today' : restoreDraft() ? '/business/setup' : '/business/make');

/** The API's own words for a refused change, or a connection hint when there was no answer. */
export const problemText = (problem: unknown, fallback: string) =>
  problem instanceof PartnerError && problem.status >= 400 && problem.status < 500 ? problem.message : fallback;

/** The signed-in owner's account, or null when this browser has no session (or it ended). */
export async function loadAccount(): Promise<Account | null> {
  const partner = partnerApi();
  if (!partner.hasSession()) return null;
  try {
    const business = await partner.business();
    if (!business) return { business, program: null, stands: [], pairing: null, request: null, paused: false };
    const [program, stands] = await Promise.all([partner.program(), partner.stands()]);
    return { business, program, ...stands };
  } catch (problem) {
    if (problem instanceof PartnerError && problem.status === 401) return null;
    throw problem;
  }
}

/** The signed-in account, or a trip to sign-in. */
export async function signedIn(label: string) {
  try {
    const account = await loading(loadAccount(), label);
    if (!account) navigate('/business/sign-in', { replace: true });
    return account;
  } catch {
    page({}, el('section', { class: 'own-head' },
      el('h1', { class: 'headline' }, 'Can’t reach JOEYY'),
      el('p', { class: 'subline' }, 'Check your connection, then try again.')),
    el('div', { class: 'own-actions' }, el('button', { class: 'button button-primary', type: 'button', onclick: () => window.location.reload() }, 'Try again')));
    return null;
  }
}

/** The signed-in owner with a published card, or a trip to wherever they left off. */
export async function openAccount(label: string) {
  const account = await signedIn(label);
  if (!account) return null;
  if (account.program) return account as OpenAccount;
  navigate(homeFor(account), { replace: true });
  return null;
}

// ---------- The card being made ----------

// Made before signing in, so it waits in this browser until it's published, and goes at sign-out.
// Nothing in it is secret: it becomes the public card.
const DRAFT_KEY = 'joeyy-business-draft';
let draft: Draft | undefined;

/** The card this browser is part-way through, once it has a name. */
export function restoreDraft(): Draft | undefined {
  if (!draft) {
    try {
      draft = (JSON.parse(localStorage.getItem(DRAFT_KEY) ?? 'null') as Draft | null) ?? undefined;
    } catch {
      /* Storage off, or not ours: start again. */
    }
  }
  return draft?.name.trim() ? draft : undefined;
}

export function currentDraft(business: PartnerBusiness | null) {
  return restoreDraft() ?? (draft ??= { ...firstDraft(), name: business?.name ?? '', location: business?.location ?? '' });
}

export function keepDraft() {
  try {
    localStorage.setItem(DRAFT_KEY, JSON.stringify(draft));
  } catch {
    /* Storage off: the draft lasts as long as this page. */
  }
}

export function forgetDraft() {
  draft = undefined;
  try {
    localStorage.removeItem(DRAFT_KEY);
  } catch {
    /* Nothing kept. */
  }
}

/** Saves the place's name and location. The time zone is the browser's at first, then kept as it is. */
export function saveBusiness(business: PartnerBusiness | null, from: Draft) {
  return partnerApi().saveBusiness({
    name: from.name.trim(),
    location: from.location.trim(),
    timeZone: business?.timeZone ?? (Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'),
  });
}
