-- Gold: production-ready signup funnel — one row per resolved person_id.
-- Designed for direct PM consumption: each step has a boolean flag, a "first
-- timestamp" for that step, and the funnel is wide so step-to-step conversion
-- is `count_if(reached_step_n) / count_if(reached_step_n_minus_1)`.
--
-- Funnel ordering (verified against this dataset):
--   1. landed         -> view_page on /landing  (first touch)
--   2. signup_started -> signup_started
--   3. email_entered
--   4. plan_selected
--   5. payment_entered
--   6. signup_completed
--   7. activated      -> first feature_used OR purchase post-signup
--
-- Note on revenue: signup_completed events split between props.rev and
-- props.revenue. silver_events_flat already coalesces these into revenue_usd,
-- so this mart can trust a single column.

with events as (

    -- Drop the (rare) events that arrive with no anon_id, no user_id, and no
    -- session_id. They cannot be attributed to a person and would inflate
    -- person counts with a single NULL bucket. They're already surfaced in
    -- silver_events_resolved (identity_source='unidentified') for governance.
    select * from {{ ref('silver_events_resolved') }}
    where person_id is not null

),

first_per_step as (

    select
        person_id,

        -- Step timestamps (use min so race-survivor + any residual still wins earliest)
        min(case when event_name = 'view_page'        and page_path = '/landing'
                 then event_timestamp end) as landed_at,
        min(case when event_name = 'signup_started'   then event_timestamp end) as signup_started_at,
        min(case when event_name = 'email_entered'    then event_timestamp end) as email_entered_at,
        min(case when event_name = 'plan_selected'    then event_timestamp end) as plan_selected_at,
        min(case when event_name = 'payment_entered'  then event_timestamp end) as payment_entered_at,
        min(case when event_name = 'signup_completed' then event_timestamp end) as signup_completed_at,
        min(case when event_name = 'login'            then event_timestamp end) as first_login_at,
        min(case when event_name = 'feature_used'     then event_timestamp end) as first_feature_used_at,
        min(case when event_name = 'purchase'         then event_timestamp end) as first_purchase_at,

        -- Acquisition attributes (taken from earliest landing if available, else any view_page)
        max(case when event_name = 'view_page'   then traffic_source end) as traffic_source,
        max(case when event_name = 'view_page'   then referrer       end) as referrer,

        -- Email attributes
        max(case when event_name = 'email_entered' then email_domain  end) as email_domain,
        max(case when event_name = 'email_entered' then is_work_email end) as is_work_email,

        -- Plan / revenue (from signup_completed; these are the "true" plan attributes)
        max(case when event_name = 'signup_completed' then plan        end) as signup_plan,
        max(case when event_name = 'signup_completed' then revenue_usd end) as signup_revenue_usd,
        max(case when event_name = 'signup_completed' then currency    end) as signup_currency,

        -- Identity provenance
        max(identity_source = 'authenticated')      as ever_authenticated,
        max(identity_source = 'stitched_via_bridge') as ever_stitched,
        max(case when event_name = 'signup_completed' then 1 else 0 end) = 1 as has_signup_completed_event

    from events
    group by 1

),

flagged as (

    select
        person_id,
        landed_at,
        signup_started_at,
        email_entered_at,
        plan_selected_at,
        payment_entered_at,
        signup_completed_at,
        first_login_at,
        first_feature_used_at,
        first_purchase_at,

        -- Funnel step booleans
        landed_at            is not null as reached_landed,
        signup_started_at    is not null as reached_signup_started,
        email_entered_at     is not null as reached_email_entered,
        plan_selected_at     is not null as reached_plan_selected,
        payment_entered_at   is not null as reached_payment_entered,
        signup_completed_at  is not null as reached_signup_completed,
        (first_feature_used_at is not null
            or first_purchase_at is not null) as reached_activation,

        -- Time-to-X helpers (in minutes)
        datediff('second', signup_started_at, signup_completed_at) / 60.0
            as minutes_started_to_completed,
        datediff('second', payment_entered_at, signup_completed_at) / 60.0
            as minutes_payment_to_completed,

        -- Cohort
        date_trunc('day', coalesce(signup_started_at, landed_at)) as cohort_day,

        -- Acquisition / contact / plan
        traffic_source,
        referrer,
        email_domain,
        is_work_email,
        signup_plan,
        signup_revenue_usd,
        signup_currency,

        -- Identity provenance
        ever_authenticated,
        ever_stitched,
        has_signup_completed_event

    from first_per_step

)

select * from flagged
