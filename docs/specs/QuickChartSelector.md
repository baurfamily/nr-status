# Quick chart selector — Spec (DRAFT, awaiting review)

## Goal

Add a compact, always-available view selector to runnable cell headers so a user can
switch between Table and valid chart types without opening the configuration sidebar.
SQL cells always default to Table.

## Decisions

- Scope: NRQL, Lua, SQL, and Nerdgraph result cells.
- Selection persists through the existing `chart:` value in `cell_config`.
- Presentation: centered segmented control in the header; compact Menu when the
  available width cannot fit all labels.
- Table is always offered when a result exists.
- Non-table choices appear only when the loaded result shape supports them.
- SQL cells use Table unless `chart:` explicitly selects another view.

## 1. Header layout

Concept:

```text
Title                         Table | Line | Plot             AI | Gear | Run | ...
```

If the result is not chartable:

```text
Title                              Table                     AI | Gear | Run | ...
```

- The selector sits between the title/action groups and the right-aligned tool group.
- A small `?` help button sits immediately after the selector. It is always available
  when a result exists, including when Table is the only available view.
- The selected item uses accent treatment; unselected items use secondary treatment.
- The selector never displaces the title or Run/AI/Settings actions. On constrained
  widths it becomes a Menu labeled with the current view.
- Tooltips identify each choice and indicate the selection is saved in cell settings.
- The selector appears only for a successfully loaded result. It is hidden while
  idle, running, or failed.

## 2. Choices

Use the existing `ChartType` values and support logic:

- Table is always valid.
- Other candidates use `ChartType.isSupported(for:)`.
- JSON, Console, Bindings, and Hidden are not quick-selector choices because they
  are presentation modes rather than chart types and remain in the settings sidebar.
- No duplicate chart labels; choices preserve existing `ChartType` order.

## 3. “Why isn't my chart available?” help

The `?` button opens a compact anchored popover, not a generic web page.

The popover contains:

- A status summary: selected view, result row count, current column/field summary,
  and why each omitted chart type is unavailable.
- A requirements matrix for every `ChartType`, with separate source guidance for:

| Chart | SQL | Lua | NRQL |
|---|---|---|---|
| Line | Timestamp/date column plus at least one numeric series | Rows with `timestamp` or `beginTimeSeconds` + numeric fields | `TIMESERIES` or event timestamp with numeric selection |
| Plot | At least two numeric columns/fields | Row objects with at least two numeric fields | At least two numeric selected fields |
| Bar | Numeric value; timestamp/facet optional | Numeric row fields with optional facet | Aggregate plus optional `FACET` or `TIMESERIES` |
| Pie | One numeric value plus optional facet | Numeric field plus optional `facet` | Aggregate plus optional `FACET` |
| Billboard | A numeric aggregate; usually one row/field | One or more numeric fields | Aggregate result without raw-event expectation |
| Table | Always available | Always available for row-shaped results | Always available |

- Current-result diagnostics such as:
  - “No numeric columns were found.”
  - “No timestamp or date-like column was found.”
  - “Plot needs at least 2 numeric fields; 1 found.”
  - “This result is too wide for automatic chart selection; choose a chart explicitly.”
- The first missing requirement should be concise; “Learn more” expands all type
  requirements in the matrix.
- Wording is generated from the same validity functions used to hide/show segments,
  so help and UI cannot disagree.
- Explicitly list SQL mapping overrides (`x:`, `series:`, `facet:`, `value:`) and
  link to cell configuration terminology in text, without embedding an external URL.

## 4. SQL default and laziness

- Automatic SQL display is Table even when a timestamp/numeric result would chart.
- `SELECT` shapes remain stored in `SQLResult` and render directly as a native table.
- A chart-capable SQL result is still marked internally as chartable by inspecting
  column types and a small metadata sample only.
- `NrdbResultContainer` conversion is performed only when a chart segment is selected
  or another consumer (export, Lua, binding inspection, JSON) requires it.
- A previously selected explicit `chart: line` (or another chart) still opens as
  that chart after reload. The Table default applies only when `chart:` is absent
  or `automatic`.

## 5. Interaction and persistence

- Clicking a segment:
  1. Commits any pending editor draft.
  2. Updates or adds `chart: <value>` in the existing `cell_config` fence.
  3. Renders the selected view without rerunning the query.
  4. Updates configuration sidebar state immediately.
- Clicking Table writes `chart: table`.
- Existing configuration removal or `chart: automatic` behavior continues to work;
  for SQL, automatic means Table.
- The quick selector uses the same undo stack as structured configuration edits.
- A stale result keeps its current view and selector; running refreshes it with
  the same configured choice.

## 6. Validation rules

The selector must rely on the same source of truth as the settings sidebar:

- A disabled chart in the settings sidebar is absent from the header selector.
- A change in result shape can add/remove choices; if the configured chart becomes
  invalid, fall back to Table and surface the reason in the cell warning popover.
- SQL row count alone must never make a raw, dense event plot the default.
- Line and Plot are valid only when the required numeric/time columns exist.

## 7. Accessibility and responsiveness

- Every item has an accessible label and the current selection is exposed as selected.
- Keyboard focus follows macOS segmented-control behavior.
- At narrow cell widths, the selector becomes a Menu with the current view as its
  title and available types as items.
- The control must not force horizontal scrolling; title truncates before the
  action group is compressed.

## 8. Tests

- SQL cells with no `chart:` default to Table.
- SQL timestamp/numeric results advertise Table + valid line/plot choices but
  remain Table until selected.
- Wide or text-only SQL results advertise Table only.
- Clicking a choice updates `cell_config`, settings state, and view without rerunning.
- Validity changes after rerun remove invalid choices and fall back safely.
- Narrow layout switches to a Menu without obscuring title/actions.
- Explicit `chart:` values restore their view on reopen/export.
- Accessibility selection state is correct.
- `?` help shows the same missing requirements that produce omitted chart types.
- Binder/shape diagnostics are current after a rerun.

## 9. Documentation

Update the chart and SQL cell guides with SQL's table default and the quick
header selector and the `?` chart-availability help. Note that explicit chart
selection overrides the default.
