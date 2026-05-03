# Self-Serve Signup Funnel

Mohammed Zahed, 2026-04-30
Source: `CANDIDATE_DB.RAW2.RAW_PRODUCT_EVENTS`. 2,408 rows across 2026-04-01 to 2026-04-22.

## TL;DR

The funnel converts at 60% end-to-end. That headline is the wrong place to look. Two things actually matter:

- Adwords is at 0% conversion. 20 users land, all 20 reach payment, zero complete. Every other source converts 60–75%. This has been live for 13 days and nothing in our stack noticed. The bug is the silence, not the channel.
- The funnel is 100% conversion all the way to payment, then collapses to 60% on the payment-to-completed step. If someone on the team is staffing pre-payment UX work right now, it's going to the wrong place.

The rest of this memo is in service of those two findings: the modeling is what surfaced them, and the data-quality stuff is about why we keep catching things like this from take-homes instead of from monitoring.

## How it's laid out

Medallion: bronze (raw landing), silver (clean, conformed, identity-resolved), gold (PM-facing).

```
bronze   bronze_product_events           variant pass-through, ingest metadata
silver   silver_events_flat              flatten + type-coerce + name-canonicalize
         silver_events_deduped           drop client double-fires
         silver_identity_map             anon ↔ user bridges
         silver_events_resolved          canonical silver, stable person_id
gold     gold_signup_funnel              one row per person, wide funnel
         gold_dim_user                   one row per signed-up user
```

Two calls a reviewer would reasonably push back on:

Bronze isn't a dbt model in production. It's whatever Snowpipe (or Kafka Connect, or your ingestion pipeline of choice) writes to. I modeled it here so lineage stays explicit end-to-end, but in a real warehouse the boundary is at silver and the ingestion team owns everything to its left. If you don't like dbt owning bronze, fair, just delete `bronze/` and re-source `silver_events_flat` from `raw_product` directly. It's a two-line change.

Silver is four models instead of one because I want each failure mode to live somewhere I can drop a test on. A monolithic `silver_events.sql` doing flatten + dedupe + identity in 200 lines reads cleaner in review and is a nightmare to debug at 11pm. Splitting it lets `silver_events_deduped` carry a `unique('event_id')` test that actually means what it says.

The `signup_complete` typo gets normalized in `silver_events_flat`, not at the producer. The producer fix is on a frontend roadmap that isn't mine to negotiate, and I'm not blocking the funnel mart on someone else's deploy. So silver absorbs it, and `event_name_raw` is preserved so an accepted-values test can keep counting how often the typo still ships. When the producer fix lands, the silver branch becomes dead code and we delete it.

Everything is `materialized='ephemeral'` because the sandbox role can't `CREATE` anywhere writable. In production: silver as views (or incremental tables for hot streams), gold as tables, `gold_signup_funnel` incremental on `cohort_day`.

`dbt test` last run: 23 pass, 1 warn, 0 errors. The warning is `silver_events_resolved.person_id` returning 8 nulls from fully-orphaned events. I want that count visible in CI without breaking the build, so it's configured WARN, not ERROR.

## What's wrong with the data

Every classic event-bus problem is in this dataset at once. Walking through:

There are 8 events called `signup_complete` and 194 called `signup_completed`. Same shape, same meaning, just a missing `d`. Naive `WHERE event = 'signup_completed'` undercounts by ~4%.

Revenue lives in two places. The `signup_completed` events split exactly 101 / 101 between `props.rev` and `props.revenue`. Exact halves mean it's not user-driven, there are two emitters in the codebase. Could be a feature flag, an A/B variant, a half-finished refactor. We coalesce, so the model is fine, but the duplication is a smell.

`is_work_email` is the *string* `"true"` or `"false"`. `referrer` is the literal string `"null"` when missing. Both pass JSON deserialization without complaint. Both quietly break downstream boolean and null logic. Strict-mode anything upstream of dbt would have caught both. We don't have strict-mode anything.

Duplicates in the source are the same logical event refired by the same `(actor, session)` 17 to 22 minutes apart with identical props. That's a producer retrying after a slow response with no idempotency key. I sampled a handful and the props match exactly, so it's not two real events that happen to look alike. Until an idempotency key exists, the dedupe logic in `silver_events_deduped` is permanent infrastructure, not transitional cleanup.

