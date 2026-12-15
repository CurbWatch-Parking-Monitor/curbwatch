# Reading Friends statistics

Label these figures **Tickets on your selected vehicles**. A monitored plate does not establish who drove. Each account selects its own monitored vehicles. New vehicles stay outside this selection. A correction, removal, exclusion or change to sharing can change a result that someone saw earlier.

## Interpreting the response

Only render metrics the server returns. A missing metric is private. A null value means unavailable. Label a metric with `complete: false` as partial and leave it out of rankings. For example, if one known fine is $45 and another ticket lacks an amount, the fines subtotal is 4500 cents and incomplete.

| Metric | Meaning |
| --- | --- |
| `counts.total` | Distinct dated citations issued during the allowed period. Later dismissals still count. |
| `counts.unknown_dates` | Undated citations listed separately for unrestricted history. Limited periods return null to avoid revealing earlier history. An undated citation prevents a complete result and suspends streaks. |
| `fines.total_cents`, `highest_cents` | Sum and largest known base fine in integer cents. Excludes penalties, interest and balances. |
| `payments.total_cents` | Amounts reported as paid by NYC Finance, in integer cents. A zero balance or a ticket disappearing from a portal cannot establish payment. |
| `payments.paid_in_full_charges_cents` | Separate Syracuse subtotal of base fines, surcharges and fees on tickets marked paid in full. Never add this to reported payments or rank it as spending. |
| `streaks.current_days`, `longest_days` | Observed ticket-free calendar days through the end of the window and the longest uninterrupted run in it. A streak can suggest when a ticket occurred. |
| `categories.top`, `repeat` | Most frequent broad category and its count. Ties use alphabetical category order. No raw descriptions are shared. |

Dates are inclusive. The issuer’s local issue day determines the period. Corrections and late reports revise the original period. Matching issuer and ticket number count once per owner, using the latest saved copy. Excluding one match suppresses duplicate copies. A group receipt also deduplicates overlapping registrations across participants.

## Observation limits

Coverage begins with a successful monitored lookup. Registering a vehicle alone establishes no coverage. Every selected vehicle must have continuous coverage across the requested dates for a complete result. A failed lookup or a gap longer than two hours interrupts the run. NYC allows eight days between full lookups because the worker checks release metadata between weekly reconciliations. Interrupted runs conservatively exclude their last observed day. The next successful lookup begins a fresh run.

A release timestamp can limit coverage even after a successful check. A delayed report can show known figures but cannot certify later clean days. A late correction can change a past award.

## Backend use

Resolve current consent before computing or returning results. Pass inclusive date bounds to `stats.snapshot(owner_id, start, end)`. Use `start=None` only with permission for the full history. Expose only allowed entries from `.data` and the approved window. Keep internal citation keys, source dates and inferred history boundaries private. For multiple periods within one read, use a fresh `stats.calculator()` and discard it when the operation ends. Never cache it across requests or sharing changes.
