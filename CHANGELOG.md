# Changelog

## 0.2.0

- **Breaking**: the report no longer contains `suggestions`. dbt now only measures (counts,
  differing columns, patterns, example values); interpreting causes and fixes is the agent's job
  (see `skill/dupdiff/SKILL.md`). Name-based guesses ("this column looks technical") were too fragile.
- `columns[]` in the JSON report now include `data_type`.
- Skill rewritten: starts from a failing test, reads the model SQL, walks the lineage with dupdiff
  to find where duplicates first appear, and separates facts (from dbt) from hypotheses.

## 0.1.0

- First release: `dupdiff` run-operation (text fr/en, markdown, json), `dupdiff_unique` generic
  test, BigQuery support (STRUCT / ARRAY / JSON / GEOGRAPHY columns, FLOAT64 keys).
