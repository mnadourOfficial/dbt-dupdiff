{% macro run_dupdiff_bigquery_checks() %}
  {%- if target.type != 'bigquery' -%}
    {{ exceptions.raise_compiler_error('run with --target bigquery') }}
  {%- endif -%}

  {%- do print('\n== nested types (STRUCT / ARRAY / JSON / GEOGRAPHY)') -%}
  {%- set r = dbt_dupdiff.dupdiff__analyze(keys=['order_id', 'line_id'], model='dd_orders_nested') -%}
  {%- do dd_assert(r.duplicate_keys == 6 and r.perfect_keys == 2, '6 duplicated keys, 2 perfect') -%}
  {%- do dd_assert(dd_pattern(r, ['payload', 'updated_at'])['keys'] == 2, 'JSON payload compared (keys 4 and 6)') -%}
  {%- do dd_assert(dd_pattern(r, ['info', 'payload', 'updated_at']) is not none, 'STRUCT info compared (key 3)') -%}
  {%- do dd_assert(dd_pattern(r, ['info', 'geo']) is not none, 'STRUCT with NULL field + GEOGRAPHY compared (key 5)') -%}
  {%- do dd_assert('tags' not in (r.columns | map(attribute='name') | list), 'identical ARRAY never flagged') -%}
  {%- do print(dbt_dupdiff.dupdiff__render_text(r, 'fr')) -%}

  {%- do print('\n== 1M rows, partitioned') -%}
  {%- set b = dbt_dupdiff.dupdiff__analyze(keys='id', model='dd_big') -%}
  {%- do dd_assert(b.total_rows == 1003100, 'total_rows = 1,003,100 (got ' ~ b.total_rows ~ ')') -%}
  {%- do dd_assert(b.total_keys == 1000000, 'total_keys = 1,000,000') -%}
  {%- do dd_assert(b.duplicate_keys == 3100 and b.duplicate_rows == 6200, '3,100 keys / 6,200 rows duplicated') -%}
  {%- do dd_assert(b.perfect_keys == 2000, '2,000 perfect duplicates') -%}
  {%- do dd_assert(dd_pattern(b, ['status', 'updated_at', '_loaded_at'])['keys'] == 667, '667 versions with a status change') -%}
  {%- do dd_assert(dd_pattern(b, ['updated_at', '_loaded_at'])['keys'] == 333, '333 versions without status change') -%}
  {%- do dd_assert(dd_pattern(b, ['amount'])['keys'] == 100, '100 amount conflicts') -%}
  {%- set codes = b.suggestions | map(attribute='code') | list -%}
  {%- do dd_assert('version' in codes and 'perfect' in codes and 'business' in codes, 'suggestions perfect + version + business (got ' ~ codes ~ ')') -%}
  {%- do print(dbt_dupdiff.dupdiff__render_text(b, 'fr')) -%}

  {%- do print('\n== partition filter + exclude') -%}
  {%- set p = dbt_dupdiff.dupdiff__analyze(keys='id', model='dd_big', where="event_date = '2026-11-08'", exclude=['_loaded_at'], examples=2) -%}
  {%- do dd_assert(p.total_rows < 40000 and p.duplicate_keys > 0, 'where on partition: ' ~ p.total_rows ~ ' rows, ' ~ p.duplicate_keys ~ ' duplicated keys') -%}
  {%- do dd_assert('_loaded_at' not in (p.columns | map(attribute='name') | list), '_loaded_at excluded') -%}

  {%- do print('\nALL BIGQUERY CHECKS PASSED') -%}
{% endmacro %}
