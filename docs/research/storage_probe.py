"""Design probe, not production storage. Uses disposable temporary databases.

Run: python3 docs/research/storage_probe.py
Checks process-kill transaction recovery, UTF-16 edit coordinates, FTS limitations,
and a small synthetic persistence workload. Does NOT simulate power failure.
"""
import ctypes
import json
import os
import platform
import random
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def connect(path):
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=FULL")
    db.execute("PRAGMA fullfsync=ON")
    db.execute("PRAGMA wal_autocheckpoint=0")
    return db


def child(path):
    db = connect(path)
    db.execute("CREATE TABLE edits(rev INTEGER PRIMARY KEY, body TEXT)")
    for rev in range(1, 21):
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT INTO edits VALUES (?,?)", (rev, "草稿🙂" * rev))
        db.execute("COMMIT")
    print("ACK 20", flush=True)
    db.execute("BEGIN IMMEDIATE")
    db.execute("INSERT INTO edits VALUES (21,'uncommitted')")
    print("IN_TRANSACTION", flush=True)
    time.sleep(30)


def crash_probe(root):
    path = str(root / "crash.sqlite")
    process = subprocess.Popen(
        [sys.executable, __file__, "--child", path],
        stdout=subprocess.PIPE, text=True,
    )
    try:
        assert process.stdout.readline().strip() == "ACK 20"
        assert process.stdout.readline().strip() == "IN_TRANSACTION"
        process.kill()
        process.wait(timeout=5)
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
    db = connect(path)
    rows = db.execute("SELECT rev,body FROM edits ORDER BY rev").fetchall()
    assert rows == [(i, "草稿🙂" * i) for i in range(1, 21)]
    integrity = db.execute("PRAGMA integrity_check").fetchone()[0]
    assert integrity == "ok"
    db.close()
    return {"acknowledged_revision": 20, "recovered_revision": rows[-1][0],
            "uncommitted_revision_absent": True, "integrity_check": integrity}


def utf16_probe():
    rng = random.Random(20260929)
    text = "中文🙂e\u0301\r\n👩‍💻"
    replay = text.encode("utf-16-le")
    inserts = ["", "中", "🙂", "👩‍💻", "e\u0301", "\r\n", "abc"]
    for _ in range(2000):
        a = rng.randrange(len(text) + 1)
        b = rng.randrange(a, len(text) + 1)
        replacement = rng.choice(inserts)
        location = len(text[:a].encode("utf-16-le")) // 2
        length = len(text[a:b].encode("utf-16-le")) // 2
        replay = replay[:location * 2] + replacement.encode("utf-16-le") + replay[(location + length) * 2:]
        text = text[:a] + replacement + text[b:]
        assert replay.decode("utf-16-le") == text
    return {"random_edits": 2000, "passed": True,
            "limit": "Tests coordinate arithmetic, not AppKit IME or grapheme selection."}


def fts_probe():
    db = sqlite3.connect(":memory:")
    db.execute("CREATE VIRTUAL TABLE tri USING fts5(body, tokenize='trigram')")
    db.execute("INSERT INTO tri VALUES ('保存草稿内容 abc_def')")
    result = {q: db.execute("SELECT count(*) FROM tri WHERE tri MATCH ?", (q,)).fetchone()[0]
              for q in ["保存", "保存草", "abc"]}
    assert result == {"保存": 0, "保存草": 1, "abc": 1}
    db.close()
    return result


def benchmark(root, mode):
    path = root / (mode + ".sqlite")
    db = connect(path)
    db.execute("CREATE TABLE snapshot(id INTEGER PRIMARY KEY, body BLOB)")
    db.execute("CREATE TABLE edits(rev INTEGER PRIMARY KEY, body BLOB)")
    initial = b"a" * (1024 * 1024)
    db.execute("INSERT INTO snapshot VALUES (1,?)", (initial,))
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    body = initial
    samples = []
    for rev in range(1, 101):
        body += b"x" * 128
        started = time.perf_counter()
        db.execute("BEGIN IMMEDIATE")
        if mode == "whole_snapshot":
            db.execute("UPDATE snapshot SET body=? WHERE id=1", (body,))
        else:
            db.execute("INSERT INTO edits VALUES (?,?)", (rev, b"x" * 128))
        db.execute("COMMIT")
        samples.append((time.perf_counter() - started) * 1000)
    result = {"commits": 100, "initial_bytes": len(initial), "bytes_per_edit": 128,
              "median_ms": round(statistics.median(samples), 3),
              "p95_ms": round(sorted(samples)[94], 3),
              "wal_bytes_before_checkpoint": Path(str(path) + "-wal").stat().st_size}
    db.close()
    return result


def main():
    system_sqlite = ctypes.CDLL("/usr/lib/libsqlite3.dylib")
    system_sqlite.sqlite3_libversion.restype = ctypes.c_char_p
    with tempfile.TemporaryDirectory(prefix="meridian-design-") as temp:
        root = Path(temp)
        result = {
            "date": "2026-09-29", "os": platform.platform(),
            "python": platform.python_version(), "python_sqlite": sqlite3.sqlite_version,
            "system_sqlite": system_sqlite.sqlite3_libversion().decode(),
            "crash_recovery": crash_probe(root), "utf16": utf16_probe(),
            "fts_trigram": fts_probe(),
            "benchmark": {mode: benchmark(root, mode) for mode in ["whole_snapshot", "append_edits"]},
            "limitations": ["Python SQLite differs from system SQLite used by planned app.",
                            "Synthetic single-run timings are not application performance promises.",
                            "SIGKILL is not a power-loss test; fullfsync pragma is not hardware proof.",
                            "WAL sizes are observed file sizes, not physical SSD write counts."],
        }
        print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--child":
        child(sys.argv[2])
    else:
        main()