Identity gaps are the most expensive item on this list. 20 `signup_completed` events have no `anon_id`, which severs the link to that user's pre-signup activity. We see they paid, can't see what brought them in. 2 events have no anon_id, no user_id, and no session_id at all. Just a revenue field. Money walked in through an anonymous door.

Common thread: every one of these is something a JSON Schema or Protobuf contract on the producer would have rejected at compile time. None are bugs in the conventional sense, the events are valid JSON, they parsed, they landed. They're contract violations and we don't have contracts.

## What I'd actually invest in

The brief asks for a 12-month roadmap, but framing it as a roadmap implies even priority across initiatives, which isn't how I'd spend the budget. There's one thing that matters more than the rest by an order of magnitude.

That thing is server-side tracking for `signup_*` and `purchase`. Client-side tracking is fine for `view_page` and click telemetry where 5–15% loss is acceptable. It is not fine for the events that determine whether a customer paid us. The 0% adwords conversion is plausibly a client-side firing failure on the adwords landing page, and we will never know for sure as long as the event lives in the browser. Server-side ingest retires whole categories of pain at once: race conditions go away, ad-blocker gaps go away, identity drops mostly go away. It's a quarter of FE+BE and it's worth pulling forward at the cost of almost anything else on the roadmap.

After that, the contract layer. Tracking-plan repo, JSON Schema per event, FE codegen for typed emitters, CI rejection on violations. The technical work is small. The actual blocker is org ownership: analytics shouldn't own this because we're the wrong forcing function. Platform or DX should.

Third, observability on the funnel itself. Cheap version is a dbt test on `gold_signup_funnel` that fails if any source's payment-to-completed ratio drops below 30% over a 7-day window. Expensive version is Monte Carlo or Elementary. Either is fine. The point is the adwords issue should have paged someone on day 1 and instead it sat undetected for 13 days.

Things I'd push back on if they showed up on the roadmap: dbt model contracts on silver (nice, but low ROI here — most pain is upstream of dbt), a semantic layer (premature while the funnel itself isn't trustworthy), a managed identity-resolution service (custom SQL is fine at this volume, revisit when there's a second gold mart doing the same stitch).

## Funnel state

300 distinct persons after dropping 1 fully-orphaned event.

| Step | Count | Step conv |
|---|---|---|
| Landed | 300 | — |
| Signup started | 300 | 100% |
| Email entered | 300 | 100% |
| Plan selected | 300 | 100% |
| Payment entered | 300 | 100% |
| **Signup completed** | **180** | **60%** |
| Activated | 180 | 100% |

A few absolute numbers don't smell right. Plan mix is exactly 45 / 45 / 45 / 45 across trial / starter / professional / enterprise. Source mix is 80 / 50 / 50 / 50 / 50 / 20. Pre-payment conversion is exactly 100%. This is synthetic data, so I'm reading patterns, not numbers, and the patterns still hold.

| Source | Landed | Payment | Completed | Conv |
|---|---|---|---|---|
| direct | 80 | 80 | 60 | 75% |
| referral | 50 | 50 | 30 | 60% |
| organic | 50 | 50 | 30 | 60% |
| social | 50 | 50 | 30 | 60% |
| email | 50 | 50 | 30 | 60% |
| **adwords** | **20** | **20** | **0** | **0%** |

Adwords I covered in the TL;DR. The expensive part isn't the broken channel, it's the absence of monitoring that would have caught it.

All friction is at one step. Pre-payment 100%, payment-to-completed 60%. Median time between `payment_entered` and a non-conversion is 5.2 minutes. Users are actively *trying*, waiting minutes, never seeing a confirmation. That points at the payment-confirmation path on the server, not at UX or copy. If a designer is mocking up a redesign of the plan-selection screen, that's wasted budget.

Activation looks too good. Every completed signup also fires `feature_used` or `purchase`. Either onboarding is genuinely flawless, or those events auto-fire post-signup and don't represent engagement. I'd want a 5-minute conversation with FE before any PM cites this as activation health.

Direct at 75% is a 25-point spread above every other channel and feels off. Most "direct" traffic in practice is referrer-stripped paid traffic. If half of "direct" is actually adwords with the UTM gone, the real adwords picture is worse than 0%.

Two numbers I would not put in front of a PM as-is: the 100% pre-payment funnel (synthetic, not flawless) and the 100% activation (probably auto-fire, not engagement). Both make us look better than we are.
