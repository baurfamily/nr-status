# Workbook CLI — Spec (approved)

## Goal

Provide a scriptable command-line interface for inspecting and running saved
`.nrmd` workbooks. The first release supports reading cell metadata, refreshing
workbook caches and recurring exports, running a selected cell, and writing
that cell's data or chart to stdout or a file.

## Decisions from discussion

- v1 includes workbook inspection, full and selected-cell runs, explicit
  result extraction, and installation from the app.
- The command is named `nrstatus`.
- Selected-cell output goes to stdout unless `--output` is supplied.
- v1 uses the profiles selected by the workbook and app; command-line profile
  and account overrides are deferred.
- The CLI never opens an authorization or save dialog. Explicit extraction can
  write the requested path directly; recurring exports require an authorization
  already granted by the app.
- The bundled helper is a symlink to the signed app executable, which enters
  CLI mode before starting SwiftUI. The app installs another symlink to this
  helper rather than copying it.

## 1. Commands

```text
nrstatus workbook inspect <workbook> [--json]
nrstatus workbook run <workbook> [--json] [--no-recurring-exports]
nrstatus workbook run <workbook> --cell <selector> [--format <format>]
                                [--output <path-or->]
                                [--no-recurring-exports]
```

Global options:

```text
--version
--help
```

The `<selector>` is either:

- the one-based position among all workbook cells, including Markdown and
  configuration cells; or
- the exact, case-sensitive title of a runnable cell when that title is unique
  in the workbook.

An all-digit selector is always treated as an ordinal, so a numeric-only title
must be selected by its ordinal. A title shared by multiple cells is not
selectable and reports the matching ordinals; the user can choose one with
`inspect`. Whitespace in a title is passed normally through shell quoting, for
example `--cell "Transactions by hour"`.

`inspect` is the discovery mechanism for both selectors. Passing a
non-runnable Markdown, configuration, empty, duplicate-title, or nonexistent
cell is a usage failure and names the selector.

`--json` is valid only for a full-workbook run and emits a JSON execution
summary; selected-cell JSON data uses `--cell <selector> --format json`.

`--format` accepts:

- `csv`, `tsv`, and `json` for supported tabular results.
- `json` for NerdGraph and other JSON results.
- `txt` for Lua console output.
- `png` and `pdf` for a currently renderable chart.

For a selected cell:

- `--format` is required only when the desired representation differs from the
  result's default or is an image.
- Without `--format`, the default is `txt` for console output and `json` for
  every other extractable result.
- `--output` may be `-` for stdout, a relative path resolved from the current
  shell directory, or an absolute path.
- Without `--output`, output goes to stdout.
- If `--output` names a file and `--format` is omitted, a recognized extension
  selects the format; otherwise the result default above applies.
- Omitting the extension from `--output` does not append one automatically.
- `--format` and `--output` are invalid without `--cell`.

Explicit extraction is based on the freshly executed selected-cell result. It
does not depend on and does not change that cell's `result-export` configuration.

## 2. Workbook inspection

The human-readable form is a compact table to stdout. `--json` emits one JSON
object with this shape:

```json
{
  "workbook": "/absolute/path/Example.nrmd",
  "cells": [
    {
      "ordinal": 1,
      "kind": "config",
      "title": "Document configuration",
      "runnable": false,
      "resultName": null,
      "dependencies": [],
      "cache": null,
      "resultExport": null
    }
  ]
}
```

Every cell includes:

- ordinal, `kind`, derived `title`, and `runnable`;
- its exported `resultName`, if any;
- result-name dependencies found by the existing dependency planner;
- cache status (`missing`, `cached`, `out-of-date`, or `unreadable`) and the
  cached execution timestamp when available;
- configured recurring export format/path when present, and whether the CLI
  currently has a valid authorization for it.

Inspection reads the source and existing cache metadata only. It never runs a
cell, contacts New Relic, or prompts for authorization. It must not print
credentials or full effective connection data.

## 3. Execution

Both forms load the same cell parser, dependency planner, connection resolver,
cache serializer, and runtimes as the app.

### Run all

`nrstatus workbook run <workbook>`:

