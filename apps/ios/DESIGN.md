# JOEYY design rules

Read this before changing anything people see in the iOS app. It is the taste of the app, written down, so every
change pulls in the same direction. When a rule here and a habit disagree, the rule wins.

## Personality: playful, like Duolingo

JOEYY should feel like a game you're winning, not a bank statement. Every coffee is progress, and the app should
cheer for it.

- **Joyful, not childish.** Bright colours, round shapes and bouncy motion, but the information stays clear.
- **Celebrate progress.** A stamp, a full card and a reward are moments. They get motion, vibration and a happy line
  of copy, never just a number changing.
- **Friendly voice.** Short, warm and a little cheeky: "Nice! 3 more to a free coffee ☕️", not "Stamp added. 3
  remaining." Never cute in errors: say what went wrong and what to do.

## The look

- **Type:** SF Rounded everywhere except printed cards (`.fontDesign(.rounded)` on the root view). Headlines heavy (`.bold` / `.heavy`),
  big and tight. Body text regular. Numbers that matter (stamps, counts) are large and bold.
- **Colour:** saturated and confident. One bright main colour per moment, on a light, clean background. Each cafe's
  own colour is used generously on its card. Grey is for small print only, never for whole screens.
- **60-30-10:** about 60% calm base (cream and white), 30% the brand orange (titles, main buttons, cafe cards),
  10% teal. **Teal only ever means "you've earned something"**: rewards, the gift slot, "Card full!", "Ready to
  claim", reward banners (`RewardBanner`, `Color.reward`, `Color.rewardSurface`). Don't use it for ordinary
  buttons or decoration, or it stops meaning anything. Everyday text is espresso (`Color.espresso`), not black.
  Measured on 2026-12-20 across Tap, Home, Redeemed, Search and You: base 65%, orange 22%, teal 8%.
- **Shapes:** generous corner radius (16–24 pt on cards, fully round on buttons and chips). No hairline borders as
  the main way to separate things; use colour and space.
