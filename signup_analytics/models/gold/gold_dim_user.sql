-- Gold dimension: one row per resolved person who ever signed up (i.e., has a
-- known user_id). Anonymous-only sessions are excluded — they belong to
-- gold_signup_funnel only and would inflate "user" counts here.

with events as (

    select * from {{ ref('silver_events_resolved') }}
    where user_id is not null
       or person_id in (select user_id from {{ ref('silver_identity_map') }})

),

agg as (

    select
        person_id as user_id,

        min(event_timestamp)                          as first_seen_at,
        max(event_timestamp)                          as last_seen_at,

        min(case when event_name = 'signup_completed' then event_timestamp end) as signed_up_at,

        max(case when event_name = 'signup_completed' then plan        end) as plan,
        max(case when event_name = 'signup_completed' then revenue_usd end) as initial_revenue_usd,
        max(case when event_name = 'email_entered'    then email_domain end) as email_domain,
        max(case when event_name = 'email_entered'    then is_work_email end) as is_work_email,

        count_if(event_name = 'login')        as login_count,
        count_if(event_name = 'feature_used') as feature_use_count,
        count_if(event_name = 'purchase')     as purchase_count,
        sum(case when event_name = 'purchase' then purchase_amount end) as lifetime_purchase_amount

    from events
    group by 1

)

select * from agg
where signed_up_at is not null
