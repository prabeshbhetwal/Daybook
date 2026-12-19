# Portable Daybook export

A portable export is a local folder Daybook writes on this Mac. Nothing in
this path uploads, syncs, or sends the folder anywhere.

## Folder layout

An export is either:

- a dated snapshot under `Daybook Backups/`, made by **Back Up Now**, the
  schedule, or **Export Current Data…**, or
- a `Daybook Export …` folder made by **Export Backup…**.

Each current snapshot contains:

| Name | Role |
|---|---|
| `backup-manifest.json` | Format `daybook-backup-manifest`, version `1`, creation time, and one SHA-256 record per payload file |
| `preferences.plist` | App preferences copied as a file; never applied by preview, recovery, or export |
| history files | Regular files from the data folder, such as `sessions.json` |

The reserved root name `backup-manifest.json` is not listed inside itself.
Finder metadata named `.DS_Store` is ignored when hashes are written, read,
and copied. New snapshots of current data exclude this Mac’s sharing
identities, folder bookmarks and pending and undo receipts. Keep older
backups private. Exporting an existing backup preserves its payload.

## Manifest

```json
{
  "createdAt": "2026-12-20T00:00:00Z",
  "files": [
    { "bytes": 2, "path": "sessions.json", "sha256": "…" }
  ],
  "format": "daybook-backup-manifest",
  "version": 1
}
```

Paths are relative POSIX paths. Absolute paths, `..`, symbolic links, and
paths that leave the folder are refused.

## Preview, recovery, export

- **Preview** reads a chosen folder and reports intact, legacy,
  unrecognized, unsupported, tampered, partial, corrupt, unsafe, or
  unreadable. It does not write the folder or change live preferences.
- **Recovery** copies an intact snapshot into an empty folder outside the
  live data folder. Daybook checks a private staging copy before moving files
  into place. If the destination changes during recovery, some files may
  already have been copied. Keep that folder for inspection and retry in a new
  empty folder. Current Daybook data stays where it is.
- **Export** copies an intact or pre-manifest Daybook backup, or writes a
  new hashed snapshot of current data. An unrelated folder is not treated
  as a legacy backup. A newer manifest version is not recovered or exported.

A snapshot made before hashes existed can be previewed and exported when it
holds recognizable Daybook files. It is not recovered.
