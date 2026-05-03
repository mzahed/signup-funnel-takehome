-- Silver (canonical): identity-resolved event stream. This is the silver-layer
-- output downstream gold marts should consume.
-- Every event gets a `person_id` that is stable across the anon -> auth boundary:
--   * If the event already has a user_id, person_id = user_id.
--   * Else if the event's anon_id is bridged to some user_id in silver_identity_map,
--     person_id = that user_id (the FIRST bridged one — see ranking below).
--   * Else, the user is still purely anonymous and person_id = the anon_id.
--
-- We tag each row with how it was resolved so the gold layer can quantify how
-- much of pre-signup activity we can credit back to a known user vs. how much
-- is permanently anonymous.

with events as (

    select * from {{ ref('silver_events_deduped') }}

),

-- For anon_ids that map to multiple user_ids (rare; would imply a shared
-- device), pick the earliest bridged user_id deterministically.
ranked_map as (

    select
        anon_id,
        user_id,
        first_bridged_at,
        row_number() over (partition by anon_id order by first_bridged_at, user_id) as rn
    from {{ ref('silver_identity_map') }}

),

map as (

    select anon_id, user_id, first_bridged_at
    from ranked_map
    where rn = 1

),

resolved as (

    select
        e.event_id,
        e.event_timestamp,
        e.event_name,
        e.event_name_raw,
        e.session_id,
        e.anon_id,
        e.user_id,

        coalesce(e.user_id, m.user_id, e.anon_id) as person_id,

        case
            when e.user_id is not null            then 'authenticated'
            when m.user_id is not null            then 'stitched_via_bridge'
            when e.anon_id is not null            then 'anonymous'
            else                                       'unidentified'
        end as identity_source,

        e.page_path,
        e.traffic_source,
        e.referrer,
        e.email_domain,
        e.is_work_email,
        e.plan,
        e.billing_period,
        e.payment_method,
        e.revenue_usd,
        e.currency,
        e.purchase_amount,
        e.purchase_unit,
        e.previous_anon_id,
        e.login_method,
        e.feature_name

    from events e
    left join map m on e.anon_id = m.anon_id and e.user_id is null

)

select * from resolved
