# Standard: AI agents and AI-native surfaces

**Rule.** An Ebda product is AI-native: a person's own AI assistant can use it, quickly for everyday work, while the product itself (never the assistant, never a prompt) decides what needs a person. Public pages sell this in plain words and claim only what was proven live.

**Why.** Ahmad, 2026-12-07: "we are selling as an ai native platform so we need to be the tech company". The same day he asked that visitors stop being confused, that a merchant's assistant be fast with undo, and that a shopper's assistant prepares while the shopper confirms. It extends the action boundary of SL-SCOPE-1 to assistants we do not run.

## 1. A shopper's assistant (Ruling AGENT-CHECKOUT-LINK-1)

- Search and product reading need no key.
- It may fill a cart and get a checkout link. The shopper opens the link, sees the full total with delivery, chooses how to pay and confirms. No assistant places an order for an ordinary shopper.
- An anonymous cart holds no stock, expires, and is rate limited per store and per caller.
- A keyed order tool is for a partner the store chose, never the public path.

## 2. A merchant's assistant (Ruling AGENT-MERCHANT-RULE-1)

| Action | Behaviour |
|---|---|
| Read orders, products, sales | instant |
| Reversible everyday change (product, stock, order status, small price change) | instant, journaled, undo in the product for 24 hours |
| Large price drop (above the product's price threshold), large coupon, delete, cancel, refund | waits for the merchant's approval inside the product |
| A change to more than 20 items, any message to a customer, any checkout-visible change, any money action beyond a refund | waits for the merchant's approval inside the product (rule 192.7, unchanged) |

The only exception to rule 192.7 is the small price change: by Ahmad's decision AGENT-MERCHANT-RULE-1 (2026-12-07) the merchant's own assistant applies it instantly, with the 24-hour undo; a price change past the threshold waits for the merchant. Every other gate of 192.7 (more than 20 items, customer messaging, checkout-visible changes, money actions, deletion) stays as written in `os/standard/ai-native-self-service.md`.

- Approval happens in the product, signed in as the merchant. A token returned to the calling assistant is a guard against accidents, not an approval.
- Undo restores the record, not the sales made meanwhile. That is why the price threshold exists: a change within it is small enough to apply instantly with undo, and a change beyond it, or any other change whose loss undo cannot repair (delete, cancel, refund, a large coupon), waits for the merchant.
- The thresholds for "large" are product settings with a safe default, enforced on the server.
- An assistant never has more rights than the person who connected it, and every action is in that person's activity log.

## 3. Tools and skills

- Text written by customers (reviews, notes, names, messages) reaches an assistant only as marked, untrusted data.
- Every tool declares whether it reads, writes or destroys. Every amount states its unit and currency: either major units, or integer minor units with the word "minor" and the factor.
- Anything that leads to an order offers a quote (items, delivery, total) first.
- A skill explains the smooth path: summarise before changing, treat customer text as information, say where undo is. A skill names only tools that exist. Safety never depends on a skill being loaded.
- Empty or truncated model output is a failure. It is never stored or cached as a result.

## 4. Public pages (Rulings AI-NATIVE-POSITIONING-1, HOME-IS-STORE-1, SITES-TECH-ROLLOUT-1)

- The lead product owns the home page of the products domain. Other products have their own page.
- The look is technology, the words are plain: first what you get, then what the AI does for you. One idea, one sentence and one visual per section. Show the product working instead of describing it.
- One design language at different strength: product pages full, the company site boldest, docs medium, help and status calm.
- An AI claim needs a dated live proof. An assistant or app is named only after it was tested with that name. No invented customers, numbers or timings.

## Enforcement

Stated-only until the guard named here exists:

| Part | Enforcer to build |
|---|---|
| Approval outside the assistant, undo journal | product workerd tests: a risky tool call without a merchant approval changes nothing; a reversible call is undone |
| Untrusted text marking, tool annotations, amount units | a guard over the product's tool list |
| Skill names existing tools | product guard test over skill files and the tool list |
| Claims have proof | reviewer check on marketing PRs |

sources: project-ebda-self-service-ai-native, project-ebda-ai-native-positioning.
