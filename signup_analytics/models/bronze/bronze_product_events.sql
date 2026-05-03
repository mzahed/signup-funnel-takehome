-- Bronze: raw event landing zone.
-- Thin pass-through over the JSON source with ingestion metadata attached.
-- No business logic, no flattening. Schema is intentionally unstructured (variant)
-- so we never lose payload shape if the producer changes.
--
-- In production this model would NOT be owned by dbt — it would be the
-- Snowpipe-landed table itself, written to a `bronze` schema by the ingestion
-- pipeline. We model it here so the medallion DAG is explicit end-to-end.

select
    event_id,
    event_timestamp,
    payload,
    current_timestamp() as _dbt_loaded_at
from {{ source('raw_product', 'RAW_PRODUCT_EVENTS') }}
