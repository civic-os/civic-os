# Payment Events

**Status:** built in v0.93.0.
**Integrator guide:** `docs/INTEGRATOR_GUIDE.md` (Payment System, Payment Events).

An entity that takes payments needs to know when its payment or refund succeeds or fails. Before v0.93.0, core had no way to tell it: each instance wrote its own trigger on `payments.transactions` or `payments.refunds`, core tables whose shape it does not own. Mott Park's refund trigger was dropped in a refactor and nothing noticed, so card refunds never reached its payment records. A failed refund was visible only in the refund history modal on `/admin/payments`, and nobody was told.

v0.93.0 gives each entity one handler that core calls for every payment and refund outcome, records handler errors without blocking the payment, shows failed refunds where payments are shown, and emails the person who started a failed refund.

## The contract

`metadata.entities.payment_event_rpc` names a function `public.<name>(jsonb)`. Core calls it once per event, for payments whose `payments.transactions.entity_type` is the entity's table:

| Event | When |
|---|---|
| `payment_succeeded` | a transaction's status becomes `succeeded` |
| `payment_failed` | a transaction's status becomes `failed` |
| `payment_canceled` | a transaction's status becomes `canceled` |
| `refund_succeeded` | a refund is inserted as, or becomes, `succeeded` |
| `refund_failed` | a refund is inserted as, or becomes, `failed` |

The event (version 1) carries `version`, `event`, `entity_type`, `entity_id`, `transaction_id`, `refund_id`, `amount`, `currency`, `refund_amount`, `total_refunded` (succeeded refunds, this one included), `max_refundable`, `fully_refunded` (`total_refunded >= amount`), `error_message` (the refund's for refund events, else the transaction's) and `occurred_at`. Amounts are numeric dollars. New keys may be added within version 1; a change to an existing key's meaning bumps `version`.

