{#- BigQuery only: same rows as dd_orders, with non-groupable types
    (STRUCT, ARRAY, JSON, GEOGRAPHY) that must go through to_json_string / st_astext. -#}
{{ config(materialized='table', enabled=(target.type == 'bigquery')) }}

select
    order_id,
    line_id,
    struct(status, amount) as info,              -- differs on keys 3 (status) and 5 (NULL vs 50)
    [customer, 'vip'] as tags,                   -- never differs
    to_json(struct(updated_at)) as payload,      -- differs on keys 3, 4, 6
    st_geogpoint(order_id, coalesce(amount, 0) / 10) as geo,   -- differs on key 5
    updated_at
from {{ ref('dd_orders') }}
