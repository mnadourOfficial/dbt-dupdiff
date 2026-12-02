---
name: dupdiff
description: Diagnose duplicate rows in a BigQuery / dbt table - tells whether duplicates on a key are perfect (identical rows) or partial, which columns differ and how often, shows example rows side by side, then proposes the dedup fix. Use when a dbt `unique` / `unique_combination_of_columns` test fails, a table or model has duplicates, a primary key / grain is not unique, row counts explode after a join, or the user mentions doublons, duplicates, clé non unique, dédoublonnage.
---

# dupdiff: explain duplicates on a key

The `dbt_dupdiff` dbt package does the analysis inside BigQuery and returns a compact report.
Your job is to run it, read it, and turn it into a diagnosis and a fix. Do not query the raw
duplicate rows yourself with `select *`: the package already does it, and cheaper.

## 1. Check the setup

- You must be inside a dbt project (`dbt_project.yml`). The package must be listed in
  `packages.yml` (`dbt_dupdiff`) and installed (`dbt_packages/dbt_dupdiff/`). If it is listed but
  not installed, run `dbt deps`. If it is not listed, tell the user and offer to add it (see
  the README of the package). Only if they decline, use the fallback SQL in section 6.
- Use the target the user works with (`--target`). If you can't tell, use the default target.

## 2. Gather the inputs

| Input | How to get it |
|---|---|
| What to analyse | a dbt model/seed/snapshot name → `model`, a source → `source: 'src.table'`, any table → `table: 'project.dataset.table'` |
| Key | from the failing test, the model's `unique_key`, the schema.yml, or ask the user |
| Filter | **On big or partitioned tables, always pass a `where` on the partition column** (e.g. last 7 days) to limit the bytes scanned. Ask the user if no obvious window exists |

## 3. Run it

Machine-readable (for you):

```bash
dbt -q run-operation dupdiff --args '{model: fct_orders, keys: [order_id, line_id], where: "order_date >= date_sub(current_date(), interval 7 day)", format: json}'
```

Human-readable (paste for the user, or when they want to see it):

```bash
dbt -q run-operation dupdiff --args '{model: fct_orders, keys: [order_id, line_id], lang: fr}'
```

Useful args: `exclude: ['_loaded_at', '_airbyte_*']` (globs), `columns: [...]` (compare only those),
`examples: 5`, `max_example_rows: 10`, `with_totals: false` (skips one scan), `cast_all: true`
(if BigQuery rejects a column type), `show_sql: true`, `format: markdown` (for a PR / ticket).

If the YAML in `--args` gets complicated, put strings containing colons or quotes in double quotes.

## 4. Read the JSON

- `duplicate_keys`, `duplicate_rows`, `excess_rows`: size of the problem.
- `perfect_keys` / `partial_keys`: identical rows vs rows that differ.
- `columns`: for each differing column, on how many partially duplicated keys it differs (`pct_of_partial`).
- `patterns`: combinations of differing columns (empty `columns` = perfect duplicates), each with
  one `example` (`key`, and `values` = the differing values, one entry per row).
- `suggestions`: heuristic codes (`perfect`, `version`, `grain`, `business`, `null_key`).

Diagnose with this:

| Signal | Likely cause | Typical fix (BigQuery) |
|---|---|---|
| Mostly perfect duplicates | double load, append re-run, fan-out join, missing DISTINCT | fix the load / join; else `select distinct` or `qualify row_number() over (partition by <keys>) = 1` |
| One timestamp / version column differs on ~100% | history or CDC rows not filtered | `qualify row_number() over (partition by <keys> order by <col> desc) = 1`, or a snapshot / incremental `unique_key` |
| Only technical columns differ (`_loaded_at`, `_file`, `_airbyte_*`, batch ids) | same record loaded twice | rerun with `exclude` to confirm, then dedup on the business columns |
| Business columns differ (status, amount, ...) | conflicting sources or late updates | agree on a rule with the user: source priority, most recent, first non-null |
| Many columns differ per key | the key is not the real grain, or a join multiplies rows | look for the missing key column (rerun with a wider key) or the join that fans out |
| NULL in the key | NULL keys grouped together | filter / fix NULL keys upstream |

If technical columns hide the picture, rerun with `exclude` before concluding.

## 5. Answer the user

1. One-line verdict: X duplicated keys, Y% perfect, which columns drive the partial ones.
2. A small table of the top differing columns / patterns, and one example side by side.
3. The probable cause and a concrete fix: the exact SQL change in the model, written for BigQuery.
   Edit the model only if the user asks you to.
4. Suggest guarding against regressions with the generic test, in the model's YAML:

```yaml
data_tests:
  - dbt_dupdiff.dupdiff_unique:
      keys: [order_id, line_id]
      config:
        store_failures: true
```

## 6. Fallback without the package (BigQuery)

Get the columns, then generate one flag per column:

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
    -- repeat for every non-key column; use to_json_string(col) for STRUCT / ARRAY / JSON
    if(count(distinct to_json_string(status)) > 1, 1, 0) as d_status,
    if(count(distinct to_json_string(amount)) > 1, 1, 0) as d_amount
  from dup group by order_id, line_id
)
select count(*) as duplicate_keys,
       countif(d_status + d_amount = 0) as perfect_keys,
       sum(d_status) as status, sum(d_amount) as amount
from flags;
```

`to_json_string(NULL)` returns `'null'`, so a NULL vs value difference is counted too.
