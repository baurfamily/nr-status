# Workbook command line

NR Status includes `nrstatus` for inspecting and running saved `.nrmd`
workbooks without opening a window.

## Install

Open **Settings > Command Line**, choose a writable directory, and select
**Install Command Line Tool**. The list includes writable locations from the
app's `PATH` plus `~/.local/bin`; **Choose…** can select any other writable
directory. If that directory is not already in `PATH`, add it in your shell
configuration.

The installed command is a symlink into the current NR Status app. Moving or
updating the app can be repaired from the same Settings pane.

## Inspect a workbook

```sh
nrstatus workbook inspect report.nrmd
nrstatus workbook inspect report.nrmd --json
```

Inspection lists every cell's ordinal, kind, title, result name, dependencies,
cache state, and configured recurring export without running queries.

## Run a workbook

```sh
nrstatus workbook run report.nrmd
nrstatus workbook run report.nrmd --json
```

Run All writes a spaced, multi-line summary card for each runnable cell to
stdout. The summary includes state, row/column/line counts, serialized bytes,
duration, cache outcome, and recurring-export status. Interactive terminals use
color; redirected output stays plain text. `--json` returns that summary as one
JSON object.

Configured recurring exports run only when the app has already authorized the
destination. The CLI never opens an authorization dialog. Use
`--no-recurring-exports` to skip them.

## Run and extract one cell

Select a cell by its one-based ordinal or exact unique title:

```sh
nrstatus workbook run report.nrmd --cell 4
nrstatus workbook run report.nrmd --cell "Daily throughput"
```

The selected result goes to stdout by default. Use `--format` and optionally
`--output` for other representations:

```sh
nrstatus workbook run report.nrmd --cell 4 --format csv
nrstatus workbook run report.nrmd --cell 4 --format json --output result.json
nrstatus workbook run report.nrmd --cell "Requests chart" --format png --output chart.png
```

Supported formats are CSV, TSV, JSON, TXT, PNG, and PDF when the result can
produce that representation. A file extension selects the format when
`--format` is omitted.

Result bytes are the only stdout content for selected-cell runs. Progress,
warnings, and errors go to stderr.

## Credentials

The CLI resolves the same named API-key profiles and account settings as the
app. Secrets stay in Keychain and are never accepted as command-line arguments
or printed.
