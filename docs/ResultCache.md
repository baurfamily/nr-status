# Workbook result cache

Caching lets a saved workbook restore its last successful results without
rerunning NRQL, Lua, SQL, or GraphQL cells.

Enable it in **Settings > Cache**. It is off by default because cached files
contain data returned by queries.

## Location

By default, a workbook named `My Workbook.nrmd` stores one cache per cell in:

```text
.My Workbook.cache/
```

The folder is next to the workbook and hidden on macOS. Alternatively, Settings
can choose a dedicated cache root. Same-named workbooks in different folders get
separate cache directories.

## Behavior

- Only successful results are cached.
- A failed run records the error alongside the last successful cache.
- Reopened cells show a disk icon and their previous result. Hover or activate
  it to see the relative snapshot age, exact timestamp, and stale reason.
- Opening a workbook does not rerun queries automatically.
- Editing a cell changes its cache identity, so an old result is not restored.
- Run the cell to refresh and replace its cache.

SQL cells preserve their columnar table data in the cache. Chart conversion
happens only if a chart is selected.

## Clearing

**Clear Results** removes in-memory results only. Use **Clear Disk Cache** in the
document toolbar to remove this workbook's saved cache, or **Settings > Cache >
Clear All Cached Results** for all tracked caches.

Cache files are not included in `.nrmd` exports.

The cache is derived internal data, separate from an explicit result export.
The same compact disk popover also reports recurring saved-file status without
revealing its local authorization bookmark. Use **Reveal in Finder** there only
when you want to locate the user-created CSV, TSV, or TXT artifact.
