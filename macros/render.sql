{#- ---------------------------------------------------------------------------
    Rendering: text (terminal), markdown (PR / Jira / Slack), labels in en / fr.
--------------------------------------------------------------------------- -#}

{% macro dupdiff__labels(lang='en') %}
  {%- set fr = {
    'key': 'clé', 'where': 'filtre', 'rows': 'lignes', 'keys': 'clés', 'distinct_keys': 'clés distinctes',
    'compared': 'colonnes comparées', 'excluded': 'exclues',
    'dup_keys': 'Clés en doublon', 'extra_rows': 'lignes en trop',
    'perfect': 'Doublons parfaits', 'partial': 'Doublons partiels',
    'no_dups': 'Aucun doublon : la clé est unique.',
    'columns_title': 'Colonnes qui diffèrent (sur {n} clés en doublon partiel)',
    'patterns_title': 'Combinaisons de colonnes qui diffèrent',
    'perfect_label': '(lignes identiques)',
    'examples_title': 'Exemples (seules les colonnes qui diffèrent)',
    'shown': '{shown} lignes affichées sur {total}',
    'suggestions_title': 'Pistes',
    'column': 'colonne', 'pattern': 'combinaison',
    's_perfect': "{n} clés sont des doublons parfaits (lignes 100 % identiques) : double chargement, jointure qui multiplie les lignes ou DISTINCT manquant. Correctif : `select distinct` ou `qualify row_number() over (partition by {keys}) = 1`.",
    's_version': "`{col}` diffère sur {pct} % des doublons partiels : ça ressemble à de l'historisation / du versioning ou à une date de chargement. Garder la version la plus récente : `qualify row_number() over (partition by {keys} order by {col} desc) = 1`, ou l'exclure (exclude: ['{col}']) pour voir les vraies différences métier.",
    's_grain': "{n} clés diffèrent sur plus de la moitié des colonnes : la clé n'est probablement pas le vrai grain de la table (entités différentes avec la même clé, ou jointure qui multiplie les lignes). Vérifier le grain et les conditions de jointure.",
    's_business': "Conflit de valeurs métier sur {cols} : définir une règle de résolution (source prioritaire, enregistrement le plus récent, première valeur non nulle avec `max` / `any_value` / `coalesce`).",
    's_null_key': "Au moins une clé en doublon contient NULL ({cols}) : les lignes à clé NULL sont regroupées entre elles. Filtrer ou corriger les clés NULL en amont."
  } -%}
  {%- set en = {
    'key': 'key', 'where': 'where', 'rows': 'rows', 'keys': 'keys', 'distinct_keys': 'distinct keys',
    'compared': 'columns compared', 'excluded': 'excluded',
    'dup_keys': 'Duplicated keys', 'extra_rows': 'extra rows',
    'perfect': 'Perfect duplicates', 'partial': 'Partial duplicates',
    'no_dups': 'No duplicates: the key is unique.',
    'columns_title': 'Columns that differ (over {n} partially duplicated keys)',
    'patterns_title': 'Combinations of differing columns',
    'perfect_label': '(identical rows)',
    'examples_title': 'Examples (differing columns only)',
    'shown': 'showing {shown} of {total} rows',
    'suggestions_title': 'Suggestions',
    'column': 'column', 'pattern': 'pattern',
    's_perfect': "{n} keys are perfect duplicates (100% identical rows): double load, fan-out join or missing DISTINCT. Fix: `select distinct` or `qualify row_number() over (partition by {keys}) = 1`.",
    's_version': "`{col}` differs on {pct}% of partial duplicates: looks like history / versioning or a load timestamp. Keep the latest version: `qualify row_number() over (partition by {keys} order by {col} desc) = 1`, or exclude it (exclude: ['{col}']) to reveal the business differences.",
    's_grain': "{n} keys differ on more than half of the columns: the key is probably not the real grain of the table (different entities sharing a key, or a fan-out join). Check the grain and the join conditions.",
    's_business': "Business values conflict on {cols}: define a resolution rule (source priority, most recent record, first non-null value with `max` / `any_value` / `coalesce`).",
    's_null_key': "At least one duplicated key contains NULL ({cols}): rows with NULL keys are grouped together. Filter or fix NULL keys upstream."
  } -%}
  {{ return(fr if lang == 'fr' else en) }}
{% endmacro %}


{% macro dupdiff__suggestion_text(s, t, lang='en') %}
  {%- set params = {} -%}
  {%- for k, v in s.params.items() -%}
    {%- do params.update({k: dbt_dupdiff.dupdiff__n(v, lang) if (v is number and v is integer) else v}) -%}
  {%- endfor -%}
  {{ return(t['s_' ~ s.code].format(**params)) }}
{% endmacro %}


{% macro dupdiff__key_text(key) %}
  {%- set parts = [] -%}
  {%- for k, v in key.items() -%}{%- do parts.append(k ~ '=' ~ ('NULL' if v is none else v)) -%}{%- endfor -%}
  {{ return(parts | join(', ')) }}
{% endmacro %}


{% macro dupdiff__render_text(r, lang='en') %}
  {%- set t = dbt_dupdiff.dupdiff__labels(lang) -%}
  {%- set L = [] -%}
  {%- do L.append('') -%}
  {%- do L.append('dupdiff · ' ~ r.relation) -%}
  {%- set head = t.key ~ ': ' ~ (r['keys'] | join(', ')) -%}
  {%- if r.where -%}{%- set head = head ~ '   ' ~ t.where ~ ': ' ~ r.where -%}{%- endif -%}
  {%- do L.append(head) -%}
  {%- set info = [] -%}
  {%- if r.total_rows is not none -%}
    {%- do info.append(dbt_dupdiff.dupdiff__n(r.total_rows, lang) ~ ' ' ~ t.rows) -%}
    {%- do info.append(dbt_dupdiff.dupdiff__n(r.total_keys, lang) ~ ' ' ~ t.distinct_keys) -%}
  {%- endif -%}
  {%- set comp = r.compared_columns ~ ' ' ~ t.compared -%}
  {%- if r.excluded_columns -%}{%- set comp = comp ~ ' (' ~ (r.excluded_columns | length) ~ ' ' ~ t.excluded ~ ': ' ~ (r.excluded_columns | join(', ')) ~ ')' -%}{%- endif -%}
  {%- do info.append(comp) -%}
  {%- do L.append(info | join(' · ')) -%}
  {%- do L.append('─' * 72) -%}

  {%- if r.duplicate_keys == 0 -%}
    {%- do L.append('✔ ' ~ t.no_dups) -%}
    {{ return(L | join('\n')) }}
  {%- endif -%}

  {%- do L.append(t.dup_keys ~ ': ' ~ dbt_dupdiff.dupdiff__n(r.duplicate_keys, lang) ~ ' (' ~ dbt_dupdiff.dupdiff__n(r.duplicate_rows, lang) ~ ' ' ~ t.rows ~ ', ' ~ dbt_dupdiff.dupdiff__n(r.excess_rows, lang) ~ ' ' ~ t.extra_rows ~ ')') -%}
  {%- set w = [t.perfect | length, t.partial | length] | max -%}
  {%- set nw = [dbt_dupdiff.dupdiff__n(r.perfect_keys, lang) | length, dbt_dupdiff.dupdiff__n(r.partial_keys, lang) | length] | max -%}
  {%- do L.append('  ├─ ' ~ dbt_dupdiff.dupdiff__pad(t.perfect, w) ~ '  ' ~ dbt_dupdiff.dupdiff__pad(dbt_dupdiff.dupdiff__n(r.perfect_keys, lang), nw, true) ~ ' ' ~ t['keys'] ~ ' (' ~ dbt_dupdiff.dupdiff__pct(r.perfect_keys, r.duplicate_keys) ~ '%)  ' ~ dbt_dupdiff.dupdiff__n(r.perfect_rows, lang) ~ ' ' ~ t.rows) -%}
  {%- do L.append('  └─ ' ~ dbt_dupdiff.dupdiff__pad(t.partial, w) ~ '  ' ~ dbt_dupdiff.dupdiff__pad(dbt_dupdiff.dupdiff__n(r.partial_keys, lang), nw, true) ~ ' ' ~ t['keys'] ~ ' (' ~ dbt_dupdiff.dupdiff__pct(r.partial_keys, r.duplicate_keys) ~ '%)  ' ~ dbt_dupdiff.dupdiff__n(r.partial_rows, lang) ~ ' ' ~ t.rows) -%}

  {%- if r.columns | length > 0 -%}
    {%- do L.append('') -%}
    {%- do L.append(t.columns_title.format(n=dbt_dupdiff.dupdiff__n(r.partial_keys, lang))) -%}
    {%- set cw = r.columns | map(attribute='name') | map('length') | max -%}
    {%- set kw = dbt_dupdiff.dupdiff__n(r.columns[0]['keys'], lang) | length -%}
    {%- for c in r.columns -%}
      {%- do L.append('  ' ~ dbt_dupdiff.dupdiff__pad(c.name, cw) ~ '  ' ~ dbt_dupdiff.dupdiff__pad(dbt_dupdiff.dupdiff__n(c['keys'], lang), kw, true) ~ '  ' ~ dbt_dupdiff.dupdiff__pad(c.pct_of_partial ~ '%', 6, true) ~ '  ' ~ ('█' * ((c.pct_of_partial / 4) | round(0, 'ceil') | int))) -%}
    {%- endfor -%}
  {%- endif -%}

  {%- do L.append('') -%}
  {%- do L.append(t.patterns_title) -%}
  {%- set pw = dbt_dupdiff.dupdiff__n(r.patterns | map(attribute='keys') | max, lang) | length -%}
  {%- for p in r.patterns[:15] -%}
    {%- set label = (p.columns | join(', ')) if p.columns else '∅ ' ~ t.perfect_label -%}
    {%- do L.append('  #' ~ dbt_dupdiff.dupdiff__pad(loop.index, 3) ~ dbt_dupdiff.dupdiff__pad(dbt_dupdiff.dupdiff__n(p['keys'], lang), pw, true) ~ ' ' ~ t['keys'] ~ '  ' ~ dbt_dupdiff.dupdiff__pad('(' ~ dbt_dupdiff.dupdiff__n(p['rows'], lang) ~ ' ' ~ t.rows ~ ')', 16) ~ label) -%}
  {%- endfor -%}
  {%- if r.patterns | length > 15 -%}{%- do L.append('  … +' ~ (r.patterns | length - 15)) -%}{%- endif -%}

  {%- set exs = r.patterns | selectattr('type', 'equalto', 'partial') | selectattr('example.rows_shown') | list -%}
  {%- if exs | length > 0 -%}
    {%- do L.append('') -%}
    {%- do L.append(t.examples_title) -%}
    {%- for p in exs -%}
      {%- set e = p.example -%}
      {%- set note = '' if e.rows_shown >= e['rows'] else '  [' ~ t.shown.format(shown=e.rows_shown, total=e['rows']) ~ ']' -%}
      {%- do L.append('  ▸ ' ~ dbt_dupdiff.dupdiff__key_text(e.key) ~ '   (' ~ e['rows'] ~ ' ' ~ t.rows ~ ')' ~ note) -%}
      {%- set cw = p.columns | map('length') | max -%}
      {%- for col in p.columns -%}
        {%- set cells = [] -%}
        {%- for v in e['values'][col] -%}{%- do cells.append(dbt_dupdiff.dupdiff__clip(v, 32)) -%}{%- endfor -%}
        {%- do L.append('      ' ~ dbt_dupdiff.dupdiff__pad(col, cw) ~ ' │ ' ~ (cells | join(' │ '))) -%}
      {%- endfor -%}
    {%- endfor -%}
  {%- endif -%}

  {%- if r.suggestions | length > 0 -%}
    {%- do L.append('') -%}
    {%- do L.append(t.suggestions_title) -%}
    {%- for s in r.suggestions -%}
      {%- do L.append('  • ' ~ dbt_dupdiff.dupdiff__suggestion_text(s, t, lang)) -%}
    {%- endfor -%}
  {%- endif -%}
  {%- do L.append('') -%}
  {{ return(L | join('\n')) }}
{% endmacro %}


{% macro dupdiff__md_cell(v) %}
  {{ return(dbt_dupdiff.dupdiff__clip(v, 60) | replace('|', '\\|') | replace('\n', ' ')) }}
{% endmacro %}


{% macro dupdiff__render_markdown(r, lang='en') %}
  {%- set t = dbt_dupdiff.dupdiff__labels(lang) -%}
  {%- set L = [] -%}
  {%- do L.append('### dupdiff · `' ~ r.relation ~ '`') -%}
  {%- do L.append('') -%}
  {%- set head = '**' ~ t.key ~ '**: `' ~ (r['keys'] | join(', ')) ~ '`' -%}
  {%- if r.where -%}{%- set head = head ~ ' · **' ~ t.where ~ '**: `' ~ r.where ~ '`' -%}{%- endif -%}
  {%- if r.total_rows is not none -%}{%- set head = head ~ ' · ' ~ dbt_dupdiff.dupdiff__n(r.total_rows, lang) ~ ' ' ~ t.rows ~ ' · ' ~ dbt_dupdiff.dupdiff__n(r.total_keys, lang) ~ ' ' ~ t.distinct_keys -%}{%- endif -%}
  {%- set head = head ~ ' · ' ~ r.compared_columns ~ ' ' ~ t.compared -%}
  {%- if r.excluded_columns -%}{%- set head = head ~ ' (' ~ t.excluded ~ ': `' ~ (r.excluded_columns | join('`, `')) ~ '`)' -%}{%- endif -%}
  {%- do L.append(head) -%}
  {%- do L.append('') -%}
  {%- if r.duplicate_keys == 0 -%}
    {%- do L.append('✅ ' ~ t.no_dups) -%}
    {{ return(L | join('\n')) }}
  {%- endif -%}

  {%- do L.append('| | ' ~ t['keys'] ~ ' | % | ' ~ t.rows ~ ' |') -%}
  {%- do L.append('|---|---:|---:|---:|') -%}
  {%- do L.append('| **' ~ t.dup_keys ~ '** | **' ~ dbt_dupdiff.dupdiff__n(r.duplicate_keys, lang) ~ '** | 100 | ' ~ dbt_dupdiff.dupdiff__n(r.duplicate_rows, lang) ~ ' |') -%}
  {%- do L.append('| ' ~ t.perfect ~ ' | ' ~ dbt_dupdiff.dupdiff__n(r.perfect_keys, lang) ~ ' | ' ~ dbt_dupdiff.dupdiff__pct(r.perfect_keys, r.duplicate_keys) ~ ' | ' ~ dbt_dupdiff.dupdiff__n(r.perfect_rows, lang) ~ ' |') -%}
  {%- do L.append('| ' ~ t.partial ~ ' | ' ~ dbt_dupdiff.dupdiff__n(r.partial_keys, lang) ~ ' | ' ~ dbt_dupdiff.dupdiff__pct(r.partial_keys, r.duplicate_keys) ~ ' | ' ~ dbt_dupdiff.dupdiff__n(r.partial_rows, lang) ~ ' |') -%}

  {%- if r.columns | length > 0 -%}
    {%- do L.append('') -%}
    {%- do L.append('**' ~ t.columns_title.format(n=dbt_dupdiff.dupdiff__n(r.partial_keys, lang)) ~ '**') -%}
    {%- do L.append('') -%}
    {%- do L.append('| ' ~ t.column ~ ' | ' ~ t['keys'] ~ ' | % |') -%}
    {%- do L.append('|---|---:|---:|') -%}
    {%- for c in r.columns -%}
      {%- do L.append('| `' ~ c.name ~ '` | ' ~ dbt_dupdiff.dupdiff__n(c['keys'], lang) ~ ' | ' ~ c.pct_of_partial ~ ' |') -%}
    {%- endfor -%}
  {%- endif -%}

  {%- do L.append('') -%}
  {%- do L.append('**' ~ t.patterns_title ~ '**') -%}
  {%- do L.append('') -%}
  {%- do L.append('| # | ' ~ t.pattern ~ ' | ' ~ t['keys'] ~ ' | ' ~ t.rows ~ ' |') -%}
  {%- do L.append('|---|---|---:|---:|') -%}
  {%- for p in r.patterns[:15] -%}
    {%- set label = ('`' ~ (p.columns | join('`, `')) ~ '`') if p.columns else '∅ ' ~ t.perfect_label -%}
    {%- do L.append('| ' ~ loop.index ~ ' | ' ~ label ~ ' | ' ~ dbt_dupdiff.dupdiff__n(p['keys'], lang) ~ ' | ' ~ dbt_dupdiff.dupdiff__n(p['rows'], lang) ~ ' |') -%}
  {%- endfor -%}

  {%- set exs = r.patterns | selectattr('type', 'equalto', 'partial') | selectattr('example.rows_shown') | list -%}
  {%- if exs | length > 0 -%}
    {%- do L.append('') -%}
    {%- do L.append('**' ~ t.examples_title ~ '**') -%}
    {%- for p in exs -%}
      {%- set e = p.example -%}
      {%- do L.append('') -%}
      {%- do L.append('`' ~ dbt_dupdiff.dupdiff__key_text(e.key) ~ '` (' ~ e['rows'] ~ ' ' ~ t.rows ~ ')') -%}
      {%- do L.append('') -%}
      {%- set hdr = ['| ' ~ t.column] -%}
      {%- for i in range(e.rows_shown) -%}{%- do hdr.append(' #' ~ (i + 1)) -%}{%- endfor -%}
      {%- do L.append(hdr | join(' |') ~ ' |') -%}
      {%- do L.append('|---' ~ ('|---' * e.rows_shown) ~ '|') -%}
      {%- for col in p.columns -%}
        {%- set cells = [] -%}
        {%- for v in e['values'][col] -%}{%- do cells.append(dbt_dupdiff.dupdiff__md_cell(v)) -%}{%- endfor -%}
        {%- do L.append('| `' ~ col ~ '` | ' ~ (cells | join(' | ')) ~ ' |') -%}
      {%- endfor -%}
    {%- endfor -%}
  {%- endif -%}

  {%- if r.suggestions | length > 0 -%}
    {%- do L.append('') -%}
    {%- do L.append('**' ~ t.suggestions_title ~ '**') -%}
    {%- do L.append('') -%}
    {%- for s in r.suggestions -%}{%- do L.append('- ' ~ dbt_dupdiff.dupdiff__suggestion_text(s, t, lang)) -%}{%- endfor -%}
  {%- endif -%}
  {{ return(L | join('\n')) }}
{% endmacro %}
