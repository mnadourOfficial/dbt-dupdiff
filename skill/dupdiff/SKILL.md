---
name: dupdiff
description: Explain duplicate rows in a dbt / BigQuery model and propose the fix. dbt (package dbt_dupdiff) measures the facts - perfect vs partial duplicates, which columns differ, example values - and you find the cause in the model's SQL and lineage. Use when a dbt `dupdiff_unique`, `unique` or `unique_combination_of_columns` test fails, a model or table has duplicates, a key / grain is not unique, row counts explode after a join, or the user mentions doublons, duplicates, clé non unique, dédoublonnage.
---

# dupdiff: explain duplicates on a key

The work is split in two, and you must keep it that way:

- **dbt measures.** The `dbt_dupdiff` package computes, inside the warehouse, which keys are
  duplicated, whether the rows are identical, which columns differ and how often, with a few
  example values. These numbers are exact. Never recompute them, never invent others.
- **You explain.** dbt gives no causes and no fixes. Your job is to find *why* in the model's
  SQL and lineage, prove it, and propose the change.

Do not `select *` the duplicated rows yourself: dbt already returns what you need, cheaper,
and without pulling the table into the conversation.

## 1. Setup

- You need a dbt project (`dbt_project.yml`) with `dbt_dupdiff` in `packages.yml` and installed
  in `dbt_packages/`. Listed but not installed → `dbt deps`. Not listed → tell the user, offer to
  add it; only if they decline, use the fallback SQL at the end.
- Use the user's target (`--target`); if unknown, the default one.

## 2. Find the model and the key

In this order:
1. A failing test in the user's message or in `target/run_results.json`: the test's YAML gives
   the model and `keys` (or `column_name`).
2. The model's `unique_key` config, or its YAML tests.
3. Ask the user.

If the table is large or partitioned, pick a `where` on the partition column (e.g. last 7 days)
and say so. Ask if there is no obvious window.

## 3. Get the facts from dbt

```bash
dbt -q run-operation dupdiff --args '{model: fct_orders, keys: [order_id, line_id], where: "order_date >= date_sub(current_date(), interval 7 day)", format: json}'
```

Client libraries may print warnings on stderr: keep stdout only (`2>/dev/null`) to get clean
JSON, and if the command fails, rerun it without the redirect to read the error.

`model` can be replaced by `source: 'src.table'` or `table: 'project.dataset.table'`.
Other args: `exclude: [...]` (globs), `columns: [...]`, `examples` (default 5),
`max_example_rows` (default 10), `with_totals: false`, `cast_all: true` (if a type is rejected).

The JSON contains:
- `duplicate_keys`, `duplicate_rows`, `excess_rows`, `total_rows`, `total_keys`
- `perfect_keys` / `partial_keys` (identical rows vs rows that differ)
- `columns`: each differing column with `data_type`, number of partial keys where it differs, `pct_of_partial`
- `patterns`: combinations of differing columns (`columns: []` = perfect duplicates), each with an
  `example` (`key`, `rows`, `values`: the differing values, one entry per row)

If the user wants to see the raw report, run the same command without `format: json`
(add `lang: fr` for French).

## 4. Find the cause

Read the model's SQL (`models/**/<model>.sql`) and, if it uses Jinja heavily, the compiled
version in `target/compiled/`. Then look for the mechanism that matches the facts.

**Locate where the duplicates appear.** For each upstream `ref()` / `source()` of the model,
run dupdiff on it with the same key (when the key exists there). The first model in the
lineage that has duplicates is where the fix belongs. Say which ones you checked.

Use these as hypotheses to verify, never as conclusions:

| Facts from dbt | Hypotheses | How to confirm |
|---|---|---|
| Mostly perfect duplicates | double load or re-run of an append, `union all` of overlapping sources, fan-out join, missing `distinct` | upstream dupdiff; look for `union all`, joins on non-unique keys, incremental without `unique_key` |
| A timestamp / version column differs on nearly all partial keys | history or CDC rows not filtered, snapshot read without `dbt_valid_to is null`, incremental appends new versions | check the source type (snapshot, CDC, SCD2) and the filters |
| Only load / technical columns differ (`_loaded_at`, `_file`, `_airbyte_*`, `_fivetran_*`, batch ids) | the same record loaded twice | rerun with `exclude` on those columns: if the rows become perfect duplicates, it is confirmed |
| Business columns differ (status, amount…) | two sources disagree, late updates, join to a dimension with several rows per key | inspect the example values and which join brings those columns |
| Many columns differ per key | the key is not the real grain (a key column is missing), or a join multiplies rows | rerun with a wider key; check join cardinalities |
| A key value is NULL | NULL keys grouped together | check where the key is computed |

When a check needs a query, keep it small and targeted (counts, `group by` on the key, the
partition filter). Do not scan full tables without telling the user the cost.

## 5. Answer

1. **Facts** (from dbt, with its numbers): X duplicated keys, Y% perfect, the columns that drive
   the partial ones, one example side by side.
2. **Cause**: what you found, with evidence (file and line, the upstream model where duplicates
   start, the check that confirmed it). If unconfirmed, say it is a hypothesis and what would
   confirm it.
3. **Fix**: the exact change in the model, in BigQuery SQL, e.g.
   `qualify row_number() over (partition by order_id order by updated_at desc) = 1`, a join
   condition, a missing filter, an incremental `unique_key`. Fix at the source of the duplicates
   rather than hiding them downstream. Edit files only if the user asks.
4. **Guard**: if the model has no uniqueness test, suggest:

```yaml
data_tests:
  - dbt_dupdiff.dupdiff_unique:
      keys: [order_id, line_id]
      config:
        store_failures: true
```

Keep example values short in your answer: show only what supports the diagnosis.

## Fallback without the package (BigQuery)

```sql
select column_name from `project.dataset.INFORMATION_SCHEMA.COLUMNS`
where table_name = 'my_table' order by ordinal_position;
```

```sql
with dup as (
  select * from `project.dataset.my_table`
  where true  -- add a partition filter here
  qualify count(*) over (partition by order_id, line_id) > 1
),
flags as (
  select order_id, line_id, count(*) as n_rows,
    -- one line per non-key column
    if(count(distinct to_json_string(status)) > 1, 1, 0) as d_status,
    if(count(distinct to_json_string(amount)) > 1, 1, 0) as d_amount
  from dup group by order_id, line_id
)
select count(*) as duplicate_keys,
       countif(d_status + d_amount = 0) as perfect_keys,
       sum(d_status) as status, sum(d_amount) as amount
from flags;
```

`to_json_string(NULL)` returns `'null'`, so a NULL vs value difference is counted too. If the
key contains a FLOAT64 column, partition by `to_json_string(<col>)` instead.
