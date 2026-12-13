# Bar value labels — Spec (proposed)

## Goal

Show numeric bar values without requiring hover, while preserving readable
category labels and avoiding overlap.

## Decisions

- Scope: horizontal and vertical bar charts in workbook and widget presentation.
- Default: display every bar's value.
- Default placement: `end-aligned`.
- Configuration: one bar-chart value-placement attribute with three modes:
  `end-aligned`, `adaptive`, and `hidden`.
- Formatting: use the existing exact-value formatter.
- Missing numeric values continue to count as zero.
- Values remain available to assistive technology even when visually hidden.

## 1. Placement modes

### End-aligned

The default mode emphasizes consistent scanning.

Horizontal:

```text
Controller/events/edit                         1,487,164
████████████████████████████████████████

Controller/items/list                             12,400
████████
```

- The value is displayed at the far right of the title line.
- Category text and value share the same baseline.
- A long category wraps naturally without pushing the value into the bar.
- The value retains fixed horizontal space and never truncates.
- Category text truncates or wraps within the remaining width.

Vertical:

- The value is centered over the bar, above its endpoint.
- A value is allowed to sit in the chart's plot padding.
- Values that would collide use the chart's existing annotation collision
  behavior rather than overlapping another value.

### Adaptive

Horizontal:

- Measure the formatted value with the bar-row font and required horizontal
  padding.
- Place the value inside a positive or negative bar when it fits comfortably.
- Inside values are left-aligned: their leading edge sits at the visible bar's
  left edge plus horizontal padding.
- Use text color with sufficient contrast for the bar fill.
- If the value does not fit, place it immediately after the bar endpoint;
  outside values are also left-aligned from the endpoint plus padding.
- Choose one global threshold per rendered chart:
  1. Sort bars from longest to shortest by visual length.
  2. Values fit inside through the final bar that can contain its text.
  3. Every shorter bar uses outside placement.
- This rule prevents alternating inside/outside placement in one chart.
- A bar with a value of zero uses the outside placement.
- Very small available width can shorten the displayed bar, but must not
  obscure or truncate the numeric value.

Example:

```text
Controller/events/edit
██ 1,487,164 ██████████████████

Controller/items/list
██ 12,400 ██████

Controller/events/close
██ 1,204
```

Vertical:

- Place the value inside the top of a bar when its height can contain the
  formatted value plus vertical padding.
- Once the value cannot fit inside a bar, that value and all shorter bars use
  placement above the endpoint.
- Maintain a single global inside/outside threshold within the chart.
- Negative bars use the same rule at their lower endpoint.
- Near-zero bars always use outside placement.

### Hidden

- No value is drawn by default.
- Hover continues to display the exact value in the existing tooltip.
- Category identification and bar scale are unchanged.

## 2. Configuration

Add a `Value placement` picker to the Bar chart configuration sidebar.
Its choices are `End aligned`, `Adaptive`, and `Hidden`.

Persist the mode through bar-chart `attributes`:

| Mode | Attribute |
|---|---|
| End aligned | omitted (default) |
| Adaptive | `values-adaptive` |
| Hidden | `values-hidden` |

Omission or unknown values fall back to `end-aligned`.
The existing `attributes:` rule remains intact: unrelated bar attributes may
coexist with these tokens.

Examples:

```text
chart: bar
attributes: [horizontal, values-adaptive]
```

```text
chart: bar
attributes: [pivot, values-hidden]
```

## 3. Layout and interaction

- Value labels do not receive pointer interaction and never capture hover.
- Hover highlighting and exact-value tooltips remain available in every mode.
- Long labels, long formatted values, signed values, zero values, and a
  one-bar chart all render without clipping.
- Horizontal rows grow vertically when labels wrap; bars and values remain
  attached to the same row.
- Horizontal lists with many rows continue to scroll.
- Value labels are derived from the same bar item used to render the bar;
  labels cannot drift from the data.

## 4. Accessibility

- Each bar exposes its category, field, and exact formatted value as its
  accessibility label.
- Visual label placement does not duplicate spoken values.
- Hidden mode remains visually hidden but does not remove the accessible value.
- Color is not the only distinction between value text and the bar.

## 5. Widgets

- End-aligned remains the default in widgets.
- Adaptive and Hidden follow the persisted chart configuration.
- Small and medium widgets may reduce font size using the existing widget
  scaling, but values must not overlap labels or bars.
- If space is too constrained, hide the lowest-priority visual decoration
  before truncating a value.

## 6. Tests

- Parsing omitted attributes selects End aligned.
- Parsing `values-adaptive` and `values-hidden` selects the matching mode.
- End-aligned horizontal values stay on the title line and right-justified.
- Adaptive placement uses one threshold across a chart rather than alternating
  per item.
- Horizontal and vertical adaptive placement handle positive, negative, zero,
  and single-bar datasets.
- Long labels wrap without moving the value away from their row.
- Very long values remain fully readable.
- Hidden mode retains hover and accessibility values.
- Widget rendering remains overlap-free at supported families.

## 7. Documentation

Update the chart configuration reference, the in-app bar configuration controls,
and the bar-chart examples to describe all three value-placement modes and
their defaults.
