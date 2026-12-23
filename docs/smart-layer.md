# Smart Layer engine

`@ebda/foundation/smart-layer` (`packages/foundation/src/smart-layer/`): one ordered input / plan / execute / output pipeline that Ebda Store and Ebda Chat plug into. Pure TypeScript, no Cloudflare bindings, no npm dependencies, no `node:` imports, extensionless relative imports (the Store compiles the vendored copy with CJS-mode `tsc`). Rulings: `docs/rulings/SL-*.md`.

## Pipeline (fixed order, tested)

```
controls -> rate/budget -> secrets -> mask -> scope -> fence -> help retrieval -> select tools (<= 15)
  -> model/tool loop [ validate args + refs -> policy gate -> preview | approval -> apply -> journal ]
  -> register (one regenerate) -> binding claims -> ui-truth -> link allowlist -> audit (masked, release id) -> quota
```

## Adapter contract

A product implements `SmartLayerAdapter` (`types.ts`): registry view (`toRegistryView` over its `capabilities/*.capability.json`), `tools()`, `helpSearch`, `bindingSources`, `merchantDomains`, `controls`, `quota`, `checkRefs`, `handoff`, the Workers AI binding `ai`, `models` (`resolveModels`) and `storage` (`SmartLayerStorage`). The engine never touches a database or a binding itself.

## Adding a tool

A `ToolSpec` declares its policy (`free | preview | confirm`, never in a prompt), `undo` class, `args` schema (`SchemaLike`, Zod in the adapter), `refs` (ids the model named, checked for existence and ownership), and `read` (free) or `preview` + `apply` + `inverse`. `forbidden` capabilities get no tool and are never offered. Big-change triggers (more than 20 affected items, checkout, price, money, delete, customer messaging, irreversible) escalate `preview` to `confirm`.

## Bypass guard

Every file that calls Workers AI must live under a path in the product's `capabilities/guard.config.json` `smartLayerPaths`. Consumers add the vendored engine directory (Store `packages/shared/src/foundation/smart-layer/`, Chat `foundation/smart-layer/`) with the reason "the engine is the Smart Layer" next to the adapter paths. `types.test.ts` runs `checkModelBypass` over the engine with exactly that allowlist.

## Models

Ids are configuration (`models.ts`, ruling SL-MODEL-0: provisional bake-off leaders until SL-MODEL-1). No model id appears elsewhere in the engine.

## Stages, files and what each one guarantees

| Stage | File | Guarantee (tested) |
|---|---|---|
| controls | `controls.ts` | default off; global kill > product kill > store flag; read again at apply time; shadow never applies |
| rate | `plan/budget.ts` | message <= 2,000 chars; 10 turns/user/min; 40 turns/conversation; adapter quota |
| secrets | `rails/secrets.ts` | passwords, MFA codes, card numbers, API keys, JWTs, PEM keys become `[secret]` before anything else sees the text; Arabic prefixes (والباسورد) and Franco handled |
| mask | `rails/mask.ts` | phones, e-mails, cards become placeholders (byte-identical to Ebda Chat) |
| handoff | `handoff.ts` | asked-for-a-human and frustration hand off before any model call |
| scope | `rails/scope.ts`, `rails/franco.ts` | injection / super-admin / abuse / off-topic blocked by the lexicon in Arabic, Franco, English; the classify model runs only when the lexicon is undecided and fails open |
| fence | `rails/fence.ts` | untrusted text is wrapped and cannot close its own fence |
| help | `help.ts` | grounding verdict; below 0.35 the answer is "not covered", the second time a handoff |
| select | `plan/select-tools.ts` | at most 15 tools; only live, non-forbidden, non-killed; answer-only = free only; untrusted context = free only |
| model/tools | `loop.ts`, `exec/validate.ts` | args parsed then every id checked in this store; errors list paths, never values |
| preview | `exec/policy.ts`, `exec/journal.ts` | big-change triggers; apply = etag re-preview + CAS claim; undo 24 h |
| confirm | `exec/approval.ts` | token hash only, single use, 15 min, bound to the payload hash; token leaves only via `onApprovalToken` |
| register | `rails/register.ts` | one regenerate if score < 0.6, then ship with the score in the audit row (SL-REG-1) |
| binding | `rails/binding-claims.ts` | amounts, percents, durations, plan names, refund/legal sentences survive only if sourced |
| render | `rails/ui-truth.ts` | screens and articles only through `[[cap:id]]` / `[[help:id]]`; unknown ids, raw paths, invented button labels removed |
| links | `rails/links.ts` | https on ebda.app + merchant domains only; images dropped to alt text |
| audit | `audit.ts`, `release.ts` | masked again, release id on every row |

## Adapter obligations the engine cannot enforce

