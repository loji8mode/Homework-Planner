#!/usr/bin/env python3
"""Approve an installation code confirmed with its intended owner, or revoke a device."""
import argparse
import os
from pathlib import Path
import re
import sqlite3
import stat
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("pending", "approve", "revoke", "extend"))
    parser.add_argument("code", nargs="?")
    parser.add_argument("--database", type=Path,
                        default=Path("data/installations.sqlite"))
    args = parser.parse_args()
    if args.action == "pending" and args.code:
        parser.error("pending takes no code")
    if args.action != "pending" and not re.fullmatch(r"[0-9a-f]{12}|[0-9a-f]{32}", (args.code or "").lower()):
        parser.error("provide the installation code displayed by the app")
    info = args.database.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        parser.error("the installation database must be a private file owned by this user")

    now = int(time.time())
    until = now + 90 * 86400
    with sqlite3.connect(args.database.absolute().as_uri() + "?mode=rw", uri=True, timeout=2) as db:
        if args.action == "pending":
            for (installation,) in db.execute(
                "SELECT id FROM pending_installations WHERE expires>? ORDER BY expires", (now,)
            ):
                print(installation[:12].upper())
            return

        prefix = args.code.lower() + "%"
        db.execute("BEGIN IMMEDIATE")
        if args.action == "approve":
            pending = db.execute(
                "SELECT id,digest FROM pending_installations WHERE id LIKE ? AND expires>?", (prefix, now)
            ).fetchall()
            if len(pending) != 1:
                parser.error("the code must match exactly one live pending request")
            if db.execute("SELECT COUNT(*) FROM installations").fetchone()[0] >= 128:
                parser.error("the installation registry is full")
            installation, digest = pending[0]
            db.execute("INSERT INTO installations (id,digest,expires) VALUES (?,?,?)",
                       (installation, digest, until))
            db.execute("DELETE FROM pending_installations WHERE id=?", (installation,))
        else:
            installed = db.execute("SELECT id,revoked FROM installations WHERE id LIKE ?", (prefix,)).fetchall()
            if len(installed) != 1:
                parser.error("the code must match exactly one approved installation")
            installation, revoked = installed[0]
            if args.action == "revoke":
                db.execute("UPDATE installations SET revoked=1 WHERE id=?", (installation,))
            elif not revoked:
                db.execute("UPDATE installations SET expires=? WHERE id=?", (until, installation))
            else:
                parser.error("revoked installations cannot be extended")
    print("Installation updated.")


if __name__ == "__main__":
    main()
