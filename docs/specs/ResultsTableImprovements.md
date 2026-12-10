# Results table improvements — Spec (DRAFT, awaiting review)

Implements #28.

## Goal

Make native workbook tables practical for exploration: preserve source column
order, sort data, copy useful subsets, format values predictably, and render sane
timestamps. Widget tables remain display-only.

## Decisions

- Sorting: clicking a column header cycles ascending → descending → unsorted.
- Copy: selected rows support Command-C as TSV; a context menu also offers CSV.
- Scope: native macOS app tables only. WidgetKit tables remain pure-SwiftUI and
  display-only.
- Timestamps: absolute local date/time on screen; ISO-8601 when copied.
- Order: first-seen order for decoded NRQL/GraphQL rows, DuckDB result order for
  SQL. Lua dictionaries use timestamp/time fields first, then text fields
  alphabetically, then numeric fields alphabetically.

## 1. Shared table model

Introduce a lightweight `TableModel` view-state layer consumed by the native
`TableChart` and `SQLTableView` renderers:

- Columns: stable ID, title, source field/column index, value type, preferred
  width, and comparison role (current/previous) when relevant.
- Rows: stable source index; no sorting mutates the underlying result container.
- Sort state: optional column ID + ascending/descending.
- Selection: one or more row IDs using native `Table` selection.

Chart/export consumers continue to read the unsorted result container. Table
sorting is a view concern.

## 2. Column order

- `NrdbResults.Datum.fieldNames` records fields in decoder `allKeys` order as
  first seen; `NrdbResultContainer.fieldNames` preserves that first occurrence.
- DuckDB `SQLResult.columnNames` already follows `ResultSet` column order and is
  retained; no alphabetical sorting is applied to SQL output.
- Lua tables are dictionary-backed. Order fields as: timestamp/time columns,
  text columns alphabetically, numeric columns alphabetically. Facet columns sit
  with text columns unless represented as a special leading facet column.
- Special timestamp/facet columns remain before dynamic data fields where the
  result format defines them.

## 3. Sorting

- Native table headers are sortable where the value type is comparable.
- First click sorts ascending, second descending, third restores source order.
- Comparators: numeric values numerically, timestamps by date, strings using
  localized/case-insensitive comparison, arrays/dictionaries by their display
  string.
- Missing values sort last in ascending and descending.
- The selected row remains selected by stable source ID through sort changes.
- Current/previous comparison columns sort independently.

## 4. Copy and selection

- Command-C copies selected rows in current sorted order as tab-separated values
  with a header row. TSV is the default for immediate paste into spreadsheets,
  terminals, and text editors.
- With no row selection, Command-C is a no-op.
- Row context menu: Copy Row as TSV; Copy Selected Rows as TSV; Copy Selected
  Rows as CSV.
- Column header context menu: Copy Column as TSV (one value per line, header
  first); optional Copy Column as CSV.
- Cell context menu: Copy Cell.
- CSV output uses RFC 4180 quoting and ISO-8601 timestamps.

## 5. Value formatting

Create one shared formatter for native table cells, widget table text, SQL table
text, and copied values:

- Integers: no `.0`, no scientific notation for safe integer values below
  `9_007_199_254_740_992` (for example, IDs remain `481016576`).
- Non-integral numbers: localized decimal with enough precision to reproduce the
  data; avoid trailing zeros.
- Timestamp/date:
  - Recognize seconds and milliseconds (and micro/nanoseconds when typed by
    DuckDB) using a bounded epoch normalization heuristic.
  - Native display: absolute local date/time, for example
    `Dec 9, 2026 at 12:13:26 PM`.
  - Copy: ISO-8601 with timezone.
  - Invalid/out-of-range values display the original numeric text and never
    become a date thousands of years in the future (the current `6712 years`
    symptom).
- Null/missing: blank on screen; empty field when copied.
- Booleans: `true` / `false`.
- Arrays/objects: compact JSON.

## 6. Column sizing

- Native tables estimate width from the header and a sample of up to 100 rows.
- Use a sensible minimum and maximum.
- Long values truncate visually with line limit 1 and a tooltip showing the full
  value; copied values remain complete.
- Timestamp columns receive enough width for the chosen absolute format.

## 7. SQL table

`SQLTableView` uses the same formatting, sorting, selection, copy, and sizing
helpers while retaining `SQLResult` column order. It does not convert to
`NrdbResultContainer` merely to sort or copy a table.

## 8. Widgets and exports

- WidgetKit remains display-only; it may reuse value formatting but not selection,
  menus, shortcuts, or interactive sorting.
- HTML/PDF exports remain source-order by default. View-local sorting does not
  change exported/source data.

## 9. Tests

- NRQL first-seen order, SQL projection order, and Lua timestamp/text/numeric
  grouped order.
- Sorting all supported value types and stable selection through sort changes.
- TSV/CSV escaping.
- Whole numbers render without `.0`.
- Epoch seconds and milliseconds normalize to the same intended date; invalid
  values remain original text.
- Column-width estimator caps pathological strings.
- SQL table-only operations do not materialize `NrdbResultContainer`.

## 10. Documentation

Document sorting, copying, source ordering, and timestamp behavior, and clarify
that these interactions are native-app-only.
