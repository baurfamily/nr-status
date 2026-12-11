# Workbook result cache — Spec (approved)

## Goal

Persist the last successful result for each runnable workbook cell so a saved
workbook can reopen quickly and render its previous tables/charts without network
or file queries. Cache data is an optimization and never becomes part of the
`.nrmd` source document.

## Decisions

- Settings: caching is off by default and explicitly enabled.
- Location: a hidden sibling folder by default, plus an optional dedicated cache
  directory configured by the user.
- Restore: load cached results automatically on workbook open, mark them cached,
  and never rerun queries automatically.
- Identity: ordinal + canonical cell source/configuration hash in v1; stable
  document-level cell IDs are deferred.
- Privacy: never cache API keys, database credentials, Keychain contents, or
  effective secret configuration. Store only returned data and non-secret
  execution metadata.
- Lifecycle: keep the last successful result per current cell; remove orphan files
  during cache maintenance; expose Clear Cache.

## 1. User settings

Add a **Cache** tab in Settings:

- **Cache workbook results** (off by default).
- **Location**:
  - **Next to workbook** (default): hidden folder `.My Workbook.cache`.
  - **Dedicated directory**: user-selectable folder.
- **Reveal selected cache directory** action.
- **Clear all caches** action with confirmation.
- Display current cache size and workbook count when available.

For dedicated storage, use a stable document key based on the workbook's
standardized file path. Directory names are human-readable plus a short hash:

```text
<Cache Root>/My Workbook.<short-path-hash>.cache/
```

This avoids collisions between two same-named workbooks. Settings never store a
security-scoped bookmark for arbitrary sibling folders because they are derived
from the workbook the user already opened.

## 2. Cache folder layout

Sibling example:

```text
My Workbook.nrmd
.My Workbook.cache/
  manifest.json
  0001-<source-hash>.cache
  0002-<source-hash>.cache
```

- One file per runnable cell.
- `0001` is the one-based ordinal among code cells (not Markdown/config cells).
- `<source-hash>` is SHA-256 of the canonical stored cell source plus
  `cell_config`, truncated for the filename.
- Each cache file is content-addressed by source hash and belongs to the
  workbook path; it is not read from a different workbook.
- A manifest records format version, workbook path/name, creation/update times,
  app version, and entries for the current/last-known cells.

## 3. Cache file contents

Each cache file is versioned and contains:

- Cache schema version.
- Cell ordinal and source hash.
- Cell kind (`nrql`, `lua`, `sql`, `nerdgraph`).
- Successful state kind (`tabular`, `sql-columnar`, `json`, `console`).
- Result data.
- Non-secret display metadata:
  - effective chart/view `format`.
  - column order and SQL facets.
  - executed timestamp.
  - maybe a stale reason calculated at load time.
- Non-secret execution fingerprint:
  - executed query/script hash.
  - connection snapshot with API key **name**, host, and account IDs only.
  - document configuration snapshot excluding reserved secret values.
- No API key secret, database password, SQL `SECRET`, Keychain item, process
  environment, or raw credential-bearing error.

Payload format:

- v1 uses compact JSON with atomic replacement and optional gzip for larger
  payloads.
- Columnar SQL results serialize directly as column names + columns, avoiding
  conversion to NRQL row objects.
- NRQL/Lua chart results serialize the existing `NrdbResultContainer` shape.
- Nerdgraph JSON uses `JSONValue`.
- Console text stores the last successful printed output.

## 4. When cache files are written

- After a cell transitions to any successful state, schedule one debounced cache
  write for that cell.
- A later successful result atomically replaces the prior file for that cell.
- A failed run records the error while preserving the last successful cache.
- Clear-results clears memory only; it does not delete disk caches unless the
  user chooses the separate Clear Cache command.
- Saving a workbook triggers manifest update and orphan cleanup.
- Cache I/O runs off the main actor; UI state is never blocked.

## 5. Restore behavior

When a saved workbook opens:

1. Resolve its cache location.
2. Read and validate `manifest.json`.
3. For each runnable cell, find the exact ordinal + source hash entry.
4. Decode the payload and restore a result into the cell without executing it.
5. Mark the state as **Cached** with the original execution time.
6. Leave normal dependency/stale logic active.

