-- Silver (dedup): race-condition dedupe over the flattened event stream.
-- Empirically the duplicates in the source are double-fires of the SAME logical
-- event by the same actor (same session_id, same props), separated by a short
-- window (~20 min in this dataset). We keep the EARLIEST occurrence per
-- (actor, event_name, session_id) tuple — the latter fires are the noise.
--
-- For events without a session_id (handful of rows), we fall back to
-- (actor, event_name, event_id) which trivially keeps every row.

with base as (

    select
        e.*,
        coalesce(e.user_id, e.anon_id) as actor_id_raw
    from {{ ref('silver_events_flat') }} e

),

ranked as (

    select
        b.*,
        row_number() over (
            partition by
                actor_id_raw,
                event_name,
                coalesce(session_id, event_id)  -- fallback never collides
            order by event_timestamp asc, event_id asc
        ) as rn
    from base b

)

select
    * exclude (rn, actor_id_raw)
from ranked
where rn = 1
