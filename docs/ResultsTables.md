# Results tables

Native workbook tables support:

- Clickable sortable columns. Click once for ascending, again for descending;
  use **Restore Source Order** from the table context menu.
- Row selection and Command-C, which copies selected rows as TSV by default.
- Context menu copy for a cell, row, column, selected rows as TSV, or selected
  rows as CSV.
- Stable source ordering:
  - NRQL fields follow the query's select order where it can be determined.
  - SQL fields follow the projection order returned by DuckDB.
  - Lua fields group text alphabetically, then numeric fields alphabetically.
- Integer formatting without a trailing `.0`.
- Absolute local timestamps; copied timestamps use ISO-8601.

Sorting is view-local and does not change exports or upstream bindings. Widget
tables remain display-only.
