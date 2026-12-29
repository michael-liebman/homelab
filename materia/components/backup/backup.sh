#!/bin/sh
# Dumps Authelia state to /staging, then backs it up with restic. Runs in the backup container as root.
set -eu

SRC=/data/authelia
STAGING=/staging
OUT="$STAGING/authelia"
TMP="$OUT/.tmp"

# Leave the old dump in place if anything before the final mv fails.
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT

sqlite3 "$SRC/db.sqlite3" ".timeout 5000" ".backup '$TMP/db.sqlite3'"
[ "$(sqlite3 "$TMP/db.sqlite3" 'PRAGMA integrity_check;')" = "ok" ]
cp "$SRC/users.yml" "$TMP/users.yml"

chmod 0644 "$TMP/db.sqlite3" "$TMP/users.yml"
mv -f "$TMP/db.sqlite3" "$OUT/db.sqlite3"
mv -f "$TMP/users.yml" "$OUT/users.yml"
rm -rf "$TMP"
trap - EXIT

# Syncthing runs as 1000:101 and must be able to write its .stfolder in the shared root.
chown 1000:101 "$STAGING" "$OUT" "$OUT/db.sqlite3" "$OUT/users.yml"

export RESTIC_REPOSITORY="$(cat /run/secrets/restic_repository)"
export RESTIC_PASSWORD_FILE=/run/secrets/restic_password
restic backup --host svr01 --tag authelia "$OUT"
