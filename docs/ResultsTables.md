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

## Save Result

Use **Cell Actions > Save Result As…** to write the current successful result as
CSV or TSV. Lua console output can also be saved as TXT. Exporting uses the
current result, does not rerun the cell, and does not mutate query state. Values
use the table formatter, including ISO-8601 timestamps, integer normalization,
and CSV/TSV escaping.

The save panel can enable **Update this file after every successful run**.
Recurring exports store only the format, path, and update intent in cell YAML;
security-scoped authorization remains in local app storage. Relative paths are
preferred for files beside the workbook. Shared or moved workbooks ask before
updating destinations, and failed query runs never replace an export.

Export status and errors appear separately from the workbook result cache in the
disk/output popover. That popover offers **Save Again**, **Reveal in Finder**,
and **Disable recurring save**.
