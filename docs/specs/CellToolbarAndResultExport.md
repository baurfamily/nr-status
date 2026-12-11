# Cell toolbar and result export — Spec (approved)

## Goal

Refine the cell header so it stays compact, unambiguous, and persistent while
providing a safe result-to-file workflow.

## 1. Display-mode toggling

- Remove the standalone Hidden eye icon.
- Clicking the currently selected Table/chart/JSON mode hides the result and
  persists the hidden state.
- While hidden, no toolbar mode is selected.
- Clicking any mode shows it and becomes the new selected mode.
- Clicking a different visible mode while hidden selects that new mode and shows it.
- Hidden remains the single existing `chart: none` state.
- No separate `hidden`, `restore-chart`, or runtime “prior mode” state is retained.

Example after hiding Line:

```yaml
chart: none
```

## 2. Toolbar layout and overlap

- Opening the cell configuration sheet hides the compact display-mode toolbar;
  the configuration sidebar owns display selection while open.
- The display toolbar is centered in a fixed overlay only when it has enough
  width.
- Title, Cached badge, and action controls remain visually above the selector:
  the toolbar must never overlap their hit targets or text.
- When title/actions cannot coexist with the segmented selector, switch to the
  compact Menu representation. The title truncates only after compact mode is in
  use.

## 3. Cached status

- Replace the text-heavy cached label in the toolbar with one disk/cache icon.
- Hovering or activating the icon opens a compact popover:
  - Cached snapshot age in humanized relative text (`5 minutes ago`,
    `about 1 hour ago`, `yesterday`).
  - Exact timestamp as secondary text.
  - `Out of date` reason when applicable.
  - Whether this result is backed by a saved/exported file.
- The popover does not expose cache paths unless the user chooses **Reveal in Finder**.
- Cached disk state and result export state are distinct: a workbook result cache
  is internal derived data; an explicit saved CSV/TSV/TXT file is a user artifact.

## 4. Persisted collapse state

- Add a per-cell persisted `collapsed: true|false` value in `cell_config`.
- The Show/Hide Query button updates this value through the normal undo/serialization
  path.
- The config sidebar label changes from display-only wording to **Collapsed on
  open**.
- Missing `collapsed:` preserves existing behavior (document config starts
  collapsed; code cells follow previous defaults).
- Runtime collapse/expand remains immediate, and reopening restores the persisted
  state. A live focus request still temporarily expands a cell when navigation
  targets it.

## 5. Save result from cell menu

Add **Save Result As…** to the kebab menu for successful runnable cells.

Supported formats:

- CSV: tabular NRQL/Lua/SQL results.
- TSV: tabular NRQL/Lua/SQL results.
- JSON: the full executed result envelope, including result metadata and
  available bindings/response fields.
- TXT: Lua console/plain-text results only.
- PNG: the currently displayed chart, rendered at high resolution.
- PDF: the currently displayed chart as one fitted page.

The save panel:

- Shows a **Format** popup listing only formats available for the current cell.
- Defaults to PNG when a chart is currently displayed.
- Changing the format updates the suggested filename extension.
- Suggests `<cell-title>.<format>`.
- Shows **Update this file after every successful run**.
- Restricts the default location to the workbook directory, with explicit user
  navigation allowed through the save panel.
- Writes atomically; a failed run never replaces the file.

Column/value formatting reuses the results-table formatter:

- timestamps as ISO-8601,
- integers without `.0`,
- quoted CSV/escaped TSV where required.

Chart image export uses the same chart type, field selection, facet selection,
and visual settings as the visible chart. It captures only the chart, not the
cell header or surrounding editor. JSON export is independent of the selected
chart and does not convert SQL through NRQL.

Recurring export supports every available format. For chart formats, the saved
image/PDF is regenerated from the chart configuration after every successful
run. For JSON/TXT/data formats, the current executed result is serialized
directly. A changed result that can no longer produce the configured format
reports an export error without failing the query.

## 6. Recurring saved result

If the user enables “Update this file after every successful run,” persist:

```yaml
result-export:
  format: csv
  path: reports/transactions.csv
  update: true
```

- Paths relative to the workbook are preferred and stored relative.
- Reopening on the same Mac/user restores the prior export authorization only
  when the document still resolves to the previously authorized workbook path
  and the app has a matching local grant.
- Sharing or moving the workbook does not carry that local grant. The recipient
  sees the configured destination as **Needs authorization** and must explicitly
  approve it before any run can update the file.
- On the first Run/Run All that has a configured export requiring authorization,
  present one confirmation panel listing the destinations before any file write:
  approve, choose a replacement destination, or skip/disable export.
- Approval is stored locally for that user/Mac and destination. Later successful
  runs write without prompting unless the path or security-scoped grant becomes
  invalid.
- Declining approval does not fail or cancel the query. Results still load and
  the export is reported as skipped.
- If a path outside the workbook is chosen, store a security-scoped bookmark where
  supported in local app storage; bookmark data never appears in the YAML text.
- After a successful run, write the export off the main actor.
- Export failures appear in the cache/output popover and cell warning, but do not
  turn the query into a failed result.
- Unchecking the recurring option removes `result-export:` without deleting the
  existing file.

The cached/output popover shows:

- last successful result-export write,
- format/path (displayed safely, not full bookmark data),
- stale/error state,
- actions: **Save Again**, **Reveal in Finder**, **Disable recurring save**.

## 7. Credentials and SQL COPY

Result export is not the same as SQL `COPY TO`.

- SQL `COPY TO` remains part of user-authored SQL and follows SQL path confinement.
- This restriction protects against a workbook silently writing elsewhere when
  Run All executes code; it is an authorization boundary, not a data-secrecy
  mechanism.
- Save Result uses an explicit macOS save-panel action, so the selected destination
  is user-granted authority. Recurring export remains limited to that recorded
  destination/bookmark.
- Save Result exports the current result container and does not rerun or mutate SQL.
- Exported file settings never contain credentials.
- Both mechanisms can coexist, but the UI reports their outputs separately.

## 8. Tests

- Current mode → click hides; click same mode restores.
- Clicking another mode while hidden selects/shows it.
- Opening settings hides the toolbar without overlap.
- Cache popover uses relative humanized age and exact secondary timestamp.
- Collapse state round-trips through save/reopen and config.
- CSV/TSV/JSON/TXT save data and escaping.
- PNG/PDF save the current chart and preserve chart settings.
- The Format popup shows only formats valid for the current display/result.
- Changing Format updates the suggested extension; manual extension edits do
  not silently change format.
- Recurring save runs only after successful results, never failed runs.
- Relative paths and external security-scoped paths.
- Export failure leaves successful query state intact.
- Large SQL result export stays columnar and avoids NRQL conversion.

## 9. Documentation

Update chart configuration, SQL, result cache, and results-table guides with
mode-toggle behavior, persisted collapse, one-time/recurring save, and output
status.
