{#- BigQuery only: 1,000,000 base rows partitioned by day, with realistic duplicates:
      2,000 ids loaded twice                -> perfect duplicates
      1,000 ids with a newer version        -> updated_at + _loaded_at (+ status for 667 of them)
        100 ids with a conflicting amount   -> amount
    Expected: 3,100 duplicated keys, 6,200 duplicated rows, 1,003,100 rows in total. -#}
{{ config(
    materialized='table',
    enabled=(target.type == 'bigquery'),
    partition_by={'field': 'event_date', 'data_type': 'date'}
) }}

with base as (
    select
        id,
        date_add(date '2026-11-01', interval mod(id, 30) day) as event_date,
        concat('cust_', cast(mod(id, 5000) as string)) as customer_id,
        round(mod(id * 7919, 100000) / 100, 2) as amount,
        if(mod(id, 3) = 0, 'SHIPPED', 'NEW') as status,
        timestamp_add(timestamp '2026-11-01 00:00:00', interval id second) as updated_at,
        timestamp '2026-11-02 00:00:00' as _loaded_at
    from unnest(generate_array(1, 1000000)) as id
)

select * from base

union all  -- double load
select * from base where mod(id, 500) = 0

union all  -- newer version of the same record (history not filtered)
select * replace (
    timestamp_add(updated_at, interval 1 day) as updated_at,
    'SHIPPED' as status,
    timestamp '2026-11-03 00:00:00' as _loaded_at
)
from base where mod(id, 1000) = 7

union all  -- two sources disagree on the amount
select * replace (amount + 1 as amount)
from base where mod(id, 10000) = 3
