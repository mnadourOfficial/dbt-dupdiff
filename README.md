# dbt_dupdiff

**Pourquoi ma clé n'est pas unique ?** `dbt_dupdiff` mesure en une commande : les doublons
sont-ils parfaits ou partiels, quelles colonnes diffèrent sur une même clé, à quelle fréquence,
avec des exemples côte à côte.

Fini le `select * where id = ...` puis la comparaison colonne par colonne à l'œil.

```
dupdiff · my-project.sales.dd_orders
clé: order_id, line_id
16 lignes · 9 clés distinctes · 4 colonnes comparées (1 exclues: _loaded_at)
────────────────────────────────────────────────────────────────────────
Clés en doublon: 6 (13 lignes, 7 lignes en trop)
  ├─ Doublons parfaits  2 clés (33.3%)  4 lignes
  └─ Doublons partiels  4 clés (66.7%)  9 lignes

Colonnes qui diffèrent (sur 4 clés en doublon partiel)
  updated_at  3   75.0%  ███████████████████
  status      1   25.0%  ███████
  amount      1   25.0%  ███████

Combinaisons de colonnes qui diffèrent
  #1  2 clés  (5 lignes)      updated_at
  #2  2 clés  (4 lignes)      ∅ (lignes identiques)
  #3  1 clés  (2 lignes)      amount
  #4  1 clés  (2 lignes)      status, updated_at

Exemples (seules les colonnes qui diffèrent)
  ▸ order_id=6, line_id=1   (3 lignes)
      updated_at │ 2026-01-01 10:00:00 │ 2026-01-02 10:00:00 │ 2026-01-03 10:00:00
  ▸ order_id=5, line_id=1   (2 lignes)
      amount │ NULL │ 50.0

```

## Le principe : dbt mesure, l'agent explique

| | dbt (`dbt_dupdiff`) | Agent (Claude Code + le Skill) |
|---|---|---|
| Rôle | **mesurer** : faits exacts, calculés dans BigQuery | **expliquer** : cause et correctif |
| Produit | clés en doublon, parfaits / partiels, colonnes qui diffèrent, combinaisons, exemples | lit le SQL du modèle, remonte la lignée jusqu'au modèle où les doublons apparaissent, propose la modification |
| Déterministe | oui, même résultat à chaque fois | non, c'est une analyse, présentée avec ses preuves |
| Sans IA | fonctionne seul (CI, terminal) | – |

dbt ne fait volontairement aucune interprétation : deviner une cause à partir du nom d'une
colonne serait trop fragile. L'agent, lui, voit le code du modèle et peut vérifier ses hypothèses.
Il ne reçoit qu'un résumé (statistiques et quelques valeurs d'exemple), jamais la table.

**Pour un dev, deux usages :**

1. **Le test** : remplacer `unique` par `dbt_dupdiff.dupdiff_unique` dans le YAML. En cas
   d'échec, `store_failures` garde la table des clés avec leurs colonnes divergentes.
2. **L'explication** : dire à Claude « le test dupdiff de fct_orders échoue, explique-moi ».
   Le Skill lance l'analyse, lit le modèle et propose le correctif.

`dbt run-operation dupdiff` reste disponible pour voir le rapport à la main (texte fr / en,
markdown pour un ticket, JSON).

Cible principale : **BigQuery**. Le SQL est portable (testé aussi sur DuckDB) ; la seule partie
spécifique à un moteur est isolée dans une macro `adapter.dispatch`, donc ajouter Snowflake,
Databricks ou Postgres revient à écrire une petite macro.

---

## Installation

Dans le `packages.yml` de votre projet dbt :

```yaml
packages:
  - git: "https://github.com/mnadourOfficial/dbt-dupdiff.git"
    revision: v0.2.0
  # ou, dans un monorepo :
  # - local: ../dbt-dupdiff
```

```bash
dbt deps
```

Optionnel, dans `dbt_project.yml` :

```yaml
vars:
  dupdiff_lang: fr                                  # langue du rapport (en par défaut)
  dupdiff_exclude: ['_loaded_at', '_airbyte_*', '_fivetran_*', '_dbt_*']   # colonnes techniques ignorées partout
```

## Utilisation : `run-operation`

