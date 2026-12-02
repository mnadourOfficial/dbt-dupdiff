{#- ---------------------------------------------------------------------------
    dupdiff__analyze: runs the analysis and returns a plain dict (the report).
    Used by the `dupdiff` run-operation, by integration tests, and callable
    from your own macros.
--------------------------------------------------------------------------- -#}

{% macro dupdiff__analyze(keys, model=none, source=none, table=none, where=none, exclude=none, columns=none,
                          examples=5, max_example_rows=10, with_totals=true, cast_all=false, show_sql=false) %}
  {%- if not execute -%}{{ return({}) }}{%- endif -%}

  {%- set relation = dbt_dupdiff.dupdiff__resolve_relation(model=model, source=source, table=table) -%}
  {%- set plan = dbt_dupdiff.dupdiff__plan(relation, keys, exclude, columns, cast_all) -%}
  {%- set key_names = plan['keys'] -%}
  {%- set compare = plan['compare'] -%}

  {#- ---- Query 1: patterns + totals ------------------------------------- -#}
  {%- set q1 = dbt_dupdiff.dupdiff__patterns_sql(relation, key_names, compare, where, with_totals, plan['key_part']) -%}
  {%- if show_sql -%}{%- do print('-- dupdiff query 1/2 (patterns)\n' ~ q1 ~ ';\n') -%}{%- endif -%}
  {%- set res = run_query(q1) -%}

  {%- set totals = {'rows': none, 'keys': none} -%}
  {%- set patterns = [] -%}
  {%- for row in res.rows -%}
    {%- if row['dd__kind'] == 'totals' -%}
      {%- do totals.update({'keys': (row['dd__pkeys'] or 0) | int, 'rows': (row['dd__prows'] or 0) | int}) -%}
    {%- else -%}
      {%- set idx = [] -%}
      {%- for part in (row['dd__pattern'] | string)[1:].split(',') -%}
        {%- if part -%}{%- do idx.append(part | int) -%}{%- endif -%}
      {%- endfor -%}
      {%- set cols = [] -%}
      {%- for i in idx -%}{%- do cols.append(compare[i]['name']) -%}{%- endfor -%}
      {%- set ex_key = {} -%}
      {%- for k in key_names -%}
        {%- set v = row['dd__k' ~ loop.index0] -%}
        {%- do ex_key.update({k: none if v is none else v | string}) -%}
      {%- endfor -%}
      {%- do patterns.append({
            'pattern': row['dd__pattern'] | string,
            'idx': idx,
            'columns': cols,
            'keys': row['dd__pkeys'] | int,
            'rows': row['dd__prows'] | int,
            'example': {'key': ex_key, 'rows': row['dd__ex_rows'] | int, 'rows_shown': 0, 'values': {}}
          }) -%}
    {%- endif -%}
  {%- endfor -%}
  {%- set patterns = patterns | sort(attribute='keys,rows', reverse=true) -%}

  {#- ---- Aggregates derived from patterns ------------------------------- -#}
  {%- set agg = {'dup_keys': 0, 'dup_rows': 0, 'perfect_keys': 0, 'perfect_rows': 0} -%}
  {%- set counts = {} -%}
  {%- for p in patterns -%}
    {%- do agg.update({'dup_keys': agg.dup_keys + p['keys'], 'dup_rows': agg.dup_rows + p['rows']}) -%}
    {%- if p['idx'] | length == 0 -%}
      {%- do agg.update({'perfect_keys': agg.perfect_keys + p['keys'], 'perfect_rows': agg.perfect_rows + p['rows']}) -%}
    {%- endif -%}
    {%- for i in p['idx'] -%}
      {%- do counts.update({i: counts.get(i, 0) + p['keys']}) -%}
    {%- endfor -%}
  {%- endfor -%}
  {%- set partial_keys = agg.dup_keys - agg.perfect_keys -%}

  {%- set col_stats = [] -%}
  {%- for c in compare -%}
    {%- set n = counts.get(loop.index0, 0) -%}
    {%- if n > 0 -%}
      {%- do col_stats.append({'name': c['name'], 'keys': n, 'pct_of_partial': dbt_dupdiff.dupdiff__pct(n, partial_keys)}) -%}
    {%- endif -%}
  {%- endfor -%}
  {%- set col_stats = col_stats | sort(attribute='keys', reverse=true) -%}

  {#- ---- Query 2: example rows for the top partial patterns -------------- -#}
  {%- set top = [] -%}
  {%- for p in patterns -%}
    {%- if p['idx'] | length > 0 and top | length < (examples | int) -%}{%- do top.append(p) -%}{%- endif -%}
  {%- endfor -%}
  {%- if top | length > 0 -%}
    {%- set needed = [] -%}
    {%- for p in top -%}{%- for i in p['idx'] -%}
      {%- if i not in needed -%}{%- do needed.append(i) -%}{%- endif -%}
    {%- endfor -%}{%- endfor -%}
    {%- set q2 = dbt_dupdiff.dupdiff__examples_sql(relation, key_names, compare, where, top | map(attribute='pattern') | list, needed | sort, max_example_rows, plan['key_part']) -%}
    {%- if show_sql -%}{%- do print('-- dupdiff query 2/2 (examples)\n' ~ q2 ~ ';\n') -%}{%- endif -%}
    {%- set ex_res = run_query(q2) -%}
    {%- for p in top -%}
      {%- set values = {} -%}
      {%- for i in p['idx'] -%}{%- do values.update({compare[i]['name']: []}) -%}{%- endfor -%}
      {%- set shown = [] -%}
      {%- for row in ex_res.rows -%}
        {%- if (row['dd__pattern'] | string) == p['pattern'] -%}
          {%- do shown.append(1) -%}
          {%- for i in p['idx'] -%}
            {%- set v = row['dd__c' ~ i] -%}
            {%- do values[compare[i]['name']].append(none if v is none else v | string) -%}
          {%- endfor -%}
        {%- endif -%}
      {%- endfor -%}
      {%- do p['example'].update({'values': values, 'rows_shown': shown | length}) -%}
    {%- endfor -%}
  {%- endif -%}

  {#- ---- Report ---------------------------------------------------------- -#}
  {%- set out_patterns = [] -%}
  {%- for p in patterns -%}
    {%- do out_patterns.append({
          'columns': p['columns'],
          'type': 'perfect' if p['idx'] | length == 0 else 'partial',
          'keys': p['keys'],
          'rows': p['rows'],
          'example': p['example']
        }) -%}
  {%- endfor -%}

  {%- set report = {
        'relation': (relation | string) | replace('`', '') | replace('"', ''),
        'keys': key_names,
        'where': where,
        'total_rows': totals['rows'],
        'total_keys': totals['keys'],
        'compared_columns': compare | length,
        'excluded_columns': plan['excluded'],
        'duplicate_keys': agg.dup_keys,
        'duplicate_rows': agg.dup_rows,
        'excess_rows': agg.dup_rows - agg.dup_keys,
        'perfect_keys': agg.perfect_keys,
        'perfect_rows': agg.perfect_rows,
        'partial_keys': partial_keys,
        'partial_rows': agg.dup_rows - agg.perfect_rows,
        'columns': col_stats,
        'patterns': out_patterns
      } -%}
  {%- do report.update({'suggestions': dbt_dupdiff.dupdiff__suggestions(report)}) -%}
  {{ return(report) }}
{% endmacro %}


{#- Heuristics turning the numbers into next steps. Returns a list of
    {'code': ..., 'params': {...}} so renderers can translate them. -#}
{% macro dupdiff__suggestions(r) %}
  {%- set out = [] -%}
  {%- if r.duplicate_keys == 0 -%}{{ return(out) }}{%- endif -%}
  {%- set keys_sql = r['keys'] | join(', ') -%}
  {%- set tech_rx = '(^_|updated|modified|loaded|ingest|inserted|extract|timestamp|_at$|_ts$|_dt$|date|version|batch|run_id|etl|dbt|file|offset|partition|sequence)' -%}

  {%- if r.perfect_keys > 0 -%}
    {%- do out.append({'code': 'perfect', 'params': {'n': r.perfect_keys, 'keys': keys_sql}}) -%}
  {%- endif -%}

  {%- set version_col = [] -%}
  {%- if r.columns | length > 0 -%}
    {%- set top = r.columns[0] -%}
    {%- if top.pct_of_partial >= 90 and modules.re.search(tech_rx, top.name | lower) -%}
      {%- do version_col.append(top.name) -%}
      {%- do out.append({'code': 'version', 'params': {'col': top.name, 'pct': top.pct_of_partial, 'keys': keys_sql}}) -%}
    {%- endif -%}
  {%- endif -%}

  {%- if r.compared_columns >= 4 -%}
    {%- set wide = [] -%}
    {%- for p in r.patterns -%}
      {%- if (p.columns | length) * 2 > r.compared_columns -%}{%- do wide.append(p['keys']) -%}{%- endif -%}
    {%- endfor -%}
    {%- if wide | length > 0 -%}
      {%- do out.append({'code': 'grain', 'params': {'n': wide | sum}}) -%}
    {%- endif -%}
  {%- endif -%}

  {%- set business = [] -%}
  {%- for c in r.columns -%}
    {%- if c.name not in version_col and not modules.re.search(tech_rx, c.name | lower) and business | length < 3 -%}
      {%- do business.append(c.name) -%}
    {%- endif -%}
  {%- endfor -%}
  {%- if business | length > 0 -%}
    {%- do out.append({'code': 'business', 'params': {'cols': business | join(', ')}}) -%}
  {%- endif -%}

  {%- set null_key = [] -%}
  {%- for p in r.patterns -%}
    {%- for k, v in p.example.key.items() -%}{%- if v is none -%}{%- do null_key.append(k) -%}{%- endif -%}{%- endfor -%}
  {%- endfor -%}
  {%- if null_key | length > 0 -%}
    {%- do out.append({'code': 'null_key', 'params': {'cols': null_key | unique | join(', ')}}) -%}
  {%- endif -%}
  {{ return(out) }}
{% endmacro %}
