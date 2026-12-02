{#- ---------------------------------------------------------------------------
    Generic test: a drop-in replacement for `unique` / `unique_combination_of_columns`
    that tells you WHY the key is duplicated.

    Fails with one row per duplicated key:
      <key columns> | n_rows | duplicate_type (perfect|partial) | differing_columns

    models:
      - name: fct_orders
        data_tests:
          - dbt_dupdiff.dupdiff_unique:
              keys: [order_id, line_id]
              exclude: ['_loaded_at']
              config:
                store_failures: true      # keeps the table of keys + differing columns
                where: "order_date >= current_date() - 7"

    Column-level form also works:
        columns:
          - name: order_id
            data_tests: [dbt_dupdiff.dupdiff_unique]
--------------------------------------------------------------------------- -#}

{% test dupdiff_unique(model, column_name=none, keys=none, exclude=none, columns=none, cast_all=false) %}
  {%- set key_list_in = dbt_dupdiff.dupdiff__as_list(keys) if keys else [column_name] -%}
  {%- if not execute -%}
    select 1 as dd__placeholder where 1 = 0
  {%- else -%}
    {%- set plan = dbt_dupdiff.dupdiff__plan(model, key_list_in, exclude, columns, cast_all) -%}
    {%- set kq = [] -%}
    {%- for k in plan['keys'] -%}{%- do kq.append(adapter.quote(k)) -%}{%- endfor -%}
    {{ dbt_dupdiff.dupdiff__flags_sql(model, plan['keys'], plan['compare'], none, 'name', plan['key_part']) }}
    select
        {{ kq | join(', ') }},
        dd__rows as n_rows,
        case when dd__pattern = '' then 'perfect' else 'partial' end as duplicate_type,
        dd__pattern as differing_columns
    from dd_keys
  {%- endif -%}
{% endtest %}
