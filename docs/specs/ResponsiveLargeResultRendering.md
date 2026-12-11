# Responsive large-result rendering — Spec (DRAFT, awaiting review)

## Goal

Selecting JSON or a chart for a large result must not make the workbook appear
frozen. Expensive result preparation runs away from the main thread, reports
progress, and can be cancelled. Interactive rendering receives bounded data so
SwiftUI never starts an unbounded synchronous layout pass.

## Scope

This behavior applies to:

- JSON view, including GraphQL responses and NRQL/Lua row arrays
- Table
- Line, Bar, Pie, Scatter, and Billboard charts
- Mode changes made from the quick selector or cell configuration

Console and bindings views remain unchanged.

## Mode selection and restoration

- Selecting a mode does not discard the previously selected mode.
- Preparation starts immediately for the new mode.
- The mode name remains visibly selected while preparation is in progress.
- If the user cancels, the persisted `chart:` value is restored to the exact
  previous mode.
- If there was no explicit previous mode, cancellation restores the effective
  default mode for that result and cell kind.
- Cancel does not clear the query result, cache, bindings, or dependency state.

## Preparation states

Each cell result view has a preparation generation tied to:

- the current result identity (`loadedAt` plus source/revision),
- selected display mode,
- chart-specific configuration.

The states are:

1. `idle`
2. `preparing(elapsed)`
3. `ready(prepared model)`
4. `cancelled`
5. `failed(error)`

Starting another preparation cancels and invalidates the previous generation.
Late task completion cannot replace a newer display.

## Prompt threshold

- Preparation may run without interruption for 3 seconds.
- At 3 seconds, while preparation continues, show a responsive inline panel:

  > This `<mode>` is taking a while to prepare.  
  > **Keep waiting**  **Cancel**

- **Keep waiting** dismisses the prompt and leaves a persistent **Cancel**
  control in the progress view.
- **Cancel** immediately cancels cooperative preparation and restores the
  previous mode.
- Preparation failures replace the progress panel with an error and offer
  **Try again** and **Return to previous mode**.

## Background preparation

No full-tree traversal, search, sorting, grouping, flattening, or JSON-to-row
conversion may run in a SwiftUI `body`.

Preparation produces immutable render models on a cancellable detached task:

- JSON: indexed node metadata, child counts, summaries, and lazy child access
- Table: stable row model and precomputed sortable column values
- Charts: grouped/sorted series and bounded plot-ready points

Tasks check `Task.checkCancellation()` while traversing large collections and
publish progress only at coarse intervals. The main actor receives only the
completed model, bounded progress updates, or errors.

## Interactive render bounds

To keep SwiftUI layout responsive, prepared models are bounded:

- JSON starts with the root expanded and large containers collapsed.
- JSON children are paged; expanding a node loads its next page explicitly.
- JSON search is debounced and cancellable, and searches indexed metadata rather
  than recursively walking every rendered view.
- Table keeps virtual/native rows and caps sorting preparation work per batch.
- Charts use a fixed point/mark budget per view. A deterministic visual
  downsampling or aggregation step keeps large series interactive.
- When a chart is downsampled, show **Showing X of Y source points** in the
  chart help/status area. Export and bindings continue to use the full result.

Small results retain current behavior and fidelity.

## Timeliness limitation

Swift cannot interrupt an arbitrary task already synchronously laying out
SwiftUI/AppKit views. Therefore the timeout prompt is useful only when the
expensive work has been moved before layout and made cancellable. No feature
work may rely on a timer that expects to reclaim control from a blocked main
thread.

## Failure isolation

- A failed or cancelled display preparation never marks the query result as
  failed.
- Existing query, cache, bindings, SQL data, and export state remain unchanged.
- A later result update or mode change can prepare a new model normally.
- Cancellation and sampling status appear only in display UI; they are not
  written to workbook YAML.

## Instrumentation

Development tests and logs may report:

- source node/row/mark count
- preparation duration
- emitted JSON pages, rows, or chart points
- cancellation reason and generation invalidation
- main-thread commit duration

Instrumentation must not include result values.

## Tests

- JSON with 100,000+ nodes becomes interactive without eagerly expanding all
  descendants.
- JSON preparation prompts after 3 seconds and keeps the UI responsive.
- Keep waiting allows completion without repeating the prompt.
- Cancel returns to the exact previous explicit mode or effective default.
- A cancelled task cannot publish a stale model into a newer mode.
- Changing the result while preparation runs invalidates the old generation.
- Large JSON search is debounced and cancellable.
- Every chart type with an oversized input stays within its mark budget.
- Downsampling status is visible while exports retain the full source data.
- Preparation failure leaves successful query state intact.
- Small result presentation and current chart formatting remain unchanged.

## Documentation

Update the chart, JSON/results-table, and performance guidance with:

- collapsed/paged JSON behavior for large responses,
- the 3-second keep-waiting/cancel prompt,
- chart sampling and source-count status,
- the distinction between interactive display limits and full export data.
