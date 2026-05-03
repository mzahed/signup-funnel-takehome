-- Silver (flatten): unpack the bronze JSON and standardize columns.
-- Concerns handled here (and only here):
--   * JSON flattening
--   * Type coercion (booleans, numerics, "null" strings)
--   * Canonical event names (fix the signup_complete -> signup_completed typo)
--   * Revenue field unification (props.rev OR props.revenue)
-- Concerns NOT handled here (left for downstream silver models):
--   * Race-condition dedupe -> silver_events_deduped
--   * Identity stitching     -> silver_identity_map / silver_events_resolved
--   * Funnel logic           -> gold

with src as (

    select
        event_id,
        event_timestamp,
        payload
    from {{ ref('bronze_product_events') }}

),

flattened as (

    select
        event_id,
        event_timestamp,

        -- Canonicalize event name. signup_complete is a typo of signup_completed
        -- (same prop shape, same downstream meaning).
        case
            when payload:event::string = 'signup_complete' then 'signup_completed'
            else payload:event::string
        end                                                  as event_name,
        payload:event::string                                as event_name_raw,

        payload:session_id::string                           as session_id,
        payload:anon_id::string                              as anon_id,
        payload:user_id::string                              as user_id,

        -- Generic props (kept for any unmodeled events)
        payload:props                                        as props,

        -- Funnel / page props
        payload:props:path::string                           as page_path,
        payload:props:source::string                         as traffic_source,
        -- Frontend writes the literal string "null" for missing referrer.
        nullif(payload:props:referrer::string, 'null')       as referrer,

        -- Email props
        payload:props:email_domain::string                   as email_domain,
        -- Stored as string "true"/"false" — coerce to boolean.
        case lower(payload:props:is_work_email::string)
            when 'true'  then true
            when 'false' then false
        end                                                  as is_work_email,

        -- Plan / payment props
        payload:props:plan::string                           as plan,
        payload:props:billing_period::string                 as billing_period,
        payload:props:payment_method::string                 as payment_method,

        -- Revenue: two competing schemas in the wild. Prefer the more specific
        -- "revenue", fall back to "rev". Both are USD per the props.currency check.
        coalesce(
            payload:props:revenue::float,
            payload:props:rev::float
        )                                                    as revenue_usd,
        payload:props:currency::string                       as currency,
        payload:props:amount::float                          as purchase_amount,
        payload:props:unit::string                           as purchase_unit,

        -- Login bridge
        payload:props:previous_anon_id::string               as previous_anon_id,
        payload:props:login_method::string                   as login_method,

        -- Feature use
        payload:props:feature::string                        as feature_name

    from src

)

select * from flattened
