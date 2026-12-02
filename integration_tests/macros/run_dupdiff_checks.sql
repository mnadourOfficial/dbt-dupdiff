{% macro dd_assert(cond, msg) %}
  {%- if not cond -%}{{ exceptions.raise_compiler_error('FAILED: ' ~ msg) }}{%- endif -%}
  {%- do print('  ok  ' ~ msg) -%}
{% endmacro %}

{% macro dd_pattern(r, cols) %}
  {%- for p in r.patterns -%}{%- if p.columns == cols -%}{{ return(p) }}{%- endif -%}{%- endfor -%}
  {{ return(none) }}
{% endmacro %}

{% macro run_dupdiff_checks() %}
  {%- do print('\n== full analysis') -%}
  {%- set r = dbt_dupdiff.dupdiff__analyze(keys=['order_id', 'line_id'], model='dd_orders') -%}
  {%- do dd_assert(r.total_rows == 16, 'total_rows = 16 (got ' ~ r.total_rows ~ ')') -%}
  {%- do dd_assert(r.total_keys == 9, 'total_keys = 9 (got ' ~ r.total_keys ~ ')') -%}
  {%- do dd_assert(r.duplicate_keys == 6, 'duplicate_keys = 6 (got ' ~ r.duplicate_keys ~ ')') -%}
  {%- do dd_assert(r.duplicate_rows == 13, 'duplicate_rows = 13 (got ' ~ r.duplicate_rows ~ ')') -%}
  {%- do dd_assert(r.excess_rows == 7, 'excess_rows = 7') -%}
  {%- do dd_assert(r.perfect_keys == 2 and r.perfect_rows == 4, 'perfect = 2 keys / 4 rows (NULL key grouped)') -%}
  {%- do dd_assert(r.partial_keys == 4 and r.partial_rows == 9, 'partial = 4 keys / 9 rows') -%}
  {%- do dd_assert(r.compared_columns == 5, 'compared_columns = 5') -%}
  {%- do dd_assert(r.columns[0].name == 'updated_at' and r.columns[0]['keys'] == 3, 'updated_at differs on 3 keys') -%}
  {%- set p_amount = dd_pattern(r, ['amount']) -%}
  {%- do dd_assert(p_amount is not none and p_amount['keys'] == 1, 'NULL vs value detected as a difference (amount)') -%}
  {%- set p_su = dd_pattern(r, ['status', 'updated_at']) -%}
  {%- do dd_assert(p_su is not none and p_su.example.key.order_id == '3', 'pattern status+updated_at, example key order_id=3') -%}
  {%- do dd_assert(p_su.example['values']['status'] | sort == ['NEW', 'SHIPPED'], 'example rows carry the differing values') -%}
  {%- set p6 = dd_pattern(r, ['updated_at']) -%}
  {%- do dd_assert(p6['keys'] == 1 and p6['rows'] == 3 and p6.example.rows_shown == 3, 'three-row key: 3 example rows') -%}
  {%- set codes = r.suggestions | map(attribute='code') | list -%}
  {%- do dd_assert('perfect' in codes and 'business' in codes, 'suggestions: perfect + business (got ' ~ codes ~ ')') -%}

  {%- do print('\n== exclude + glob') -%}
  {%- set r2 = dbt_dupdiff.dupdiff__analyze(keys='order_id,line_id', model='dd_orders', exclude=['_load*']) -%}
  {%- do dd_assert(r2.excluded_columns == ['_loaded_at'], 'excluded _loaded_at') -%}
  {%- set p = dd_pattern(r2, ['updated_at']) -%}
  {%- do dd_assert(p['keys'] == 2 and p['rows'] == 5, 'without _loaded_at, keys 4 and 6 share the updated_at pattern') -%}

  {%- do print('\n== where + table + no totals + max rows') -%}
  {%- set r3 = dbt_dupdiff.dupdiff__analyze(keys=['order_id', 'line_id'], table=target.schema ~ '.dd_orders',
                                         where='order_id >= 6', with_totals=false, max_example_rows=2) -%}
  {%- do dd_assert(r3.total_rows is none, 'with_totals=false skips totals') -%}
  {%- do dd_assert(r3.duplicate_keys == 2 and r3.perfect_keys == 1, 'where filter applied (keys 6 and 7)') -%}
  {%- do dd_assert(dd_pattern(r3, ['updated_at']).example.rows_shown == 2, 'max_example_rows respected') -%}

  {%- do print('\n== columns filter + cast_all') -%}
  {%- set r4 = dbt_dupdiff.dupdiff__analyze(keys=['order_id', 'line_id'], model='dd_orders', columns=['status', 'amount'], cast_all=true, examples=0) -%}
  {%- do dd_assert(r4.compared_columns == 2, 'only 2 columns compared') -%}
  {%- do dd_assert(r4.perfect_keys == 4, 'keys 2,4,6,7 identical on status+amount') -%}

  {%- do print('\n== unique key') -%}
  {%- set r5 = dbt_dupdiff.dupdiff__analyze(keys=['order_id', 'line_id', 'updated_at', '_loaded_at', 'amount'], model='dd_orders') -%}
  {%- do dd_assert(r5.duplicate_keys == 2, 'composite 5-column key: only true copies remain (keys 2 and 7)') -%}

  {%- do print('\n== float key (BigQuery cannot PARTITION BY FLOAT64)') -%}
  {%- set r6 = dbt_dupdiff.dupdiff__analyze(keys=['order_id', 'amount'], model='dd_orders') -%}
  {%- do dd_assert(r6.duplicate_keys == 6, 'float in key: 6 duplicated keys (got ' ~ r6.duplicate_keys ~ ')') -%}

  {%- do print('\n== renderers') -%}
  {%- do print(dbt_dupdiff.dupdiff__render_text(r, 'fr')) -%}
  {%- do print(dbt_dupdiff.dupdiff__render_markdown(r, 'en')) -%}
  {%- set j = tojson(r) -%}
  {%- do dd_assert(fromjson(j).duplicate_keys == 6, 'report is JSON-serialisable') -%}
  {%- do print('\nALL CHECKS PASSED') -%}
{% endmacro %}
