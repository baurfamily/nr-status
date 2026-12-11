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

JSON results use paged, lazily opened containers for large responses. Search is
debounced and runs in the background; long searches offer **Keep waiting** and
**Cancel**. Search displays up to the first 500 matches without recursively
constructing the full SwiftUI tree.

Large table/chart preparation is cancellable and runs away from the main thread.
If it takes longer than 3 seconds, canceling restores the previous display
mode. Interactive chart row limits do not affect copied rows, result bindings,
the workbook cache, or saved CSV/TSV exports.

## Save Result

Use **Cell Actions > Save Result As…** and choose a format. Tabular results can
be saved as CSV, TSV, or JSON. Lua console output can also be saved as TXT.
When a chart is displayed, PNG and PDF are available, with PNG selected by
default. Exporting uses the current result, does not rerun the cell, and does
not mutate query state. Values use the table formatter, including ISO-8601
timestamps, integer normalization, and CSV/TSV escaping. JSON writes the full
result envelope, including metadata and rows.

The save panel can enable **Update this file after every successful run**.
Recurring exports store only the format, path, and update intent in cell YAML;
security-scoped authorization remains in local app storage. Relative paths are
preferred for files beside the workbook. Shared or moved workbooks ask before
updating destinations, and failed query runs never replace an export.

Export status and errors appear separately from the workbook result cache in the
disk/output popover. That popover offers **Save Again**, **Reveal in Finder**,
and **Disable recurring save**.
