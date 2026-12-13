# Chart configuration reference

[Documentation](README.md) · [UI configuration guide](ConfiguringCells.md)

NRQL, Lua, and SQL cells share the same chart pipeline. Put these keys in the
`cell_config` fence immediately before the cell.

````text
```cell_config
title: Request volume
chart: line
height: 16
attributes: [smoothed, lines, points]
query: hide
collapsed: false
```
```nrql
SELECT count(*) FROM Transaction TIMESERIES
```
````

## Display and layout

| Key | Values / behavior |
|---|---|
| `title` | Heading independent of the result variable name |
| `chart` | `line`, `bar`, `pie`, `plot`, `billboard`, `table`, `json`, or `none`; Lua also supports `console`, GraphQL also supports `bindings` |
| `attributes` | A YAML list of chart-specific tokens, or a scalar separated by spaces/commas |
| `height` | Positive whole display lines, **15 points per line**; omit or use `auto` for automatic sizing |
| `query` | `hide` starts code collapsed and excludes it from HTML/PDF exports; omit or use `show` to include code |
| `collapsed` | Persist `true` or `false` as the code cell's open state; when absent, `query` and cell kind provide the existing default |

For SQL, numeric columns become chart values, string columns are mapped to
facets, and the first parseable date/timestamp column becomes the time axis.
Use the chart's field selectors to override which columns and series display.
For a persisted mapping in SQL `cell_config`, use `x: column`, `facet: column`,
`series: [column1, column2]`, or `value: column`.

Automatic sizing is 20 lines for plots/tables and content-fit for billboards.
An explicit billboard height reflows its tiles to fit the available area.
HTML/PDF use the configured chart height; exported tables remain data tables,
not fixed-height images. Oversized query/chart blocks shrink to fit PDF pages.

After a result loads, the cell header offers Table plus each chart type supported
by its current shape. The adjacent `?` button explains why omitted chart types are
unavailable. SQL starts in Table mode unless `chart:` explicitly chooses a chart.
Header selections persist to `cell_config` and do not rerun the cell.
Clicking the currently selected display mode writes `chart: none` and hides the
result. Clicking any mode while hidden shows it. The settings sidebar owns
display selection while it is open, so the compact header selector is hidden.

Large results are prepared in the background before their display is shown. If
preparation takes more than 3 seconds, the result pane offers **Keep waiting**
or **Cancel** without blocking the workbook. Cancel restores the previously
selected mode. Oversized charts use a bounded, deterministic interactive
sample; the chart status shows the displayed/source row counts. Result
bindings, caches, and file exports continue to use every source row.

`query: hide` does not follow live expand/collapse state. Manually expanding
code does not include it in an export when this setting is active. The separate
`collapsed` setting follows the **Show/Hide Query** button and controls reopening.

Chart choices depend on result shape. Automatic chooses an appropriate
supported type; an incompatible explicit chart type does not force that chart.
GraphQL displays JSON, bindings, or hidden output rather than these charts.

## Attributes by chart

| Chart | Tokens | Defaults when `attributes` is omitted |
|---|---|---|
| `line` | `stacked`, `smoothed`, `lines`, `points` | Smoothed lines; no stacking or points |
| `bar` | `horizontal`, `pivot`, `values-adaptive`, `values-hidden` | Vertical bars; values end-aligned |
| `pie` | `donut`, `separated` | Donut with separated segments |
| `plot` | `color-facets`, `x-log`, `y-log`, `x(field)`, `y(field)`, `color(field)`, `size(field)` | Facet colors; linear axes; automatic fields |
| `billboard` | `gauge`, `max(number)`, `style(styleName)` | Values without gauges; gauge maximum 100 and linear style |
| `table` | None | Data table |

**Omitting `attributes` keeps defaults. Providing it turns unlisted toggles
off.** An empty `attributes:` disables applicable toggles. Line charts always
keep at least lines or points enabled; listing neither falls back to lines.

Scatter field names are used as written, so match their case to result fields.
Use numeric fields for axes and sizes. Gauge maximum must be finite and positive.
Supported gauge style names are `linear`, `compactLinear`, `linearCapacity`,
`circular`, and `circularCapacity`.

Bar values are shown by default at a consistent chart edge: to the right of
each horizontal title or above each vertical bar. `values-adaptive` places a
value inside a bar when it fits, then uses one threshold so all shorter bars
place their values outside. `values-hidden` hides values until hover.

```text
chart: plot
attributes: color-facets, x(Latency), y(Requests), size(Errors)
```

```text
chart: billboard
attributes: gauge, max(100), style(circular)
```

## Non-chart modes

- `chart: none` hides output but keeps result bindings available.
- `chart: json` uses the searchable JSON viewer. For NRQL/Lua, it shows the
  row array only; bindings still expose the full result envelope.
- `chart: bindings` is for GraphQL: expressions and their extracted values,
  exported as a table in HTML/PDF.
- `chart: console` is for Lua: selectable, monospaced `print()` output.
  No return value is required; any returned data still uses the normal row
  format. Console fits its text; chart `height` and `attributes` do not apply.

Errors remain visible when result data is hidden.

Facet/field selection and display-count controls are interactive only; they
are not serialized as workbook chart configuration. Filter the query itself
when the selection must persist.

## Widget presentation

Small and medium widgets hide axes; small widgets also hide legends. Larger
legends appear only when they fit in two lines. Category bars omit legends
that duplicate visible category labels. Tables use a static grid and report
remaining rows when space runs out.

For reproducible examples of every chart type, open
[`ChartSamples.nrmd`](examples/ChartSamples.nrmd).
