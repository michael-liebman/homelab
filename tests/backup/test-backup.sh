#!/bin/sh
# Runs inside the homelab-backup image (root). Stubs restic and uses /data, /staging, /run/secrets.
set -eu

REPO=${REPO:-/repo}
SCRIPT="$REPO/materia/components/backup/backup.sh"
BIN=/tmp/test-bin

rm -rf /data /staging /run/secrets "$BIN" /tmp/restic.args /tmp/restic.env
mkdir -p /data/authelia /staging /run/secrets "$BIN"

cat > "$BIN/restic" <<'EOF'
#!/bin/sh
echo "$@" > /tmp/restic.args
echo "$RESTIC_REPOSITORY|$RESTIC_PASSWORD_FILE" > /tmp/restic.env
EOF
chmod +x "$BIN/restic"
export PATH="$BIN:$PATH"

printf 'rest:https://test@example.invalid/repo\n' > /run/secrets/restic_repository
printf 'test-password\n' > /run/secrets/restic_password
sqlite3 /data/authelia/db.sqlite3 \
  "PRAGMA journal_mode=WAL; CREATE TABLE t (v TEXT); INSERT INTO t VALUES ('one');" >/dev/null
printf 'users: {}\n' > /data/authelia/users.yml

sh "$SCRIPT"

[ "$(sqlite3 /staging/authelia/db.sqlite3 'PRAGMA integrity_check;')" = "ok" ]
cmp /data/authelia/users.yml /staging/authelia/users.yml
grep -qxF 'backup --host svr01 --tag authelia /staging/authelia' /tmp/restic.args
grep -qxF 'rest:https://test@example.invalid/repo|/run/secrets/restic_password' /tmp/restic.env
[ ! -e /staging/authelia/.tmp ]

# A failed dump must leave the previous good dump untouched and must not call restic.
before=$(sha256sum /staging/authelia/db.sqlite3)
rm /tmp/restic.args
rm /data/authelia/users.yml
if sh "$SCRIPT" 2>/dev/null; then
  echo "expected failure without users.yml" >&2
  exit 1
fi
[ "$before" = "$(sha256sum /staging/authelia/db.sqlite3)" ]
[ ! -e /tmp/restic.args ]
[ ! -e /staging/authelia/.tmp ]

echo "backup.sh tests passed"