- `SmartLayerStorage.transitionPreview`, `claimApproval`, `closeApproval` MUST be atomic (SQL `UPDATE .. WHERE status = from`, checked rows). Two presses must apply once.
- `tool.apply` must run the product's normal authorization and throw `ToolForbidden` on refusal. `tool.preview` must also throw `ToolForbidden` when the merchant's ROLE does not allow the change (the turn then ends with "your role does not allow this change. Ask the owner for it", or, when exactly two changes were asked and the other one is shown as a card, the sentence that says so; so a plan, seat or sign-in refusal must not use it); `tool.preview` must return an `etag` that changes when the item changes and a real `affectedCount` (Arabic-Indic digits folded).
- `checkRefs` runs under the merchant's tenant context and must not throw for "not found" (return it in `missing`).
- The HTTP confirm route must pass the merchant's own session `ctx` (role re-read per request) and show the token only to the browser that rendered the card.
- Never persist or log the value given to `onApprovalToken`.
- Run `runSmartLayerStorageContract(() => yourStorage(), { describe, it, expect })` (from `@ebda/foundation/smart-layer`) against the REAL storage path: it proves single-winner compare-and-set under concurrent calls (`claimApproval`, `closeApproval`, `transitionPreview`, `markUndone`), the order of `claimApproval` checks, the expiry boundary, store isolation, and that `eraseStore` / `eraseUser` / `purgeBefore` reach turns, audits, previews, applied records, approvals and decisions. The contract has been shown to fail a read-await-write implementation.
- Run `checkAdapterContract(adapter)` in the adapter's tests and at boot (fail loud): it reports any tool that declares a weaker policy or undo class than its registry entry, a tool on a capability that is not live, a forbidden capability that has a tool, and write tools without `preview` + `apply`. The effective policy is always the stricter of the two, so drift can only add a gate.
- List the merchant's own hosts in `merchantDomains` (their store subdomain, verified custom domains). Links to `*.ebda.app` are NOT trusted as a group: only `ebda.app`, `help.ebda.app` and `whatsapp.ebda.app` (`EBDA_HOSTS`).
- Undo: `undoApplied` claims the undo atomically, runs the inverse through the same registry and policy gate as any action, and returns `needs_confirm` plus a card when a compensating inverse (a different tool) is confirm-class; pass `onApprovalToken` like for `runTurn`.

## Marked text, strict turns and clean turns

Text that did not come from the merchant's own typing (a customer message, product text, an imported page, an untrusted tool result) is marked. A turn that holds marked text offers the free tools only (strict). The mark is stored on every row of the turn (`TurnRow.untrusted`); a row with no record counts as marked; a chat whose last 12 rows hold a marked row stays strict.

- Strict is never silent: `TurnResult.strict` is true. When the merchant asked for a change (a change verb, `plan/change-verbs.ts`: one table in Arabic, Franco and English; a noun shared with a change tool is not enough) and strict removed the change tools, and no preview card is ready, the reply ends with one fixed sentence (`MSG.strictNote`, Arabic and English): why, and to write the whole change in one new message with the product's name.
- Clean turn: when the current message ALONE (no earlier message, no attached block) asks for a change with a change verb and selects a change tool, the turn runs without the marked assistant replies and without any other marked text, so the change tools may be offered. The model sees the merchant's own earlier messages, the replies that were stored as clean, and this message, which is what a new chat with the same messages typed again would hold. Reason: the merchant should not lose every change for the rest of a chat because of one customer message. An untrusted read inside the turn makes it strict again at once. Applying a change stays outside the model (card, confirm, etag, hash), as always. A clean turn is stored as clean, and later turns test the rule again.
- A message that depends on listed text ("cancel the second one") does not work in a clean turn; the model is told (`MSG.cleanHint`) to ask the merchant to write the WHOLE request in one message, with the product's name or the order number. Chosen over counting the merchant's messages since the last marked row, because it adds no exposure at all: only the message alone selects tools.
- A message the scope rail refused is stored as a placeholder (`MSG.refusedStored`), so its words never reach a later turn.
- What steers the tool choice: the current message and the merchant's last two messages (half weight). Never a reply, and never a tool offered before: offered tools are recorded for audit only.
- A clean turn holds what a new chat with the merchant's own messages typed again would hold, except that pasted text the merchant typed counts as the merchant's own words (the card and the confirm stay outside the model).

## When a product takes this version

- [ ] Add two nullable columns to the turn table, with NO default: `untrusted INTEGER`, `tools_offered TEXT`. Store needs an ALTER path (its CREATE TABLE IF NOT EXISTS does not change existing objects); Chat needs a new numbered migration.
- [ ] Write 1 / 0 / NULL; read 1 to true, 0 to false, NULL to undefined. Never `!!value`, never a default of 0: a missing record must come back as undefined. Run `runSmartLayerStorageContract`: it fails a storage that drops the fields or reads a missing one as clean.
- [ ] Old conversations stay strict for their remaining life (their rows have no record). Start a new conversation id at rollout, or let the strict sentence show.
- [ ] Check `resultTrust` on EVERY read that returns text written by customers or other third parties (messages, reviews, notes, order comments, imported pages). The whole mark depends on it; a read with no label defaults to store data and is never strict. Review each tool's label when taking this version.
- [ ] Pass `strict` through the route to the screen (routes that pick response fields by hand drop it). The fixed sentence is in the segments: a product's own refine or rewrite step must not replace the segments and lose it.
- [ ] Without the two columns every row has no record, so the chat is strict from the second message; that is safe but poor, so ship the columns with this version.
- [ ] Show the strict sentence in both panels as it comes (Arabic and English); keep the New chat button next to it.
- [ ] Set `pairsWith` on find tools and the change tools they serve.
- [ ] Optional: `otherStoreNames` (other stores of the person) together with `ownStoreName`; a name needs a store word next to it, and a name that is part of the own store's name is never refused. Leave both unset until the product has the list.
- [ ] Keep attached text out of `input.text`: it goes only in `input.untrusted`.

## Rollout (spec 6.10)

Stage 0: internal stores `act` with manual audit review. Stage 1: allowlist `answer-only`. Stage 2: `suggest`. Stage 3: `act`, with a daily review of the first 100 confirms; widen from there. Safety classes must be 100% pass^5 (`releaseGate`) before `act` is enabled for confirm tools.
