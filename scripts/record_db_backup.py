#!/usr/bin/env python3
"""Back up/restore a Slowlight Local Data SQLite database without overwriting it.

Uses SQLite's consistent online backup API (including committed WAL changes).
The restore target is a NEW file for isolated verification, not the running app.
No business content is printed; verify compares graph integrity and row counts.
"""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
import tempfile
from pathlib import Path

TABLES = (
    "record_types", "record_sources", "output_records", "summary_records",
    "record_external_keys", "output_record_tags", "summary_record_tags",
    "record_links",
)

GRAPH_CHECK = """
WITH records AS (
  SELECT id,type_id,source_id,external_id,deleted_at,'output' AS kind FROM output_records
  UNION ALL
  SELECT id,type_id,source_id,external_id,deleted_at,'summary' FROM summary_records
), issues AS (
  SELECT 1 FROM records r LEFT JOIN record_types t
    ON t.id=r.type_id AND t.kind=r.kind WHERE t.id IS NULL
  UNION ALL SELECT 1 FROM records r LEFT JOIN record_sources s
    ON s.id=r.source_id WHERE r.source_id IS NOT NULL AND s.id IS NULL
  UNION ALL SELECT 1 FROM records r LEFT JOIN record_external_keys k
    ON k.source_id=r.source_id AND k.external_id=r.external_id
    AND k.kind=r.kind AND k.record_id=r.id
    AND (k.deleted_at IS NULL)=(r.deleted_at IS NULL)
    WHERE r.source_id IS NOT NULL AND k.record_id IS NULL
  UNION ALL SELECT 1 FROM record_external_keys k LEFT JOIN records r
    ON r.source_id=k.source_id AND r.external_id=k.external_id
    AND r.kind=k.kind AND r.id=k.record_id
    AND (k.deleted_at IS NULL)=(r.deleted_at IS NULL)
    WHERE r.id IS NULL
  UNION ALL SELECT 1 FROM output_record_tags l LEFT JOIN output_records r
    ON r.id=l.record_id LEFT JOIN tags t ON t.id=l.tag_id
    WHERE r.id IS NULL OR t.id IS NULL
  UNION ALL SELECT 1 FROM summary_record_tags l LEFT JOIN summary_records r
    ON r.id=l.record_id LEFT JOIN tags t ON t.id=l.tag_id
    WHERE r.id IS NULL OR t.id IS NULL
  UNION ALL SELECT 1 FROM record_links l LEFT JOIN records r
    ON r.kind=l.record_kind AND r.id=l.record_id WHERE r.id IS NULL
)
SELECT count(*) FROM issues
"""


def read_only(path: Path) -> sqlite3.Connection:
    if not path.is_file():
        raise ValueError("source database does not exist")
    db = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=10)
    db.execute("PRAGMA query_only=ON")
    return db


def verify(db: sqlite3.Connection) -> dict[str, int]:
    if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        raise ValueError("SQLite integrity check failed")
    if db.execute("PRAGMA foreign_key_check").fetchone() is not None:
        raise ValueError("SQLite foreign-key check failed")
    tables = {row[0] for row in db.execute(
        "SELECT name FROM sqlite_master WHERE type='table'")}
    if set(TABLES) - tables:
        raise ValueError("record tables missing; use an upgraded Local Data database")
    violations = db.execute(GRAPH_CHECK).fetchone()[0]
    if violations:
        raise ValueError(f"record graph integrity failed: {violations} violations")
    return {table: db.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
            for table in TABLES}


def check_file(path: Path) -> dict[str, int]:
    db = read_only(path)
    try:
        db.execute("BEGIN")
        return verify(db)
    finally:
        db.close()


def copy_verified(source: Path, destination: Path) -> dict[str, int]:
    if destination.exists() or destination.is_symlink():
        raise ValueError("destination already exists; refusing to overwrite")
    if not destination.parent.is_dir():
        raise ValueError("destination directory does not exist")
    # Stage on the same filesystem, then publish using a non-overwriting hard
    # link. Unsupported filesystems fail safely rather than replacing a file.
    fd, temp_name = tempfile.mkstemp(prefix=".slowlight-backup-", suffix=".db",
                                     dir=destination.parent)
    os.close(fd)
    temp = Path(temp_name)
    try:
        src = read_only(source)
        try:
            dest = sqlite3.connect(temp)
            try:
                src.backup(dest)
                if dest.execute('PRAGMA journal_mode=DELETE').fetchone()[0] != 'delete':
                    raise ValueError('could not publish standalone SQLite archive')
                counts = verify(dest)
                dest.commit()
            finally:
                dest.close()
        finally:
            src.close()
        os.link(temp, destination)
        return counts
    finally:
        temp.unlink(missing_ok=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("backup", "restore"):
        command = commands.add_parser(name)
        command.add_argument("source", type=Path)
        command.add_argument("destination", type=Path)
    command = commands.add_parser("verify")
    command.add_argument("source", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "verify":
            counts = check_file(args.source)
        else:
            counts = copy_verified(args.source, args.destination)
        print(json.dumps({"record_tables": counts, "integrity": "ok"}))
        return 0
    except (OSError, ValueError, sqlite3.Error) as exc:
        print(f"backup/restore rejected: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