- **Chunky buttons:** main buttons are big (at least 52 pt tall), fully rounded, bold rounded text, with a darker
  "lip" under them (a solid bottom edge, like Duolingo's) that presses down when tapped.
- **Cards are objects.** A loyalty card looks like a real, collectible card: the cafe's colour, its logo, big stamp
  slots that fill in. Never a plain list row.
- **Space:** roomy. 20 pt screen margins, 16 pt between things in a group, 28+ pt between groups.
- **Icons:** SF Symbols in `.fill` style, often in a coloured round badge, not thin outlines floating alone.

## Motion and feel

- **Springs, not fades.** Default to `.spring(response: 0.35, dampingFraction: 0.7)`. Things pop in, settle and
  bounce a little.
- **Every tap does something.** Buttons scale down slightly when pressed. Important actions also vibrate
  (`.sensoryFeedback`): `.impact` for a press, `.success` for a stamp, a bigger celebration for a full card.
- **Big moments get a show:** a new stamp lands on the card with a bounce; a full card bursts into confetti; numbers
  count up (`.contentTransition(.numericText())`).
- **Respect Reduce Motion.** When it's on, swap bounces and confetti for a simple fade, and keep the vibration. Use
  `@Environment(\.accessibilityReduceMotion)` (the app also has `simulatingReducedMotion` for tests).

## Paper cards

Playful but clean: cut coloured card, not cartoons and not flat pastel (`PaperCard.swift`). Approved on 2026-12-26 as
"W1 + A at grain 2.5".

- **A shape for each cafe** (`CafePattern`): tracks, puffs, stones, hills, books, peaks. Every stamp adds one piece of
  cut paper, deepest colour at the bottom, with a small shadow on the piece behind. Never the same wave for everyone.
- **One card, the same everywhere** (`CardFace.swift`, approved 2026-12-27): four wide by five tall on Home, opened, in
  Search and in the card maker. A business's photo fills the whole card and stamps are holes punched through it;
  without a photo, one of eight looks fills the top over a deep lower half. The name sits low on the picture in white
  over a soft shade, never in a label box. The opened page leads with the business's colour, stamp and name; a store
  photo and logo will go there.
- **Three pictures, three spots** (`PlaceHero.swift`): the card picture fills the card, the store photo runs across the top
  of the opened page, and the logo sits beside the name there. Only the first shows on Home. Without a store photo or
  logo the business's colour and stamp shape stand in, never its initials.
- **Three tones of one colour:** `tint` behind, `solid`, and `deep` for the strip with the stamps and white text.
- **No yellow, mustard or yellowish cream** in our own palettes, and no storefronts, skies, suns or clouds with faces.
- **Product cards** (`CardProducts.swift`, 2026-12-31): a card can hold one to four 3D products (drinks, pastries) instead of
  a printed look. Same size, edge, grain, type and colours as every other card. Empty places are the product's outline cut
  into the card, a stamp drops the product in, the last place is mint, and a full card turns mint. A business's own photo
  still wins. Pictures share one camera and light, so new ones must match.
- **Businesses answer one question at a time**: name, stamp, color, text, publish. The card above fills in as they go. The stamp (`StampKind`) comes before the color because it says what they do, so it can bring a color and a reward. Finished cards (`ReadyCard`) are examples to start from, never the first thing asked. Only show the tabs that
  change that card, and keep a changed card as a draft when someone looks at another.
- **Grain stays quiet** (`PaperGrain`): full strength on cards, about half on page backgrounds. Turn it down if it looks
  speckled or woody.
- **All cards are plain bars** of the cafe's colour with a big count: no pattern, all the same height.
- **A punch for each business** (`PunchShape`, `MerchantTheme.punchShape`): ten ready-made shapes (bean, book, bread…)
  picked in the card designer, never uploads. Draw stamps with
  `StampSpot` or `StampedPunch`; never hard-code a bean. A real
  place's shape comes from the server with its card, and its Wallet pass draws the same one.
- **You** leads with a stack of straight paper sheets, one per place (no cut edges). Customers can't pick an accent colour.
- **Mint and teal only mean something earned.** The last spot on every card is the free drink's cup.
- **Paper doesn't invert.** At night cards keep their colours and the page behind goes dark.
- The zoom transition trims anything outside a card's outline, so its shadow (`cardShadow()`) goes outside the source.

## Structure and words

Checked against published guidance on 2026-12-26. Each rule is something you can look at a screen and answer yes or no.

- **Buttons say what happens next,** starting with a verb, and the same action has the same name on every screen.
  ([Apple: buttons](https://developer.apple.com/design/human-interface-guidelines/buttons),
  [WCAG 2.2](https://www.w3.org/WAI/WCAG22/Understanding/consistent-identification.html))
- **One main button per screen,** two at most when both really matter. A list may repeat its one action per row.
- **Never "tap" for the stand.** People read it as touching the screen. Say "scan" or "hold near".
  ([Apple: NFC](https://developer.apple.com/design/human-interface-guidelines/nfc))
- **Nothing spends a reward by surprise.** Opening a ticket is always safe. Only scanning the stand with the ticket open
  uses it, and the ticket says so: "Order first, then scan the stand", "Nothing is used until you scan." Then staff see
  the green screen with the moving clock for two minutes, and it can be reopened. Don't add confirmations to things
  that can be undone. ([NN/g: confirmations](https://www.nngroup.com/articles/confirmation-dialog/))
- **Tabs are places, not actions,** five at most: Home, Search, Stamp, Rewards, You. Stamp is a real screen.
- **No dead ends:** Search only shows when there are cafes to find (`Place.discovery`; try `-no-cafes`). Test wording is only in the dev app.
  ([Apple: tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars))
- **Page titles name the place** ("Rewards"), so they still work when there is nothing there. Counts go underneath.
- **Always show how close the next reward is.** People visit more as they get near it.
  ([Chicago Booth](https://www.chicagobooth.edu/review/going-goal))
- **Progress and earned rewards are separate things.** "3 more to go" is about this card; a reward from an earlier
  card says so.
- **Ask for sign-in late and say why:** after the first stamp, with "Not now".
  ([Apple: accounts](https://developer.apple.com/design/human-interface-guidelines/managing-accounts))
- **Say each thing once per screen.** No repeated lists, banners or search boxes.

One word per idea:

| Say | For | Not |
|---|---|---|
| Place | any shop a customer collects at | cafe, client |
| Business | the same shop, to its owner | cafe |
| Card | what holds stamps | |
| Stamp | one visit; the business's punch shape is its picture | bean |
| Scan | phone near the stand | tap, tag |
| Reward | the free item; name it when you can ("Free espresso") | treat, coupon |
| Claim | turning a full sample card into a ticket (a real cafe's full card already has one) | redeem |
| Ticket | what staff look at | coupon |
| Used | spent for good | redeemed |

## Never

- Plain grey screens, or white cards on grey with thin borders, as the whole design.
- Default system buttons for the main action of a screen.
- "1 of 3" style counters with arrow buttons where a swipe or a scroll would do.
- A number changing with no motion when it's good news.
- Breaking accessibility: text still grows with Dynamic Type, contrast stays readable (4.5:1 for body text), every
  control keeps its label, and VoiceOver order still makes sense. Playful never means unusable.
- Changing sign-in, server addresses or anything outside the look and feel as part of a design change.

## How to work on the design

1. **Look before and after.** Run `Tools/screenshots.sh <label>` (from `apps/ios`). It builds the dev app, opens every
   tab in the iPhone simulator with demo data, and saves light and dark screenshots to `.build/screenshots/<label>/`.
   Open the images and judge them honestly against this file. Code that "should" look good doesn't count.
   For motion, `Tools/motion-video.sh <label>` records the stamp animation (the dev app's motion lab) to
   `.build/motion/<label>.mov`; `TAB=tap Tools/motion-video.sh <label>` films a tab instead. Check the motion
   frame by frame, not just the first and last frame. The punch timing lives in `Shared/Design/PunchMotion.swift`.
2. **One moment at a time.** Change one screen or one moment, look at it, fix it, then commit.
3. **Commit often**, one small step per commit, so any step can be undone. The tag `og-ui` is the design before this
   work started.
4. **Keep the tests passing.** UI tests find things by accessibility identifier, so keep identifiers and labels.
