{#- ---------------------------------------------------------------------------
    Entry point.

      dbt run-operation dupdiff --args '{table: my-project.sales.orders, keys: [order_id, line_id]}'
      dbt run-operation dupdiff --args '{model: fct_orders, keys: order_id, format: markdown, lang: fr}'
      dbt -q run-operation dupdiff --args '{source: erp.orders, keys: [id], format: json}'

    Arguments
      keys               column or list of columns that should be unique (required)
      model | source | table
                         what to analyse: a dbt model/seed/snapshot name, 'source_name.table',
                         or any table 'project.dataset.table'
      where              SQL filter applied first (use it on partitioned tables to cut cost)
      exclude            columns to ignore, globs allowed (e.g. ['_loaded_at', '_airbyte_*'])
                         added to var('dupdiff_exclude')
      columns            compare only these columns (globs allowed)
      examples           number of example keys shown (default 5, 0 = no second query)
      max_example_rows   rows shown per example (default 10)
      with_totals        also count total rows / distinct keys (default true)
      cast_all           compare every column as text (fallback for exotic types)
      format             text (default) | markdown | json
      lang               en (default) | fr   (or var('dupdiff_lang'))
      show_sql           print the generated SQL
      fail_on_duplicates exit with an error when duplicates exist (useful in CI)
--------------------------------------------------------------------------- -#}

{% macro dupdiff(keys=none, model=none, source=none, table=none, where=none, exclude=none, columns=none,
                 examples=5, max_example_rows=10, with_totals=true, cast_all=false,
                 format='text', lang=none, show_sql=false, fail_on_duplicates=false) %}
  {%- if not execute -%}{{ return('') }}{%- endif -%}
  {%- set lang = lang or var('dupdiff_lang', 'en') -%}
  {%- set report = dbt_dupdiff.dupdiff__analyze(keys=keys, model=model, source=source, table=table, where=where,
                                     exclude=exclude, columns=columns, examples=examples,
                                     max_example_rows=max_example_rows, with_totals=with_totals,
                                     cast_all=cast_all, show_sql=show_sql) -%}
  {%- if format == 'json' -%}
    {%- do print(tojson(report)) -%}
  {%- elif format in ('markdown', 'md') -%}
    {%- do print(dbt_dupdiff.dupdiff__render_markdown(report, lang)) -%}
  {%- else -%}
    {%- do print(dbt_dupdiff.dupdiff__render_text(report, lang)) -%}
  {%- endif -%}
  {%- if fail_on_duplicates and report.duplicate_keys > 0 -%}
    {{ exceptions.raise_compiler_error("dupdiff: " ~ report.duplicate_keys ~ " duplicated keys in " ~ report.relation) }}
  {%- endif -%}
{% endmacro %}
