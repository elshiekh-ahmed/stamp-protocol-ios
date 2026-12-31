import { isDemo, isTestSite } from '../api';
import { el } from '../ui/dom';

/**
 * What the team hasn't decided yet. Write the answer here and it shows everywhere. Until then the demo
 * and the test site show a marked placeholder, and the prod site leaves the whole sentence out.
 */
const DECISIONS = {
  price: { placeholder: 'Price', answer: '' },
  standCost: { placeholder: 'Stand cost', answer: '' },
  trial: { placeholder: 'Trial length', answer: '' },
  leaving: { placeholder: 'Cancel terms', answer: '' },
  delivery: { placeholder: 'How and when the stand arrives', answer: '' },
  helpEmail: { placeholder: 'Help email', answer: '' },
  helpReply: { placeholder: 'Reply time', answer: '' },
  offline: { placeholder: 'What happens when the internet drops', answer: '' },
  missedStamp: { placeholder: 'What to do about a missed stamp', answer: '' },
};
type Decision = keyof typeof DECISIONS;

const showPlaceholders = isDemo || isTestSite;

/** Builds something out of answers. Null on the prod site while any of them is still open. */
export function decided<T extends Node>(keys: Decision[], build: (...answers: Node[]) => T): T | null {
  if (!showPlaceholders && keys.some((key) => !DECISIONS[key].answer)) return null;
  return build(...keys.map((key) => {
    const { answer, placeholder } = DECISIONS[key];
    return answer ? document.createTextNode(answer) : el('span', { class: 'undecided', title: 'Not decided yet' }, placeholder);
  }));
}