```bash
# un modèle / seed / snapshot dbt
dbt run-operation dupdiff --args '{model: fct_orders, keys: [order_id, line_id]}'

# une source dbt
dbt run-operation dupdiff --args '{source: erp.orders, keys: order_id}'

# n'importe quelle table BigQuery, filtrée sur une partition (recommandé sur les grosses tables)
dbt run-operation dupdiff --args '{table: my-project.raw.orders, keys: [id], where: "_partitiondate >= \"2026-11-01\""}'

# markdown pour une PR / Jira / Slack, JSON pour un script ou un agent
dbt -q run-operation dupdiff --args '{model: fct_orders, keys: order_id, format: markdown}'
dbt -q run-operation dupdiff --args '{model: fct_orders, keys: order_id, format: json}' > dupdiff.json
```

`-q` n'affiche que le rapport, sans les logs dbt.

| Argument | Défaut | Rôle |
|---|---|---|
| `keys` | requis | colonne ou liste de colonnes censée être unique |
| `model` / `source` / `table` | un des trois | ce qu'on analyse (`table` = `project.dataset.table` ou `dataset.table`) |
| `where` | – | filtre SQL appliqué d'abord : **à utiliser sur la colonne de partition** |
| `exclude` | `var('dupdiff_exclude')` | colonnes ignorées, globs acceptés (`_airbyte_*`) |
| `columns` | toutes | ne comparer que ces colonnes (globs acceptés) |
| `examples` | `5` | nombre de clés d'exemple (`0` = pas de 2ᵉ requête) |
| `max_example_rows` | `10` | lignes affichées par exemple |
| `with_totals` | `true` | compter aussi le total de lignes et de clés distinctes |
| `cast_all` | `false` | tout comparer en texte (si un type pose problème) |
| `format` | `text` | `text`, `markdown`, `json` |
| `lang` | `en` | `en`, `fr` |
| `show_sql` | `false` | afficher le SQL généré |
| `fail_on_duplicates` | `false` | finir en erreur (code de sortie 1) s'il y a des doublons |

## Utilisation : test générique

Remplace `unique` / `dbt_utils.unique_combination_of_columns`. Quand il échoue, chaque ligne
en échec dit **pourquoi** :

```yaml
models:
  - name: fct_orders
    data_tests:
      - dbt_dupdiff.dupdiff_unique:
          keys: [order_id, line_id]
          exclude: ['_loaded_at']
          config:
            store_failures: true
            where: "order_date >= date_sub(current_date(), interval 7 day)"
    columns:
      - name: customer_id
        data_tests: [dbt_dupdiff.dupdiff_unique]     # forme colonne
```

Résultat stocké avec `store_failures` :

| order_id | line_id | n_rows | duplicate_type | differing_columns |
|---|---|---|---|---|
| 3 | 1 | 2 | partial | status, updated_at |
| 2 | 1 | 2 | perfect | |

## Pour les agents : le Skill

[`skill/dupdiff/SKILL.md`](skill/dupdiff/SKILL.md) apprend à Claude Code (ou à tout agent qui
lit les skills) à récupérer les faits en JSON auprès de dbt, sans les recalculer, puis à chercher la
cause dans le SQL du modèle et dans sa lignée (en relançant l'analyse sur chaque modèle amont pour
trouver celui où les doublons apparaissent), et à proposer le correctif SQL BigQuery.

```bash
# pour un repo dbt (partagé avec l'équipe via git), après `dbt deps`
mkdir -p .claude/skills && cp -r dbt_packages/dbt_dupdiff/skill/dupdiff .claude/skills/

# ou pour soi, tous projets confondus
mkdir -p ~/.claude/skills && cp -r skill/dupdiff ~/.claude/skills/
```

Ensuite il suffit de dire « mon test unique échoue sur fct_orders » ou « j'ai des doublons sur
order_id ».

## Comment ça marche

Tout le calcul se fait dans BigQuery. On ne ramène en local que le résumé et quelques lignes
d'exemple.

1. `count(*) over (partition by <keys>)` ne garde que les lignes dont la clé apparaît plusieurs fois.
2. Pour chaque clé en doublon et chaque colonne, une colonne diffère si
   `count(distinct col) > 1` **ou** si elle mélange NULL et non-NULL (`count(distinct)` ignore les NULL).
