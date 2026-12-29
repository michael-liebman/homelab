# Backups

## svr01 (Authelia and future apps)

Authelia runtime state is `/srv/authelia/data` on `svr01` (`db.sqlite3`, `users.yml`). Config lives in `materia/components/authelia`; secrets live in `materia/attributes/svr01.yml` (SOPS).

Daily at 03:30 (+ up to 15 min delay), `backup.timer` on `svr01` starts `backup.service`:

1. `backup.sh` dumps `db.sqlite3` with `sqlite3 .backup`, checks `PRAGMA integrity_check`, copies `users.yml`, and atomically replaces `/srv/backup/staging/authelia/{db.sqlite3,users.yml}`.
2. `restic backup --host svr01 --tag authelia /staging/authelia` pushes an encrypted snapshot to BorgBase (Restic REST repo `svr01`). Append-only is ON; the job never runs `forget` or `prune`.
3. Syncthing on `svr01` sends `/srv/backup/staging` (Send Only) to the home Syncthing instance (Receive Only) running on the Windows PC into a local folder covered by CrashPlan. This copy is for fast local restores and is not the backup of record.

Syncthing's sync port (`22000` TCP/UDP) on `svr01` is published only on the WireGuard address `172.16.0.1`, so the home device should use the static address `tcp://172.16.0.1:22000` rather than relying on discovery or relays.

The Syncthing GUI on `svr01` is published only on `127.0.0.1:8384` and reverse-proxied by Caddy at `https://syncthing-svr01.int.mliebman.com` on the WireGuard address `172.16.0.1`. That hostname must resolve to `172.16.0.1` for WireGuard peers. Set a Syncthing GUI username/password before exposing it to other WireGuard peers.

### Secrets

| Secret | Where |
|---|---|
| Restic repo URL + repo password | SOPS `components.backup.backup_restic_{repository,password}` (mounted as Podman secrets) and password manager |
| BorgBase account login (2FA) | Password manager only; never on `svr01`. Needed to toggle append-only or delete the repo. |
| Authelia storage encryption key | SOPS `components.authelia.authelia_storage_encryption_key`; required to read TOTP secrets in a restored DB |

Losing the Restic password makes the repository unrecoverable; BorgBase cannot reset it. The SOPS copy on `svr01` dies with `svr01`, so the password manager is the recovery copy.

### Check status

On `svr01`:

```bash
systemctl list-timers backup.timer
systemctl start backup.service
journalctl -u backup.service -n 50 --no-pager
```

From a trusted machine with Docker, with `RESTIC_REPOSITORY` and `RESTIC_PASSWORD` set in the environment:

```bash
docker run --rm --entrypoint restic -e RESTIC_REPOSITORY -e RESTIC_PASSWORD \
  ghcr.io/michael-liebman/homelab-backup:0.1.0 snapshots --host svr01
```

### Restore: quick path from the home copy

On the host running the home Syncthing container, the files are at `/var/backup/svr01/authelia/` (host path of `/var/syncthing-storage/backup/svr01/authelia`). Copy them over the existing files (in-place `cp` keeps the destination owner/mode; on a fresh host also `chown` them to match `/srv/authelia/data`):

```bash
scp /var/backup/svr01/authelia/db.sqlite3 /var/backup/svr01/authelia/users.yml root@svr01:/tmp/authelia-restore/
ssh root@svr01 'systemctl stop authelia.service && \
  cp /tmp/authelia-restore/db.sqlite3 /tmp/authelia-restore/users.yml /srv/authelia/data/ && \
  systemctl start authelia.service'
```

Then verify login at `https://auth.app.mliebman.com`.

### Restore: off-site repository

From a trusted machine with Docker, with `RESTIC_REPOSITORY` and `RESTIC_PASSWORD` set:

```bash
mkdir -p restore
docker run --rm --entrypoint restic -e RESTIC_REPOSITORY -e RESTIC_PASSWORD \
  -v "${PWD}/restore:/restore" ghcr.io/michael-liebman/homelab-backup:0.1.0 \
  restore latest --host svr01 --tag authelia --target /restore
```

The files land in `restore/staging/authelia/`. Check the dump:

```bash
docker run --rm --entrypoint sqlite3 -v "${PWD}/restore/staging/authelia:/d:ro" \
  ghcr.io/michael-liebman/homelab-backup:0.1.0 /d/db.sqlite3 'PRAGMA integrity_check;'
```

Expected `ok`. Then copy `db.sqlite3` and `users.yml` into `/srv/authelia/data` on `svr01` as above. On a replacement server, first deploy `svr01` from git + SOPS (`authelia` config/secrets are in the repo), then restore the two data files. A given snapshot can be selected with `restic snapshots --host svr01` and `restore <snapshot-id> --target /restore`.

### Prune (manual, only when storage grows)

Append-only blocks pruning from `svr01` by design. To clean up:

1. On `svr01`: `systemctl stop backup.timer` and wait for `systemctl is-active backup.service` to be `inactive`.
2. BorgBase panel: turn **off** append-only for repo `svr01`.
3. From a trusted machine with `RESTIC_REPOSITORY` and `RESTIC_PASSWORD` set:

   ```bash
   docker run --rm --entrypoint restic -e RESTIC_REPOSITORY -e RESTIC_PASSWORD \
     ghcr.io/michael-liebman/homelab-backup:0.1.0 \
     forget --host svr01 --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune
   docker run --rm --entrypoint restic -e RESTIC_REPOSITORY -e RESTIC_PASSWORD \
     ghcr.io/michael-liebman/homelab-backup:0.1.0 check
   ```

4. BorgBase panel: turn append-only back **on**.
5. On `svr01`: `systemctl start backup.timer`, then `systemctl start backup.service` and confirm a new snapshot with `journalctl` / `restic snapshots`.

### Quarterly restore drill

Once a quarter, restore the latest snapshot from BorgBase to a temp dir with the off-site restore command above and confirm `PRAGMA integrity_check` returns `ok`. This proves the repo and the password-manager copy of the password both still work. Also compare the home copy checksum to the restored dump.

### Adding an app on svr01

1. Add a read-only bind mount for the app's data directory to `backup.container.gotmpl`.
2. Extend `backup.sh`: dump into `$STAGING/<app>` using the same temp-dir, validation, atomic `mv` and `chown 1000:101` pattern, then run `restic backup --host svr01 --tag <app> "$STAGING/<app>"`. Non-SQLite services need their own consistent dump command. Add a fixture to `tests/backup/test-backup.sh`.
3. Syncthing and the BorgBase repo need no change: the staging root is shared and snapshots are tagged per app.
4. Add another host later as its own BorgBase Restic repository with the same component pattern, so pruning/retention stay per-host.
