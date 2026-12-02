{#- ---------------------------------------------------------------------------
    dupdiff helpers: argument parsing, relation resolution, column planning.
--------------------------------------------------------------------------- -#}

{#- Accept a list or a comma-separated string, return a clean list. -#}
{% macro dupdiff__as_list(value) %}
  {%- if value is none -%}
    {{ return([]) }}
  {%- elif value is string -%}
    {%- set out = [] -%}
    {%- for v in value.split(',') -%}
      {%- if v.strip() -%}{%- do out.append(v.strip()) -%}{%- endif -%}
    {%- endfor -%}
    {{ return(out) }}
  {%- else -%}
    {{ return(value | list) }}
  {%- endif -%}
{% endmacro %}


{#- Case-insensitive glob match (* and ?) against a list of patterns. -#}
{% macro dupdiff__matches_any(name, patterns) %}
  {%- for p in patterns -%}
    {%- set rx = '^' ~ (modules.re.escape(p | lower) | replace('\\*', '.*') | replace('\\?', '.')) ~ '$' -%}
    {%- if modules.re.match(rx, name | lower) -%}{{ return(true) }}{%- endif -%}
  {%- endfor -%}
  {{ return(false) }}
{% endmacro %}


{#- Resolve exactly one of model / source / table into a relation. -#}
{% macro dupdiff__resolve_relation(model=none, source=none, table=none) %}
  {%- if model -%}
    {{ return(builtins.ref(model)) }}
  {%- elif source -%}
    {%- set parts = source.split('.') -%}
    {%- if parts | length != 2 -%}
      {{ exceptions.raise_compiler_error("dupdiff: `source` must look like 'source_name.table_name', got '" ~ source ~ "'") }}
    {%- endif -%}
    {{ return(builtins.source(parts[0], parts[1])) }}
  {%- elif table -%}
    {%- set parts = table.replace('`', '').replace('"', '').split('.') -%}
    {%- if parts | length == 3 -%}
      {%- set db, sch, ident = parts[0], parts[1], parts[2] -%}
    {%- elif parts | length == 2 -%}
      {%- set db, sch, ident = target.database, parts[0], parts[1] -%}
    {%- elif parts | length == 1 -%}
      {%- set db, sch, ident = target.database, target.schema, parts[0] -%}
    {%- else -%}
      {{ exceptions.raise_compiler_error("dupdiff: cannot parse table '" ~ table ~ "' (expected project.dataset.table)") }}
    {%- endif -%}
    {%- set rel = adapter.get_relation(database=db, schema=sch, identifier=ident) -%}
    {%- if rel is none -%}
      {{ exceptions.raise_compiler_error("dupdiff: table '" ~ db ~ "." ~ sch ~ "." ~ ident ~ "' not found (or no access)") }}
    {%- endif -%}
    {{ return(rel) }}
  {%- else -%}
    {{ exceptions.raise_compiler_error("dupdiff: pass one of `model`, `source` or `table`") }}
  {%- endif -%}
{% endmacro %}


{#- Columns of a relation (with types) or of a subquery string (names only). -#}
{% macro dupdiff__columns(relation) %}
  {%- set out = [] -%}
  {%- if relation.identifier is defined and relation.identifier -%}
    {%- for c in adapter.get_columns_in_relation(relation) -%}
      {%- do out.append({'name': c.name, 'data_type': c.data_type}) -%}
    {%- endfor -%}
  {%- else -%}
    {%- for name in get_columns_in_query('select * from ' ~ relation) -%}
      {%- do out.append({'name': name, 'data_type': none}) -%}
    {%- endfor -%}
  {%- endif -%}
  {{ return(out) }}
{% endmacro %}


{#- Expression used to compare a column inside COUNT(DISTINCT ...).
    Adapter-dispatched: BigQuery cannot COUNT(DISTINCT) a STRUCT / ARRAY / JSON. -#}
{% macro dupdiff__comparable(column, data_type=none, cast_all=false) %}
  {{ return(adapter.dispatch('dupdiff_comparable', 'dbt_dupdiff')(column, data_type, cast_all)) }}
{% endmacro %}

{% macro default__dupdiff_comparable(column, data_type, cast_all) %}
  {%- set q = adapter.quote(column) -%}
  {%- if cast_all -%}
    {{ return('cast(' ~ q ~ ' as ' ~ dbt.type_string() ~ ')') }}
  {%- endif -%}
  {{ return(q) }}
{% endmacro %}

{% macro bigquery__dupdiff_comparable(column, data_type, cast_all) %}
  {%- set q = adapter.quote(column) -%}
  {%- set t = (data_type or '') | upper -%}
  {%- if t.startswith('GEOGRAPHY') -%}
    {{ return('st_astext(' ~ q ~ ')') }}
  {%- elif cast_all or not t or t.startswith('STRUCT') or t.startswith('ARRAY') or t.startswith('RECORD') or t.startswith('JSON') or t.startswith('RANGE') -%}
    {#- Unknown type (subquery) or non-groupable type: compare its JSON form. -#}
    {{ return('to_json_string(' ~ q ~ ')') }}
  {%- endif -%}
  {{ return(q) }}
{% endmacro %}


{#- Expression used for a key inside PARTITION BY / ORDER BY of a window.
    BigQuery refuses to partition by FLOAT64, STRUCT, ARRAY, JSON or GEOGRAPHY. -#}
{% macro dupdiff__partition_key(column, data_type=none) %}
  {{ return(adapter.dispatch('dupdiff_partition_key', 'dbt_dupdiff')(column, data_type)) }}
{% endmacro %}

{% macro default__dupdiff_partition_key(column, data_type) %}
  {{ return(adapter.quote(column)) }}
{% endmacro %}

{% macro bigquery__dupdiff_partition_key(column, data_type) %}
  {%- set q = adapter.quote(column) -%}
  {%- set t = (data_type or '') | upper -%}
  {%- if t.startswith('GEOGRAPHY') -%}
    {{ return('st_astext(' ~ q ~ ')') }}
  {%- elif t.startswith('FLOAT') or t.startswith('STRUCT') or t.startswith('ARRAY') or t.startswith('RECORD') or t.startswith('JSON') or t.startswith('RANGE') -%}
    {{ return('to_json_string(' ~ q ~ ')') }}
  {%- endif -%}
  {{ return(q) }}
{% endmacro %}


{#- Decide key columns and compared columns. -#}
{% macro dupdiff__plan(relation, keys, exclude=none, columns=none, cast_all=false) %}
  {%- set all_cols = dbt_dupdiff.dupdiff__columns(relation) -%}
  {%- if all_cols | length == 0 -%}
    {{ exceptions.raise_compiler_error("dupdiff: no columns found for " ~ relation ~ " (does it exist? run `dbt run` / `dbt seed` first)") }}
  {%- endif -%}

  {%- set by_lower = {} -%}
  {%- for c in all_cols -%}{%- do by_lower.update({c.name | lower: c}) -%}{%- endfor -%}

  {%- set key_names = [] -%}
  {%- set key_part = [] -%}
  {%- for k in dbt_dupdiff.dupdiff__as_list(keys) -%}
    {%- if (k | lower) not in by_lower -%}
      {{ exceptions.raise_compiler_error("dupdiff: key column '" ~ k ~ "' not found in " ~ relation ~ ". Available: " ~ (all_cols | map(attribute='name') | join(', '))) }}
    {%- endif -%}
    {%- do key_names.append(by_lower[k | lower].name) -%}
    {%- do key_part.append(dbt_dupdiff.dupdiff__partition_key(by_lower[k | lower].name, by_lower[k | lower].data_type)) -%}
  {%- endfor -%}
  {%- if key_names | length == 0 -%}
    {{ exceptions.raise_compiler_error("dupdiff: `keys` is required (a column or a list of columns)") }}
  {%- endif -%}

  {%- set excl = dbt_dupdiff.dupdiff__as_list(var('dupdiff_exclude', [])) + dbt_dupdiff.dupdiff__as_list(exclude) -%}
  {%- set only = dbt_dupdiff.dupdiff__as_list(columns) -%}
  {%- set lower_keys = key_names | map('lower') | list -%}
  {%- set compare = [] -%}
  {%- set excluded = [] -%}
  {%- for c in all_cols -%}
    {%- if (c.name | lower) not in lower_keys -%}
      {%- if only and not dbt_dupdiff.dupdiff__matches_any(c.name, only) -%}
        {%- do excluded.append(c.name) -%}
      {%- elif excl and dbt_dupdiff.dupdiff__matches_any(c.name, excl) -%}
        {%- do excluded.append(c.name) -%}
      {%- else -%}
        {%- do compare.append({'name': c.name, 'data_type': c.data_type, 'expr': dbt_dupdiff.dupdiff__comparable(c.name, c.data_type, cast_all)}) -%}
      {%- endif -%}
    {%- endif -%}
  {%- endfor -%}
  {{ return({'keys': key_names, 'key_part': key_part, 'compare': compare, 'excluded': excluded}) }}
{% endmacro %}


{#- Number formatting: 12345 -> "12,345" (en) / "12 345" (fr). -#}
{% macro dupdiff__n(value, lang='en') %}
  {%- set s = "{:,}".format((value or 0) | int) -%}
  {{ return(s.replace(',', ' ') if lang == 'fr' else s) }}
{% endmacro %}

{% macro dupdiff__pct(part, whole) %}
  {%- if not whole -%}{{ return(0.0) }}{%- endif -%}
  {{ return(((part * 1000.0 / whole) | round) / 10.0) }}
{% endmacro %}

{% macro dupdiff__pad(value, width, right=false) %}
  {%- set s = value | string -%}
  {%- set fill = ' ' * ([width - (s | length), 0] | max) -%}
  {{ return(fill ~ s if right else s ~ fill) }}
{% endmacro %}

{% macro dupdiff__clip(value, width=40) %}
  {%- set s = 'NULL' if value is none else (value | string) -%}
  {{ return(s if s | length <= width else s[:width - 1] ~ '…') }}
{% endmacro %}