1. Runs all runnable cells in the existing dependency order.
2. Continues independent work after a cell failure so the command reports all
   actionable failures it can.
3. Writes refreshed cache entries when workbook caching is enabled in the
   existing app settings.
4. Honors each successful cell's configured recurring export when authorization
   already exists.
5. Writes one spaced, multi-line summary card per runnable cell to stdout.

The summary starts with the workbook path and overall timing, then shows ordinal,
title, final state, result shape/count, duration, cache status, and
recurring-export status for each cell. Success and failure states use color when
stdout is an interactive terminal; redirected output and `NO_COLOR` environments
remain plain text. The result summary is type-specific:

- tabular/SQL results: row count, column count, and serialized byte count;
- JSON: a top-level shape plus serialized byte count;
- console: line count and serialized byte count;
- no successful result: no output metrics and the failure reason.

With `--json`, stdout contains a single object with workbook path, start/end
times, final status, and one entry per runnable cell using the same fields.
This is a run summary, not a bulk export of every cell's full result.

This command never starts a non-interactive export authorization flow and
never changes the workbook's source or export configuration.

### Run one cell

`--cell` runs the selected cell after any missing or stale dependency identified
by the existing planner. Dependencies are allowed to use valid cached results
under the same rules as the app's Run Cell action.

After the selected cell succeeds, the CLI serializes its result to stdout or
the requested file. A failed dependency or selected-cell run produces no
partial result payload. The selected result's cache entry is updated when
caching is enabled.

Cell runs still perform configured recurring exports unless
`--no-recurring-exports` is present. Explicit extraction is independent and
still occurs when recurring exports are disabled.

## 4. Recurring exports and cache

The CLI shares the app's local cache setting, export grants, profile metadata,
and Keychain entries through the existing App Group identity. Any standard
defaults that must be shared for this behavior are migrated to App Group
defaults without changing the app's user-visible settings.

Recurring export behavior:

- A valid grant is used without prompting.
- A missing, stale, or invalid grant is reported as an export error and never
  prompts.
- `--no-recurring-exports` suppresses recurring export processing completely.
- A recurring export failure does not discard the successful query result or
  cache entry, but it makes the overall command nonzero.
- A failed query never replaces a recurring export file.

Result extraction does not require a recurring-export grant. The process is
direct-distribution, unsandboxed, and may write to the explicit user-supplied
path using normal filesystem permissions. Output files are written atomically
and a format/configuration error leaves an existing destination unchanged.

The CLI does not create a cache merely because it is invoked. It follows the
current Cache setting:

- Enabled: refresh matching runnable-cell cache entries and manifest metadata.
- Disabled: run normally without cache reads or writes.

## 5. stdout and stderr

Output channels have strict purposes:

- `inspect` writes its table or JSON document to stdout.
- `run --cell` writes only result bytes to stdout when output is `-` or omitted.
- Full-run execution summaries go to stdout. Human progress, warnings, and
  diagnostics go to stderr.
- Selected-cell commands reserve stdout for the exact extracted payload and
  send their run summary, if enabled, to stderr.
- Errors never mix into stdout.
- Text results end with one trailing newline. Data serialization otherwise
  matches the app's existing CSV, TSV, JSON, TXT, PNG, and PDF exporters.

## 6. Credentials and privacy

- Credentials remain in Keychain; the CLI never accepts an API key argument and
  never serializes credentials into output, cache, diagnostics, or environment.
- The workbook's document- and cell-level profile selection is resolved exactly
  as in the app.
- A missing profile, missing Keychain item, or missing account selection fails
  before that cell's network request and identifies the required configuration.
- CLI profile/account override flags are explicitly outside v1.
- Error messages may identify profile names and account IDs, but must not echo
  API keys or authorization headers.

## 7. Exit status

The same status is used after flushing stdout/stderr:

| Status | Meaning |
|---|---|
| `0` | Requested inspection/run/extraction completed without a reportable failure. |
| `2` | Invalid command, option, format, output selection, or cell selector. |
| `3` | Workbook cannot be read or parsed, or cache/manifest access makes the request impossible. |
| `4` | Connection configuration, profile, Keychain, or account configuration failed. |
| `5` | Cell execution or dependency execution failed. |
| `6` | Result extraction or recurring export failed after execution. |
| `130` | The process was interrupted. |

