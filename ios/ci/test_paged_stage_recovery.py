"""Fault-inject isolated copies using the native adapter’s SQLite SQL, not Swift."""
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import test_paged_stage_sql as stage

ANCHOR=stage.query("SELECT 1 FROM revision WHERE serial=1 AND source=")
SNAP=stage.query("BEGIN DEFERRED")
QUERY_ONLY=stage.query("PRAGMA query_only=ON")
DATA=[b'first',b'cold-not-loaded',b'last']

def recovery(path):
    db=sqlite3.connect(path.resolve().as_uri()+'?mode=rw',uri=True,isolation_level=None,timeout=0)
    db.execute(QUERY_ONLY)
    return db

def fetch(db,anchor):
    db.execute(SNAP)
    try:
        if not db.execute(ANCHOR,(anchor,)).fetchone(): raise ValueError("changed")
        row=db.execute(stage.LATEST).fetchone()
        all_pages=stage.read(db,row)
        db.execute(stage.COMMIT)
        return row,all_pages
    except Exception:
        db.rollback()
        raise

def hot_writer(path):
    db=stage.connect(path)
    db.execute("PRAGMA cache_size=4")
    db.execute("PRAGMA cache_spill=ON")
    db.execute(stage.BEGIN)
    db.execute("UPDATE chunk SET payload=? WHERE key=?",(b'-'*14,stage.digest(DATA[1])))
    for i in range(96):
        blob=i.to_bytes(4,"little")+b'x'*(8192-4)
        db.execute(stage.PUT,(stage.digest(blob),blob))
    os._exit(83)

class ArchiveCases(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.p=Path(self.tmp.name)/"synthetic.sqlite"
        self.w=stage.connect(self.p)
        self.old=stage.commit(self.w,DATA,None)
    def tearDown(self):
        if self.w is not None: self.w.close()
        self.tmp.cleanup()
    def test_existing_only_and_queryonly(self):
        missing=self.p.parent/'absent.sqlite'
        with self.assertRaises(sqlite3.OperationalError): recovery(missing)
        self.assertFalse(missing.exists())
        db=recovery(self.p)
        try:
            with self.assertRaises(sqlite3.OperationalError): db.execute("DELETE FROM chunk")
            self.assertEqual(fetch(db,self.old[2]),(self.old,DATA))
        finally: db.close()
    def test_changed_canonical_is_not_replaced_by_latest(self):
        latest=stage.commit(self.w,[b'changed']+DATA[1:],self.old)
        db=recovery(self.p)
        try:
            with self.assertRaises(ValueError): fetch(db,latest[2])
            self.assertNotEqual(latest,self.old)
            self.assertEqual(fetch(db,self.old[2])[0],latest)
        finally: db.close()
    def test_missing_cold_page_yields_no_snapshot(self):
        self.w.execute("DELETE FROM chunk WHERE key=?",(stage.digest(DATA[1]),))
        db=recovery(self.p)
        try:
            with self.assertRaises(TypeError): fetch(db,self.old[2])
        finally: db.close()
    def test_same_length_corrupt_cold_page_yields_no_snapshot(self):
        self.w.execute("UPDATE chunk SET payload=? WHERE key=?",(b'x'*len(DATA[1]),stage.digest(DATA[1])))
        db=recovery(self.p)
        try:
            with self.assertRaises(AssertionError): fetch(db,self.old[2])
        finally: db.close()
    def test_exclusive_writer_returns_no_candidate(self):
        self.w.execute("BEGIN EXCLUSIVE")
        db=recovery(self.p)
        try:
            with self.assertRaises(sqlite3.OperationalError): fetch(db,self.old[2])
        finally: db.close(); self.w.rollback()
    def test_snapshot_pins_entire_read(self):
        db=recovery(self.p)
        try:
            db.execute(SNAP)
            self.assertEqual(db.execute(ANCHOR,(self.old[2],)).fetchone(),(1,))
            self.w.execute("PRAGMA busy_timeout=0")
            self.w.execute(stage.BEGIN)
            self.w.execute(stage.APPEND,(self.old[1],self.old[2]))
            with self.assertRaises(sqlite3.OperationalError): self.w.execute(stage.COMMIT)
            self.assertEqual(db.execute(stage.LATEST).fetchone(),self.old)
            self.assertEqual(stage.read(db,self.old),DATA)
            db.execute(stage.COMMIT)
            self.w.execute(stage.COMMIT)
            self.assertNotEqual(fetch(db,self.old[2])[0][0],self.old[0])
        finally: db.close()
    def test_actual_hot_journal_reopens_with_noncreating_readwrite_handle(self):
        self.w.close(); self.w=None
        rc=subprocess.run([sys.executable,__file__,'hot',str(self.p)],check=False).returncode
        self.assertEqual(rc,83)
        j=Path(str(self.p)+'-journal')
        self.assertEqual(j.read_bytes()[:8],bytes.fromhex('d9d505f920a163d7'))
        db=recovery(self.p)
        try:
            self.assertEqual(fetch(db,self.old[2]),(self.old,DATA))
            self.assertEqual(db.execute("PRAGMA integrity_check").fetchone(),('ok',))
        finally: db.close()
if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == 'hot':
        hot_writer(Path(sys.argv[2]))
    else:
        unittest.main()
