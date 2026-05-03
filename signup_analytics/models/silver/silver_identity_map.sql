-- Silver (identity bridge): one (anon_id <-> user_id) row per observed link.
-- Two source patterns exist:
--   1. signup_completed events: top-level anon_id + top-level user_id
--   2. login events:            top-level user_id + props.previous_anon_id
-- We union them, keep the first observation per pair, and emit one row
-- per (anon_id, user_id) link.
--
-- Note: a small number of users have multiple anon_ids (cleared cookies, new
-- device before re-login). We keep all bridges so silver_events_resolved can
-- fan-in correctly.

with bridges as (

    select
        anon_id,
        user_id,
        event_timestamp as bridged_at,
        'signup_completed' as bridge_source
    from {{ ref('silver_events_flat') }}
    where event_name = 'signup_completed'
      and anon_id is not null
      and user_id is not null

    union all

    select
        previous_anon_id as anon_id,
        user_id,
        event_timestamp as bridged_at,
        'login' as bridge_source
    from {{ ref('silver_events_flat') }}
    where event_name = 'login'
      and previous_anon_id is not null
      and user_id is not null

),

dedup as (

    select
        anon_id,
        user_id,
        min(bridged_at) as first_bridged_at,
        -- preserve which source(s) attested to the link
        listagg(distinct bridge_source, ',') within group (order by bridge_source)
            as bridge_sources
    from bridges
    group by 1, 2

)

select * from dedup