When several independent errors occur, the CLI reports all to stderr and uses
the highest-precedence applicable status in this order: execution (`5`),
credentials (`4`), output/export (`6`), workbook (`3`), then usage (`2`).

## 8. Distribution and installation

The application contains:

```text
NR Status.app/Contents/Helpers/nrstatus
```

`Contents/Helpers/nrstatus` is a symlink to the app's signed main executable.
The executable recognizes that invocation name and enters CLI mode before
initializing SwiftUI. It therefore has the exact same App Group,
Keychain-access-group, network entitlements, and code identity as the app
without attempting to provision a second standalone binary.

Settings > CLI provides:

- the currently resolved helper path;
- **Install Command Line Tool…**;
- **Reveal in Finder**;
- **Uninstall Symlink** when a managed installation exists.

Installation:

- offers writable directories already present in the current user's `PATH`,
  plus `~/.local/bin`;
- offers **Choose…** to add another writable directory to the list;
- defaults to `~/.local/bin`;
- creates `~/.local/bin` when selected and writes a symlink named `nrstatus`
  pointing into the current app bundle;
- refuses to replace an existing non-symlink file;
- may replace only a symlink previously installed by NR Status after showing
  the old and new targets;
- never edits shell startup files;
- explains how to add the selected directory to `PATH` when it is not present.

Moving the app, updating/replacing the app bundle, or losing the symlink does
not corrupt workbooks. The installation command can repair a managed stale
symlink.

## 9. Implementation boundaries

- Add a command-line entry-point mode to the existing signed macOS executable,
  exposed by a helper symlink inside the bundle.
- Reuse workbook parsing, dependency planning, execution, export serialization,
  and cache types. Do not duplicate parsers or result conversion.
- Refactor the run coordinator so export planning accepts a policy:
  interactive authorization for the app, existing-authorizations-only for the
  CLI.
- Keep `ResultExporter`'s UI save-panel/alert entry points separate from
  noninteractive serialization and authorized writes.
- Move only the settings/grants required by app and helper communication to
  shared App Group defaults; keep unrelated app preferences local.
- Do not invoke `open`, AppleScript, or the running app to execute a workbook;
  CLI mode executes the workbook in its own process.
- A later package-manager/Homebrew formula, profile overrides, JSON lines for
  run progress, and remote workbook sources are separate work.

## 10. Tests and acceptance criteria

Focused automated tests cover:

- command and option parsing, including `--`, missing values, unknown formats,
  invalid ordinal selection, exact-title selection, numeric-title precedence,
  and duplicate-title rejection;
- inspect output for every cell kind, result dependency, cache state, and
  recurring export state;
- inspection causing no query/network execution;
- full-run dependency order and independent work after a failure;
- full-run human and JSON summaries, including row/column/line/byte counts and
  per-cell cache/export outcomes;
- selected-cell runs refreshing only the required stale/missing dependencies;
- NRQL, SQL, Lua, and NerdGraph result extraction;
- default `json`/`txt` format selection, explicit data/image formats, and file
  extension inference;
- stdout containing no progress or diagnostics;
- binary PNG/PDF payloads and atomic file replacement;
- cache reads/writes obeying the existing Cache setting;
- recurring export authorization success, missing-grant failure, and the
  `--no-recurring-exports` override;
- failures producing no partial extracted result;
- exact exit statuses for usage, workbook, credential, execution, and export
  errors;
- Keychain/profile data being available to a signed helper and never appearing
  in output;
- install, repair, and refusal-to-overwrite behavior for PATH symlinks.

Manual acceptance uses a signed Debug build:

1. Install `nrstatus` from Settings and invoke `nrstatus --version`.
2. Inspect a workbook with human and JSON output.
3. Run a workbook and verify fresh cache entries and only previously authorized
   recurring exports.
4. Run a selected cell to stdout and to a CSV/JSON/image path.
5. Repeat with an unauthorized recurring export and confirm the CLI never
   presents a dialog.
6. Move or uninstall the app and verify the installation status remains
   explainable and repairable.

Build and test through the command line, then rebuild NR Status before
presenting the implementation for manual testing.
