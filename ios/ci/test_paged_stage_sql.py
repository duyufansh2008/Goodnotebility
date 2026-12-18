"""Noncompiling SQLite contract tests. These run the Swift adapter's SQL, not its PencilKit code."""
import hashlib
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / "MilesWrite/Storage/NotebookChunkLab.swift").read_text()
SQL = re.findall(r'"([^"\n]+)"', SOURCE)


def query(prefix):
    return next(s for s in SQL if s.startswith(prefix))


FLAGS = query("PRAGMA journal_mode=DELETE")
SCHEMA = query("CREATE TABLE IF NOT EXISTS chunk(")
PUT = query("INSERT INTO chunk VALUES")
APPEND = query("INSERT INTO revision(manifest,source)")
LATEST = query("SELECT serial,manifest,source FROM revision ORDER BY serial DESC LIMIT 1")
PINNED = query("SELECT 1 FROM revision WHERE serial=?")
BEGIN = query("BEGIN IMMEDIATE")
COMMIT = query("COMMIT")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def connect(path):
    db = sqlite3.connect(path, isolation_level=None)
    db.executescript(FLAGS)
    db.executescript(SCHEMA)
    return db


def commit(db, pages, expected, stop=None):
    """Use native SQL within the same transaction boundaries as PagedRevisionStage."""
    db.execute(BEGIN)
    try:
        prior = db.execute(LATEST).fetchone()
        if prior != expected:
            raise ValueError("stale receipt")
        if stop == "before_payload":
            os._exit(82)
        keys = []
        for p in pages:
            h = digest(p)
            if not db.execute(query("SELECT length(payload) FROM chunk"), (h,)).fetchone():
                db.execute(PUT, (h, p))
            keys.append(h)
        head = " ".join(keys).encode()
        h = digest(head)
        if not db.execute(query("SELECT length(payload) FROM chunk"), (h,)).fetchone():
            db.execute(PUT, (h, head))
        if stop == "after_payload":
            os._exit(82)
        db.execute(APPEND, (h, digest(head)))
        if stop == "after_revision":
            os._exit(82)
        db.execute(COMMIT)
        if stop == "after_commit":
            os._exit(82)
    except Exception:
        db.rollback()
        raise
    return db.execute(LATEST).fetchone()


def read(db, row):
    assert db.execute(PINNED, row).fetchone() == (1,)
    def get(key):
        data, = db.execute(query("SELECT payload FROM chunk WHERE key=?"), (key,)).fetchone()
        assert digest(data) == key
        return data
    return [get(k) for k in get(row[1]).decode().split()]


def child(path, fault):
    with connect(path) as db:
        old = db.execute(LATEST).fetchone()
        commit(db, [b"cold", b"one edited", b"two edited"], old, fault)


class StageSQL(unittest.TestCase):
    before = [b"cold", b"one", b"two"]
    after = [b"cold", b"one edited", b"two edited"]

    def crash(self, point, committed):
        with tempfile.TemporaryDirectory() as folder:
            path = str(Path(folder) / "synthetic.sqlite")
            db = connect(path)
            old = commit(db, self.before, None)
            db.close()
            self.assertEqual(subprocess.run([sys.executable, __file__, path, point], check=False).returncode, 82)
            db = connect(path)
            try:
                now = db.execute(LATEST).fetchone()
                self.assertEqual(read(db, now), self.after if committed else self.before)
                self.assertEqual(read(db, old), self.before)
                self.assertEqual(db.execute("SELECT COUNT(*) FROM revision").fetchone()[0], 2 if committed else 1)
                self.assertEqual(db.execute("SELECT COUNT(*) FROM chunk").fetchone()[0], 7 if committed else 4)
                self.assertEqual(db.execute("PRAGMA integrity_check").fetchone(), ("ok",))
            finally:
                db.close()

    def test_stop_before_any_write(self): self.crash("before_payload", False)
    def test_stop_after_page_writes(self): self.crash("after_payload", False)
    def test_stop_after_root_insert(self): self.crash("after_revision", False)
    def test_stop_after_commit(self): self.crash("after_commit", True)

    def test_stale_writer_and_aba(self):
        with tempfile.TemporaryDirectory() as folder:
            db = connect(str(Path(folder) / "synthetic.sqlite"))
            try:
                a = commit(db, self.before, None)
                b = commit(db, self.after, a)
                with self.assertRaises(ValueError):
                    commit(db, [b"stale overwrite"], a)
                again = commit(db, self.before, b)
                self.assertEqual(a[1:], again[1:])
                self.assertNotEqual(a[0], again[0])
                with self.assertRaises(ValueError):
                    commit(db, [b"ABA overwrite"], a)
                self.assertEqual(read(db, b), self.after)
                self.assertIsNone(db.execute(PINNED, (b[0], a[1], b[2])).fetchone())
            finally:
                db.close()


if __name__ == "__main__":
    if len(sys.argv) == 3:
        child(*sys.argv[1:])
    else:
        unittest.main()