No automatic query, file read, or SQL execution occurs during cache restore.

UI:

- Header/result area: `Cached · <time>` badge.
- If source/configuration is unchanged, call it “Cached”.
- If dependencies/connection/document config have changed, call it “Cached · Out of date”.
- The first user Run executes normally and replaces memory/cache with fresh data.
- Missing, corrupt, incompatible, or unreadable cache files are ignored; the
  workbook remains usable and the error is not shown as a query failure.

## 6. Invalidation and stale behavior

A cache matches only when:

- Cache schema version is supported.
- Workbook cache manifest accepts the path/name.
- Cell ordinal, kind, and source hash match.
- Payload checksum is valid.

A matching cache can still be logically stale because external data, local files,
or connection state changed. This is valid: cached display is a snapshot, not a
promise of freshness.

Existing staleness logic marks:

- cell source/config edits,
- document configuration changes,
- connection changes,
- upstream cell changes,
- local SQL source-file modification when detectable.

An edited cell gets no old result restored under its new hash. The prior orphan
file remains until maintenance then is removed.

## 7. Local file change tracking

For SQL reads in v1:

- Record referenced sibling file URLs and file modification dates after a
  successful run.
- A cache restored for `SELECT * FROM 'data.csv'` is marked out of date if that
  file's modification date or size changed.
- Globs record matched files.
- If a file is absent on reopen, the cached table still renders, but its status
  says the source is unavailable.
- No broad filesystem watcher is required initially.

## 8. Clear and maintenance

Per workbook:

- Header cell actions: **Clear Results** already clears memory.
- Add **Clear Cached Results** to cell actions/document actions.
- Clear cached results removes manifest entries/files but does not edit the
  workbook.

Global:

- Settings **Clear all caches**.
- Opportunistically delete orphan cell files not referenced by the current
  manifest.
- Do not delete the entire cache folder while it is being written.
- Corrupt files are quarantined/removed individually, not treated as source
  document errors.

## 9. Privacy and filesystem safety

- Cache must be disabled for unsaved documents without a source directory.
- Sibling cache path stays next to the opened workbook and never allows `..`.
- Dedicated cache folders cannot overlap a workbook file path; they remain a
  normal directory owned by the app user's account.
- Permissions preserve user privacy where supported by macOS; files/folders are
  created with restrictive defaults.
- Cache folders are not added to the `.nrmd`.
- Cache contents can contain query-returned sensitive data. Settings explain
  that enabling the cache writes results to disk and lists the chosen location.
- Widgets continue to use their existing App Group output cache; workbook cache
  is not a widget data dependency in v1.

## 10. Memory offload

The disk cache also becomes the basis for future result eviction:

- A retained `CacheEntry` can release its in-memory `NrdbResultContainer`,
  `SQLResult`, or JSON graph.
- On cell interaction, reload only that cell's cache file.
- Dependencies receive rehydrated data without rerunning upstream queries.
- Evicted state remains clearly labeled and preserves exact prior results.

Memory-pressure eviction is deferred to a follow-up spec after file-cache
restore is stable. It must never evict the only copy before its atomic cache
write completes.

## 11. Tests

- Settings off: no filesystem writes and no restore.
- Sibling `.Name.cache` path derivation for names with punctuation/spaces.
- Dedicated path collision handling.
- Atomic write interruption leaves prior successful cache intact.
- Manifest/source-hash miss does not restore an edited cell.
- Move/duplicate ordinal limitations are documented and tested.
- NRQL, Lua, SQL columnar, Nerdgraph JSON, and console restore round-trip.
- Failed runs retain last successful cache.
- Clear Results does not delete cache; Clear Cached Results does.
- Credentials/secrets absent from serialized payload.
- Changed/deleted SQL source file marks cache stale.
- Corrupt manifest/payload is ignored safely.
- Large cache writes do not block the main actor.
- Reopen then render table/chart requires zero execution calls.

## 12. Documentation

- Add a Settings cache guide.
- Update file format/reference docs to clarify `.cache` folders are derived
  artifacts and are not workbook source.
- Update SQL docs with source-file change detection and offline restore.
