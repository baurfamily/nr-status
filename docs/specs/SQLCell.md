# SQL (DuckDB) Cell — Spec (DRAFT, awaiting review)

## Goal
A new cell kind that runs DuckDB SQL against local files and against other cells' results, with the
same configuration, variable, binding, and charting behaviour as existing cells.

## Decisions (from discussion)
- Package: `duckdb/duckdb-swift`, added as an SPM dependency of the app target only.
- Variables: values are bound parameters; identifiers/paths use an explicit raw syntax.
- Upstream results: a cell's `var` name is queryable as a table.
- Files: confined to the workbook's folder.
- Charting: column-shape convention, overridable in `cell_config`.
- External connections (Postgres/MySQL): deferred; hooks only.
- Widgets: SQL cells are not supported in v1 (shown as "not available in widgets").

## 1. Cell kind
- `NrqlCellKind.sql`, title "SQL", fence tag `sql` (stored as ```` ```sql ````).
- Template: ```` ```sql\nSELECT \n``` ````. `fenced(by:)`, `detect`, `wrap`, `unwrap` updated; the fence is never
  shown in the editor.
- Runnable, collapsible, and participates in `NrqlDependencies` like nrql/lua/nerdgraph.
- `NrqlCellSource` / `cell_config` is used unchanged (`var`, `bindings`, `timeout`, plus new keys below).

## 2. Editor
- DuckDB-dialect syntax highlighting: keywords, DuckDB-specific (`QUALIFY`, `PIVOT`/`UNPIVOT`, `SAMPLE`,
  `COPY`, `EXCLUDE`/`REPLACE`/`COLUMNS(...)`, `read_csv/parquet/json`, `::` casts, list/struct literals),
  strings, numbers, comments (`--`, `/* */`), and `{{var}}` / `${raw}` substitution tokens.
- Follows the existing highlighter pattern used for NRQL/Lua. Completion (v1): keywords plus names of
  upstream result tables and workbook variables.

## 3. Execution
- One in-memory DuckDB database per cell run (no state leaks between cells).
- Multiple statements allowed; the result of the last statement that returns rows is the cell result.
  Statements that return no rows (COPY, CREATE...) yield a summary result (rows affected / file written).
- Honors `timeout` (interrupt the query on expiry) and task cancellation.
- Runs off the main actor.

## 4. Variables
- `{{name}}`: replaced by a prepared-statement parameter, never textually. Type is inferred from the
  workbook value (string/number/bool/null). Usable anywhere a value is allowed.
- `${name}`: raw textual substitution for identifiers and paths only. The value must match
  `[A-Za-z0-9_./ -]+` (no quotes, semicolons, comments); otherwise the cell fails with an error.
- Referencing an undefined variable is an error naming the variable.
- Tokens inside comments are ignored. `{{ }}` inside string literals is not substituted (a parameter in a literal would be invalid SQL); use `||` concatenation with a parameter instead.

## 5. Upstream results as tables
- Any other cell with `var: name` and a tabular result is registered before execution as a temp table `name`.
- Cells the SQL reads are detected by scanning for those names (identifier tokens, outside strings/comments)
  and feed `NrqlDependencies`, so running the cell runs/refreshes dependencies first, as Lua does today.
- Conversion `JSONValue -> table`: array of flat objects -> rows; column types inferred
  (BIGINT/DOUBLE/BOOLEAN/VARCHAR/TIMESTAMP); nested values become JSON columns. NRQL results are first
  normalized with the same logic the chart layer uses (facet -> column, timeseries -> `timestamp` column,
  aggregates -> named columns).
- A non-tabular result is not registrable (clear error).

## 6. Results, binding, and charting
- The result is stored in the same result model as other cells, so `var` and `bindings` work and Lua/other
  cells can read it: an array of row objects, column order preserved in metadata.
- Table view by default. Chart mapping convention:
  - first TIMESTAMP/DATE column -> time axis
  - VARCHAR columns -> facets
  - numeric columns -> series/values
  - override in `cell_config`: `x: col`, `series: [cols]`, `facet: col`, and `value: col`
- If the shape cannot be charted, the picker is limited to Table and the reason is shown.

## 7. File access
- Reads (`read_csv`, `read_parquet`, `read_json`, globs) and writes (`COPY ... TO`, `EXPORT`) are confined to
  the workbook folder by rewriting and validating file arguments; paths are normalized (`..`, symlinks)
  before checking. DuckDB Swift 1.1 has no `allowed_directories` option, so confinement is enforced by the
  workbook runtime rather than by a DuckDB directory setting.
- `INSTALL`/`LOAD`, `ATTACH` outside the folder, and network access are disabled.
- Unsaved workbooks (no folder): file access disabled with an explanatory error.
- Sandbox entitlements are best-effort: not a blocker (not targeting App Store distribution).

## 8. Connections (hook only)
- `cell_config` reserves `connection: <profile>`; unused in v1 (error "not yet supported").
- Future: profiles like `NerdgraphProfiles`, secrets in Keychain injected into a DuckDB `SECRET` at run time;
  never in documents, logs, errors, or UI. Postgres/MySQL extensions need runtime download — separate spec.

## 9. Docs & tests
- `docs/cells/SQL.md`; updates to `ConfiguringCells.md`, `VariablesAndBindings.md`, `FileFormat.md`,
  `ChartConfiguration.md`.
- Tests: kind detect/wrap/unwrap round-trip; parameter binding and raw-syntax validation; path confinement
  (traversal, symlink, absolute); upstream registration + dependency order; chart mapping; COPY write;
  timeout/cancel. Verified via CLI, then the app is built for manual testing.

## Resolved questions
1. Sandbox entitlements: best-effort, non-blocking.
2. `{{ }}` is parameter-bound (standards-safe) even though sources are trusted.
3. Binary size growth accepted; revisit if it proves problematic.
