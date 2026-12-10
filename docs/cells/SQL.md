# SQL (DuckDB) cells

An `sql` fence runs DuckDB SQL locally:

````text
```cell_config
title: Active services
var: active
chart: table
```
```sql
SELECT service, COUNT(*) AS requests
FROM logs
WHERE since = {{ config.since }}
GROUP BY service
ORDER BY requests DESC
```
````

## Variables

`{{ expression }}` inserts a prepared-statement parameter and can use document variables or earlier
results with the same Lua expression syntax as other cells. `${ expression }` is raw substitution for
identifiers and paths; only letters, digits, spaces, `_`, `-`, `.`, and `/` are accepted.

## Reading another result

Give a tabular cell `var: name`, then use that name directly in `FROM`:

```sql
SELECT service, request_count
FROM nrql_services
WHERE request_count > {{ config.minimum }}
```

Dependencies are refreshed automatically. NRQL, Lua, GraphQL, and SQL cells with tabular results can
all be registered this way.

## Files

Saved workbooks can read and write files inside the workbook's folder:

```sql
SELECT * FROM read_csv('data/input.csv');

COPY (
  SELECT service, request_count FROM active
) TO 'exports/active.csv' (HEADER);
```

Paths that escape the workbook folder, network URLs, extension installation, database attachment, and
external credentials are rejected. File access is unavailable for an untitled/unsaved workbook.

`COPY TO` is part of user-authored SQL and follows this confinement. **Save
Result As…** is a separate, explicitly authorized export of the current result:
it does not execute SQL and can write to destinations chosen in the macOS save
panel. Recurring result exports require a matching local authorization, while
`COPY TO` remains governed by the SQL path policy.

## Results and charts

The last statement that returns rows becomes the result. Numeric columns are chartable. String columns
are treated as facets, and a date/timestamp string is mapped to the chart time axis. Standard chart
selection and field controls can refine the result. Wide results (more than eight columns) and large
results (more than 1,000 rows) default to Table instead of an aggregate chart. All SQL cells default
to Table unless `chart:` explicitly selects another view. Statements such as
`CREATE` and `COPY` that do not return rows show a completion row.

After a result loads, the cell header shows Table and every chart type valid for its columns. The
adjacent `?` button explains missing requirements for each unavailable chart. Selecting a chart
writes `chart: <type>` to `cell_config`; it does not rerun the SQL.

SQL cells are not executable in Workbook widgets.

## Connections

Postgres and MySQL connections are reserved for a later release. A future `connection: profile` setting
will store secrets in Keychain and inject them at runtime; credentials will not be written to the
workbook. In v1, external connections are rejected.