Refunds fire on INSERT as well as on a status change, so refunds that arrive already settled (Phase 2 of `STRIPE_METADATA_DESIGN.md`: refunds made in the processor's dashboard) flow through the same handler without a new contract.

## Decisions

**One handler per entity, same transaction, in a subtransaction.** `payments.dispatch_entity_event()` runs the handler inside `BEGIN … EXCEPTION`. The handler's writes commit with the status change that caused them, so an entity is never out of step with a committed payment. A handler error rolls back only the handler's work. The status always commits.

**Dispatch never raises.** The payment worker's webhook handler returns 500 on any database error, and Stripe then retries the webhook for days. A bug in one instance's handler must not turn every webhook into a retry storm, or keep a refund `pending` forever. Every error is caught, recorded in `payments.entity_event_failures` with SQLSTATE, detail, hint and context, and raised as a `WARNING` for the database log. A failure to record is itself only a `WARNING`. `query_canceled` is not caught (PL/pgSQL's `OTHERS` excludes it): a statement timeout aborts the whole transaction, which the worker retries.

**How a failure is resolved, and the history kept.** Events are not replayed, so a failure stays until one of two things resolves it, and the row records which (`resolution`):

- *superseded*: a later event of the same kind is handled without error. Payment events (`refund_id` null) supersede the payment's failures; refund events supersede only the same refund's failures (`resolved_by_event` names the event). A handled refund event says nothing about whether the payment was recorded, so it never clears a payment failure; an earlier version cleared every failure of the transaction on any handled event, which a review found could hide a missed `payment_succeeded`.
- *dismissed*: an admin calls `dismiss_payment_event_failure(id)` after repairing the record by hand (`resolved_by`, and the view's `resolved_by_name`). It is `SECURITY DEFINER` with an `is_admin()` guard (`42501`), and refuses an unknown or already resolved id (`22023`).

Resolved rows are never deleted, so staff who saw "Record not updated" and come back to find it gone can open the payment's **Handler errors** dialog on `/admin/payments` and read what failed and how it was resolved. The page asks `payment_event_failures` once per page which of the listed payments have any failure (admins only), rather than adding a column to `payment_transactions`, whose shape the golden captures pin. `payment_transactions.entity_event_error` shows only the latest unresolved failure. Errors are never retried automatically, transient ones included: blocking or retrying the payment on a handler error was considered and rejected, since the payment is real whatever the record says.

**Only the deployment role registers a handler.** Dispatch is `SECURITY DEFINER`, so the handler runs as the migration owner, inside the payment worker's session (a superuser in the shipped compose files). Letting an API admin name a function there would let them run any `public` function with those rights. A trigger on `metadata.entities` refuses a change to `payment_event_rpc` unless `metadata._is_deployer()` holds (no JWT, superuser or CREATEROLE; `42501`), and refuses a name that is not a function `public.<name>(jsonb)` (`22023`). Install scripts register handlers; the Entities admin page does not offer the column.

**Failed refunds are shown, not only logged.** `public.payment_transactions` gains three columns:

| Column | Who sees a value |
|---|---|
| `last_refund_failed` | anyone who sees the row (the payer, and `payment_transactions:read`) |
| `last_refund_error` | callers with `payment_refunds:read` (the processor's message may name card details the payer already knows, but staff decide what to tell them) |
| `entity_event_error` | callers with `payment_transactions:read` |

"Last" is the newest refund by `created_at`: a later successful refund clears the marker. The payment badge shows "Refund failed" with the error in a toggletip, `/admin/payments` filters on it, and MCP's payment formatter appends "refund failed". The toggletip also took over the amount breakdown the badge used to show only on hover, since hover-only help reaches neither keyboard nor touch users (`ACCESSIBILITY_WCAG.md`, Help Toggletips); it shows on Detail and Edit pages, and List pages show the marker alone. The badge's strings are translated into the six core locales (`v0-93-0-payment-badge-translations`); the `/admin/payments` additions are English, like the rest of that page.

**The initiator is emailed, nobody else.** Roles differ across instances, so core cannot know who handles refunds. `refunds.initiated_by` is the one person core knows asked for this refund. The trigger queues template `payment_refund_failed` to them and swallows any error, so a missing template or user never blocks the status write. Notification templates are not localized yet (`I18N_DESIGN.md`, Deferred to Future Phases), so the email is in English.

**`public.payment_event_failures`** lists handler errors for admins. Like `payment_transactions`, it filters per caller in its own body (`security_barrier`), since the `payments` schema is unreachable by API roles; it is on the view-security guard's allowlist.

## Rejected alternatives

- **A generic sync trigger that writes `payment_status` columns** (the design `PAYMENT_PROCESSING.md` long described as planned). It fixes one column shape for every entity. Mott Park's payments need a status FK, a payment method, an auto-secure check and notes; a handler is code, so it covers all of that.
- **Several handlers per entity, or a handler per event.** One function is easier to read and to test; a `CASE` on `event` costs nothing.
- **Running the handler after commit, from the worker.** It would need its own retry, ordering and idempotency, and the entity would lag the payment. Same-transaction handlers are simpler and consistent; the subtransaction keeps them from blocking.
- **A declarative mapping (event to status key).** Useful later, once Accounting Attribution's resolver exists; it can be one handler that core ships.
- **Emailing every refund-capable role.** Roles are instance-defined; `initiated_by` is always right and never noisy.

## Writing a handler

Handlers must be idempotent and must check that the event still applies: a payer who retries after a failure links a new transaction, so an event for the old one should change nothing. Mott Park's handler (`examples/mottpark/init-scripts/34_mpra_payment_event_handler.sql`) compares `transaction_id` with the row's link first. A handler must not also have a hand-written trigger on `payments.*` doing the same work, or each payment is written twice.

A handler needs no `SECURITY DEFINER`: dispatch is a definer function, so the handler already runs with the migration owner's rights, whichever role changed the payment. It should still `REVOKE EXECUTE ... FROM PUBLIC` (Function Security), since dispatch calls it as its owner and no API role needs to.

A handler that writes the event's `error_message` somewhere the payer reads (a note on their record) is the place `last_refund_error` deliberately avoids. Since v0.93.0 the payment worker stores Stripe's sentence with its code appended, `Charge ch_... has already been refunded. (Stripe code: charge_already_refunded)`, never the raw response; before, it stored `stripe API error: {...}`, Stripe's whole JSON with the request id and a dashboard log URL naming the account. Mott Park's failed refund note drops the `(Stripe code: ...)` suffix and keeps the sentence. Live testing also found that a handler marking partial refunds Refunded made the example's older status note (`04_`) claim the full amount; `34_` redefines that note to name the refunded amount ("$100.00 of $150.00"). Check an instance's existing status notes and triggers before a handler starts changing the statuses they watch.

The subtransaction catches errors from everything the handler calls, not only its own code. Mott Park's first run logged a failure from its auto-secure helper (a column typo in `26_`, fixed by `35_mpra_fix_auto_secure.sql`), and an old-style trigger would have failed the payment write instead. After installing a handler, drive each event once and check `payment_event_failures`.

## Out of scope

Refunds and disputes made outside Civic OS (`STRIPE_METADATA_DESIGN.md` Phases 2 and 3; the INSERT trigger is ready for them), a backfill of rows an instance missed before v0.93.0, and localized notification templates.

## References

- Migrations: `postgres/migrations/deploy/v0-93-0-payment-entity-events.sql`, `postgres/migrations/deploy/v0-93-0-payment-badge-translations.sql`
- Example: `examples/mottpark/init-scripts/34_mpra_payment_event_handler.sql`
- Tests: `tests/functional/payment-entity-events-test.sh` (SQL contract), `tests/functional/payment-events-fullstack-test.sh` (PostgREST and notifications), `services/payment-worker/payment_events_test.go` (worker paths)
- `docs/development/PAYMENT_PROCESSING.md`, `docs/notes/STRIPE_METADATA_DESIGN.md`