3. Les colonnes qui diffèrent forment une « combinaison ». On compte les clés par combinaison :
   c'est ce qui donne les colonnes responsables, les doublons parfaits (combinaison vide) et une
   clé d'exemple par combinaison.
4. Une 2ᵉ requête va chercher les lignes de ces clés d'exemple, uniquement pour les colonnes qui diffèrent.

Sur BigQuery, les colonnes `STRUCT`, `ARRAY`, `JSON` et `RANGE` sont comparées via
`to_json_string()`, et `GEOGRAPHY` via `st_astext()`. Une clé `FLOAT64` (refusée par BigQuery
dans un `PARTITION BY`) passe aussi par `to_json_string()` dans les fenêtres.

### Coût BigQuery

Chaque analyse lance **2 requêtes** (1 si `examples: 0`) qui lisent les colonnes comparées de la
table, plus un `group by` sur la clé si `with_totals: true`. Pour une grosse table :
- filtrez avec `where` sur la colonne de partition ;
- limitez les colonnes avec `columns` ou `exclude` ;
- `show_sql: true` vous donne le SQL à passer en dry-run dans la console.

## Développement

Les tests d'intégration (`integration_tests/`) tournent en local sur DuckDB et sur un dataset
BigQuery de bac à sable :

```bash
cd integration_tests
pip install dbt-duckdb            # ou dbt-bigquery
export DBT_PROFILES_DIR=.
dbt deps && dbt seed && dbt test && dbt run-operation run_dupdiff_checks

# BigQuery (le dataset est créé par dbt, en EU par défaut)
gcloud auth application-default login
export DUPDIFF_BQ_PROJECT=mon-projet-sandbox DUPDIFF_BQ_DATASET=dupdiff_tests
dbt build --target bigquery
dbt run-operation run_dupdiff_checks --target bigquery
dbt run-operation run_dupdiff_bigquery_checks --target bigquery
```

Jeux de test :

| Objet | Contenu |
|---|---|
| `dd_orders` (seed, tous moteurs) | 16 lignes : doublons parfaits, partiels, NULL vs valeur, clé NULL, colonne technique |
| `dd_orders_nested` (BigQuery) | les mêmes lignes avec des colonnes `STRUCT`, `ARRAY`, `JSON`, `GEOGRAPHY` |
| `dd_big` (BigQuery) | 1 003 100 lignes partitionnées par jour : 2 000 doubles chargements, 1 000 versions non filtrées, 100 conflits de montant |

`run_dupdiff_checks` (tous moteurs) et `run_dupdiff_bigquery_checks` vérifient les chiffres attendus
(doublons parfaits et partiels, NULL vs valeur, clé NULL, clé FLOAT64, types imbriqués, exclude, where
sur partition, totaux, exemples, rendus) et finissent par `ALL CHECKS PASSED`.

Validé sur dbt-core 1.10 avec dbt-bigquery 1.10 et dbt-duckdb 1.10.

Structure :

```
macros/
  dupdiff.sql            point d'entrée run-operation
  analyze.sql            analyse → dict de faits (réutilisable dans vos macros)
  sql.sql                génération SQL
  helpers.sql            résolution relation / colonnes, dispatch par adapter
  render.sql             rendus texte / markdown, libellés fr / en
  tests/dupdiff_unique.sql
skill/dupdiff/SKILL.md   skill pour agents
integration_tests/       projet dbt de test (DuckDB + BigQuery)
```

### Ajouter un moteur

Seule `dupdiff_comparable` (comment rendre une colonne comparable dans un `count(distinct)`)
dépend du moteur. Pour Snowflake par exemple, ajoutez une macro `snowflake__dupdiff_comparable`
(dans le package ou dans votre projet, via `dispatch`) et une cible dans
`integration_tests/profiles.yml`.

## Feuille de route

- Rapport HTML (barres, exemples) généré depuis la sortie JSON.
- Tolérance numérique (`0.1 + 0.2` vs `0.3`) et option « ignorer la casse / les espaces ».
- Adapters Snowflake / Databricks / Postgres testés en CI.

## Licence

MIT
