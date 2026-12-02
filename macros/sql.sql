{#- ---------------------------------------------------------------------------
    Core SQL. Everything runs inside the warehouse; nothing is pulled locally
    except the per-pattern summary and a handful of example rows.

    dd_src    source rows (optionally filtered by `where`)
    dd_win    + dd__n = number of rows sharing the key (window, one scan)
    dd_dup    only rows whose key appears more than once
    dd_flags  one row per duplicated key, dd__f<i> = 1 if column i differs
              (more than one distinct value, or a mix of NULL / non-NULL)
    dd_keys   + dd__pattern = which columns differ, as a single string
--------------------------------------------------------------------------- -#}

{% macro dupdiff__flags_sql(relation, keys, compare, where=none, label='index', key_part=none) %}
{%- set kq = [] -%}
{%- for k in keys -%}{%- do kq.append(adapter.quote(k)) -%}{%- endfor -%}
{%- set key_list = kq | join(', ') -%}
with dd_src as (
    select * from {{ relation }}
    {%- if where %}
    where {{ where }}
    {%- endif %}
),
dd_win as (
    select dd_src.*, count(*) over (partition by {{ (key_part or kq) | join(', ') }}) as dd__n
    from dd_src
),
dd_dup as (
    select * from dd_win where dd__n > 1
),
dd_flags as (
    select
        {{ key_list }},
        count(*) as dd__rows
        {%- for c in compare %},
        case
            when count(distinct {{ c.expr }}) > 1
              or (count({{ c.expr }}) > 0 and count({{ c.expr }}) < count(*))
            then 1 else 0
        end as dd__f{{ loop.index0 }}
        {%- endfor %}
    from dd_dup
    group by {{ key_list }}
),
dd_keys as (
    select
        {{ key_list }},
        dd__rows,
        {%- if label == 'index' %}
        {#- 'p' prefix keeps the value non-empty and non-numeric; 'p' alone = perfect duplicate -#}
        concat('p'
            {%- for c in compare %}, case when dd__f{{ loop.index0 }} = 1 then '{{ loop.index0 }},' else '' end{% endfor -%}
        ) as dd__pattern
        {%- else %}
        rtrim(concat(''
            {%- for c in compare %}, case when dd__f{{ loop.index0 }} = 1 then '{{ c.name | replace("'", "") }}, ' else '' end{% endfor -%}
        ), ', ') as dd__pattern
        {%- endif %}
    from dd_flags
)
{%- endmacro %}


{#- Ranks duplicated keys inside each pattern, to pick one example per pattern. -#}
{% macro dupdiff__pattern_cte(keys, key_part=none) %}
{%- set kq = [] -%}
{%- for k in keys -%}{%- do kq.append(adapter.quote(k)) -%}{%- endfor -%}
{%- set key_list = kq | join(', ') -%}
dd_pat as (
    select
        {{ key_list }},
        dd__rows,
        dd__pattern,
        row_number() over (partition by dd__pattern order by dd__rows desc, {{ (key_part or kq) | join(', ') }}) as dd__rn,
        count(*) over (partition by dd__pattern) as dd__pkeys,
        sum(dd__rows) over (partition by dd__pattern) as dd__prows
    from dd_keys
)
{%- endmacro %}


{#- Query 1: one row per difference pattern (+ an optional totals row). -#}
{% macro dupdiff__patterns_sql(relation, keys, compare, where=none, with_totals=true, key_part=none) %}
{%- set kq = [] -%}
{%- for k in keys -%}{%- do kq.append(adapter.quote(k)) -%}{%- endfor -%}
{{ dbt_dupdiff.dupdiff__flags_sql(relation, keys, compare, where, 'index', key_part) }},
{{ dbt_dupdiff.dupdiff__pattern_cte(keys, key_part) }}
select
    'pattern' as dd__kind,
    dd__pattern,
    dd__pkeys,
    dd__prows,
    dd__rows as dd__ex_rows
    {%- for k in kq %},
    cast({{ k }} as {{ dbt.type_string() }}) as dd__k{{ loop.index0 }}
    {%- endfor %}
from dd_pat
where dd__rn = 1
{%- if with_totals %}
union all
select
    'totals',
    cast(null as {{ dbt.type_string() }}),
    count(*),
    sum(dd__n),
    cast(null as {{ dbt.type_bigint() }})
    {%- for k in kq %},
    cast(null as {{ dbt.type_string() }})
    {%- endfor %}
from (select count(*) as dd__n from dd_src group by {{ kq | join(', ') }}) as dd_t
{%- endif %}
{%- endmacro %}


{#- Query 2: the rows of one example key per pattern, only the needed columns. -#}
{% macro dupdiff__examples_sql(relation, keys, compare, where, patterns, needed, max_rows, key_part=none) %}
{%- set kq = [] -%}
{%- for k in keys -%}{%- do kq.append(adapter.quote(k)) -%}{%- endfor -%}
{{ dbt_dupdiff.dupdiff__flags_sql(relation, keys, compare, where, 'index', key_part) }},
{{ dbt_dupdiff.dupdiff__pattern_cte(keys, key_part) }},
dd_ex as (
    select {{ kq | join(', ') }}, dd__pattern
    from dd_pat
    where dd__rn = 1
      and dd__pattern in ({% for p in patterns %}'{{ p }}'{% if not loop.last %}, {% endif %}{% endfor %})
),
dd_ex_rows as (
    select
        dd_ex.dd__pattern
        {%- for i in needed %},
        cast({{ compare[i].expr }} as {{ dbt.type_string() }}) as dd__c{{ i }}
        {%- endfor %},
        row_number() over (partition by dd_ex.dd__pattern) as dd__r
    from dd_dup as d
    join dd_ex
      on {% for k in kq %}{% if not loop.first %} and {% endif %}d.{{ k }} is not distinct from dd_ex.{{ k }}{% endfor %}
)
select * from dd_ex_rows
where dd__r <= {{ max_rows | int }}
order by dd__pattern, dd__r
{%- endmacro %}
