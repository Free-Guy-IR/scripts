# Where this fork differs from PasarGuard/scripts

Upstream is `PasarGuard/scripts`. The fork last merged upstream `main` at `bba95f2` (2026-10-10, #35, #36 and #37).
Since then it has squash-ported #42 (`21f64e4`, release v0.1.10) as 9cd2d22, whose
`tests/unit_compose_templates.sh` is copied without upstream's comments, and #45 (`ffc9df4`, release v0.1.11) with
the restore change described under "MySQL and MariaDB buffer pool size", and #41 (`4d481a8`, release v0.1.10)
with the changes described under "pg-node `--dev` and image switching on update".

`parity/ledger.tsv` holds a decision for every upstream item the fork has not merged: single commits, other
branches, release tags, and open pull requests. Each decision is pinned to that item's current SHA. A `deferred`
decision must end its reason with `until:YYYY-MM-DD`, at most 30 days ahead; the check fails once that date has
passed, so a deferral is decided again at least every 30 days instead of keeping the check green forever.

`.github/workflows/upstream-parity.yml` runs `tools/check-upstream-parity.sh` daily and on every push. The check
fails when upstream has a commit, branch, release tag or open pull request that is neither in the fork's history
nor in the ledger at its current SHA.

The check trusts nothing it did not see itself:

- It compares every local `refs/remotes/upstream/*` and `refs/upstream-tags/*` ref with `git ls-remote`, so a
  partial fetch (`git fetch upstream main`), a stale fetch or an unpruned ref fails and prints the fetch command.
- Without `OPEN_PRS_FILE` it lists the open pull requests from the GitHub API itself, reads every page, and fails
  when the API is unreachable or answers with anything but a list. The output says where the list came from.
  `OPEN_PRS_FILE` exists for the tests; a parity claim must come from a run without it.
- The pull request list must be well formed (a number, a tab and a 40-character SHA per line) and, when given as a
  file, a regular file, so `OPEN_PRS_FILE=/dev/null` fails. An empty list fails unless `PARITY_ALLOW_NO_OPEN_PRS=true`
  waives it, and the output then says it was waived.
- The upstream remote must be `github.com/PasarGuard/scripts` (any GitHub URL form, any letter case), so a mirror
  or the fork itself fails. `UPSTREAM_GITHUB_REPO` cannot point the pull request check at another repository.
  `PARITY_EXPECTED_UPSTREAM` overrides the expected upstream for the tests, and the output says so.

To check parity from a local clone:

```
git fetch --prune --no-tags upstream '+refs/heads/*:refs/remotes/upstream/*' '+refs/tags/*:refs/upstream-tags/*'
bash tools/check-upstream-parity.sh
```

This file lists every upstream-owned file the fork changes, and why.

## Repository and image names

These files point at the fork's own repositories and images:

| Files | What changes |
|---|---|
| `pasarguard.sh`, `pg-node.sh`, `install_core.sh` | `Free-Guy-IR/scripts`, `Free-Guy-IR/panel` and `Free-Guy-IR/node` |
| `lib/common.sh` | `Free-Guy-IR/scripts` |
| `iran-sanction/*.sh` and their READMEs | the same repositories |
| `docker-compose/*.yml` | the `ghcr.io/free-guy-ir/panel` and `ghcr.io/free-guy-ir/node` images |
| `README.md`, `docs/offline-and-sanctions.md` | the fork's install URLs, releases and panel image |
| `tests/unit_pasarguard.sh` | the image name it expects |
| the two standalone release workflows | fetch the fork's panel and node `.env.example` and compose file |

Specific changes in `pasarguard.sh`:

- `list_pasarguard_app_services` also recognises `ghcr.io/free-guy-ir/panel`, so backup and restore stop and
  start the fork's panel (ba26802).
- `resolve_remote_commit_sha` defaults to `Free-Guy-IR/scripts` in `lib/common.sh` and `install_core.sh`.

## Fork features

- **Subscription page install:** `pasarguard.sh install --sub-template` runs `install_subscription_template` to
  install the subscription page.
- **Host devices and L2TP:** `pg-node.sh` gets `l2tp-enable` and `prepare_host_devices`, which set up TUN, PPP
  and IP forwarding for the OpenVPN and L2TP cores (086c0a6). Tests for them are in `tests/unit_pgnode.sh`.

## Upstream pull request #25, "Harden node-serviced updates"

**Status:** open and unmerged upstream. The fork squash-ported it from head `4c54ca1` as f32806d. It adds about
1,400 lines to `pg-node.sh`, and changes `lib/common.sh`, `lib/github.sh`, `tests/run_all.sh`,
`tests/unit_lib_common.sh`, `tests/unit_lib_github.sh` and `tests/unit_pgnode.sh`. It also adds
`tests/test_node_service_transaction_guard.sh` and `tests/test_node_service_readiness_tls.sh`.

**What it does:** it verifies the downloaded node-serviced archive against the release's `checksums.txt`, swaps
the binary in atomically, and rolls back after a failed restart or readiness check.

**How the fork's copy differs from the pull request:**

| Commit | Change |
|---|---|
| 2cf37a6 | The systemd unit is written with mode 644. The pull request left it at 600 because of `umask 077`. |
| f4e8aa1 | `service-update` and the uninstall probe skip the update lock when neither the unit nor the binary exists, so nodes without node-serviced get no lock file. The systemd query itself stays inside the guarded transaction. |
| e190d3d | See the list below. |

What e190d3d changes:

- **What gets snapshotted:** `begin_node_service_transaction` takes the paths to snapshot.
  - `service-update` snapshots only the binary.
  - `service-install` and uninstall snapshot the unit and the binary.
  - Before this, a failed update restored `.env` and silently reverted edits made meanwhile by geofiles,
    `sync_env_ssl_paths` or `edit-env`.
- **How service-install rolls back `API_PORT`:** the write keeps before and after copies, taken under the `.env`
  lock at write time. The rollback restores the before copy only while `.env` still equals what the install
  wrote.
- **One `.env` lock, one writer:** every pg-node `.env` writer takes a single flock on `$ENV_FILE.lock`:
  `API_PORT`, `sync_env_ssl_paths`, geofiles, core-update, edit-env and install, including the standalone
  install in `iran-sanction/pg-node-standalone.sh`.
  - Every change to `.env` goes through `node_env_write` (actions `sed`, `append_unless`, `copy_from`,
    `harden`, `replace`, `move_in`). It refuses at runtime unless `node_env_lock_is_held`: the lock flag is set,
    descriptor 8 is open, and on Linux it points at the lock file. `replace` also refuses any target other than
    `.env` or the file it resolves to.
  - `tests/test_node_env_write_requires_lock.sh` checks the refusals: without the lock, with a forged flag,
    with a descriptor on another file, and after release. It also checks that every action works under the lock.
  - `tests/test_env_writes_hold_lock.sh` runs the static analyser, `tests/env_lock_analyzer.py`, over
    `pg-node.sh`, the four libraries it sources, the standalone wrapper and `iran-sanction/mirror.sh`.
    - Any word that can name `.env` counts as a write unless it is a known read. That covers any `$ENV_FILE`
      expansion, `${!var}`, any path or bare word `.env`, `.$var`, and a glob or brace pattern that matches
      `.env`. It also covers a copy, move or extract into `APP_DIR`, and a here-document run by a shell.
    - Every such write outside `node_env_write` fails, whether or not the lock is held.
    - `node_env_write` calls must hold the lock, name a known action, and not run in the background.
    - `eval`, and calls to panel library functions that write `.env`, are refused.
  - The analyser is a guard against every form the reviews found, not a proof. A file name assembled at runtime
    from values it cannot see is outside its model. The runtime check in `node_env_write` and the rule that
    nothing else may write `.env` are what hold there.
  - `tests/fixtures/env_lock_probes.txt` holds one unsafe change per form the reviews found, and safe forms that
    must pass. The analyser must judge each of them before it checks the scripts.
  - `begin_node_service_transaction` refuses an empty path list and refuses `.env`. Changes to `.env` go
    through the lock, never through a snapshot and restore.
- **Stage, then apply under the lock:** core-update and install stage their downloads and certificate first,
  and change the live files only after taking the lock. This covers the Xray-core files, the certificate and
  key, `.env` and the compose file.
  - The standalone `install_node` does the same with `stage_node_install_certificate`. Upstream's version
    wrote the certificate, `.env` and compose file without the lock. The shared staging function also makes a
    pasted private key owner-only, and honours `INSTALL_SELF_SIGNED`, `INSTALL_CERT_PATH` and
    `INSTALL_KEY_PATH` there too.
  - A lock timeout, a failed download or a rejected prompt therefore changes nothing, and the staging directory
    is removed on exit.
  - No network call and no prompt runs while the lock is held.
  - Before this, a failed core-update had already replaced the core, and a reinstall that stopped on a busy port
    had already replaced the certificate.
  - The holder writes its pid, start time and command into the lock file. A command that times out on the lock
    names that holder in its error.
  - `edit-env` does not hold the lock while the editor is open. It edits a copy, then saves it under the lock
    only if `.env` is still what the editor was opened on. Otherwise it refuses and keeps the admin's copy next to
    `.env`.
  - A kept copy is named `..env.edit-*`. It holds the whole `.env`, including `API_KEY`, with mode 0600.
    Nothing ever deletes it: the admin removes it after merging by hand.
- **Test mocks:** the pull request's tests used mocks that wrote `.env` from `install_node_service_script` and
  `ensure_env_exists`. They now match the real functions.
- **First install whose disable fails:** the pull request's test looked for a retained snapshot file, which only
  the `.env` snapshot provided. A first install snapshots only the unit and the binary, and neither exists yet, so
  there is no file to retain. The test now checks the retention message, and that `.env` was never snapshotted.
- **Work directory cleanup:** the pull request's transaction test calls the transaction functions in its own
  shell, and they run `trap - EXIT`, so its cleanup trap never fired and each run left its `WORK_DIR` behind.
  The test now re-runs itself in a child, and the parent removes the directory.
- **Test file:** `tests/test_node_service_env_interleaving.sh`.

## Small fixes to upstream functions

- **`check_version_exists` in `install_command` of `pasarguard.sh` (5c14454):** a `--version vX.Y.Z` passes only
  when the GitHub API answers HTTP 200 for its release tag. Upstream also accepts the code `000`. `latest`, `dev`
  and `pre-release` skip this check in both.
  - The difference changes nothing today. The code comes from
    `curl -s -o /dev/null -w "%{http_code}" ... || echo "000"`: a curl that cannot reach `api.github.com` prints
    `000` and fails, the fallback appends another `000`, and the comparison sees `000000`. Upstream and the fork
    both stop with "Version vX.Y.Z does not exist".
  - The message of 5c14454 says upstream let any version through when the API was unreachable. That is not so;
    the fork's change only removes a branch that cannot match.
- **`is_port_occupied` (69fde31):** it reads the port list from a here-string instead of `echo | grep -q`.
  - Under `set -o pipefail`, `echo` could take SIGPIPE after `grep -q` had matched and exited, and the match
    became a miss.
  - `tests/unit_pgnode.sh` runs with `pipefail`, which is why "port 80 is busy" failed now and then.
  - The scripts themselves do not set `pipefail`, so installs were not affected.

## Compose override files (specs/001-compose-file-contract)

Upstream passes only `-f docker-compose.yml` to Compose, so `docker-compose.override.yml` is never read, and a
`restart`, `update`, `up` or `down` recreates the containers from the base file. On a host whose override pins
the panel or node image, that silently rolls the image back.

- `lib/docker.sh` adds `compose_override_file`, `compose_cmd` and `compose_override_notice`. `compose_cmd` passes
  the base file and then the override Compose itself would load next to it: the first existing regular file of
  `compose.override.yml`, `compose.override.yaml`, `docker-compose.override.yml`, `docker-compose.override.yaml`.
  `compose_up`, `compose_down`, `compose_logs` and `compose_logs_follow` keep their names and go through it.
- Every `$COMPOSE -f "$COMPOSE_FILE"` call in `pasarguard.sh` and `pg-node.sh` goes through `compose_cmd`. Both
  scripts stop when the loaded `docker.sh` lacks it. The installers, including the two standalone wrappers, say
  when an override is loaded.
- `lib/pasarguard-restore.sh`: a non-SQLite restore, ordinary or `--fresh`, keeps the destination's Compose files
  and now also its override files. The app-directory sync excludes the four override names, so the source host's
  pins never take effect on the destination, and the restore says when the backup held one. Upstream installs
  the archive's override, which a manual `docker compose up` in the app directory then loads.
- The upstream-identical `lib/pasarguard-backup.sh` is unchanged. Its own Compose calls only list services and
  containers.
- Tests: `tests/test_compose_override_honoured.sh`, `tests/test_restore_keeps_destination_override.sh`.

## MySQL and MariaDB buffer pool size (upstream #45, release v0.1.11)

Upstream #45 makes the MySQL and MariaDB templates read `--innodb-buffer-pool-size` from
`${MYSQL_BUFFER_POOL_SIZE:-256M}`, and the installer writes about 25% of the host's RAM to `.env`. The value
describes the host, but upstream's restore treats `.env` as source data: an ordinary restore copies the archive's
`.env` and puts back only the destination's database credentials, and `restore --fresh` installs the archive's
`.env` whole. A backup from a 16 GB host then starts MySQL on a 2 GB host with a 4096M pool, and a backup from an
install without the variable drops the destination's size back to 256M.

- The port's code, tests and docs are upstream's without upstream's code comments; the two edited compose lines
  keep the fork's existing trailing comment text, and the test block carries a `# shellcheck disable=SC2016`
  pragma and sits after the fork's PgBouncer checks in `tests/unit_pasarguard.sh`. `install` passes
  `/proc/meminfo` explicitly, which changes nothing and keeps shellcheck quiet.
- `lib/pasarguard-restore.sh` changes the `MYSQL_BUFFER_POOL_SIZE` line only for MySQL and MariaDB restores;
  SQLite, PostgreSQL and TimescaleDB restores leave the archive's `MYSQL_BUFFER_POOL_SIZE` line as it is.
  - An ordinary restore keeps the destination's `MYSQL_BUFFER_POOL_SIZE` line exactly as it was (the last one,
    when there are several, which is the one Compose uses), as it keeps its credentials, and appends it at the end
    of `.env`. When the destination has none, the archive's value is removed, `export` lines included, so the
    template default applies as before. NUL bytes in the destination's `.env` do not hide the line.
  - The line is written on a line of its own, also when the archive's `.env` has no final newline, and a line that
    does not begin as a `MYSQL_BUFFER_POOL_SIZE` assignment is refused instead of written.
  - `restore --fresh` sets the value for the recovery host in the staged copy of the archive's `.env` before it
    creates or installs anything, so the database starts with it, and again after the app-directory sync installs
    the archive's `.env` a second time. When the archive's value differs from the one written, it prints the
    archive's line in yellow (values are compared without quotes, spaces or a carriage return; an inline
    `# comment` after the value is not removed, so `896M # tuned` still prints against a host size of 896M
    although Compose reads 896M; the line is informational only and the installer never writes a comment). When the value
    cannot be written, it stops in red before it writes anything to the application or data directory, only the
    recorded images have been tagged by then, and the same `--fresh` command can be run again.
  - A `MYSQL_BUFFER_POOL_SIZE` line counts in the `KEY=value`, `export KEY=value` and `KEY: value` forms, which
    compose-go's dotenv parser accepts, and also when it is the first line and starts with a UTF-8 BOM; the line
    written never carries the BOM. The match is line by line, so a line of that form inside a multi-line quoted
    value of another key would be removed too; PasarGuard's `.env` has no multi-line values, so this stays as it is.
  - A `--fresh` run that stopped and is continued as an ordinary restore also sets the value for the recovery
    host, because its `.env` may come from an earlier attempt.
  - The size comes from `mysql_buffer_pool_size_for_ram` in `pasarguard.sh`. A `pasarguard.sh` installed before
    the port lacks it while it loads the refreshed library; the restore then removes the archive's value instead
    of failing.
  - When neither the destination's `docker-compose.yml` nor any of the four override file names mentions the
    variable (an install from before the port), the restore says that `.env` does not set the buffer pool size.
- The offline installer `iran-sanction/pasarguard-standalone.sh` does not write the variable, as upstream's does
  not, so its installs run the template's 256M.
- `docs/database-configurations.md` says what a restore does with the value, and fork-only paragraphs in the
  upstream-owned `docs/backup-and-restore.md` and `docs/backup-and-restore.fa.md` describe the kept or set line, the
  forms that count, the printed backup line and the rerunnable stop. A later port of upstream's text for those two
  files must keep those paragraphs.
- Tests: `tests/test_restore_keeps_host_buffer_pool.sh`, the MySQL, MariaDB, PostgreSQL and SQLite cases in
  `tests/unit_restore_recovery.sh`, and `tests/fresh_recovery_roundtrip.sh`, which also checks the size the
  recovered MySQL or MariaDB runs with. `.github/workflows/backup-restore.yml` runs that roundtrip for a MySQL
  `--fresh` that stops and is continued, too.

## pg-node `--dev` and image switching on update (upstream #41, release v0.1.10)

Upstream #41 adds `pg-node install --dev`, `pg-node update --dev` and `pg-node update --version`, which rewrite the
node image tag in `docker-compose.yml`, and four fixes to how a tag is resolved and written. The port is upstream's
code, tests and docs without upstream's code comments, with these changes:

- Releases and images are the fork's. `check_node_version_exists` asks the GitHub releases of `Free-Guy-IR/node`.
- `--dev` selects the image tag `main`, not `dev`. The fork's node repository has no workflow that publishes a current
  `dev` image: its `dev` branch is upstream code far behind fork `main`, `ghcr.io/free-guy-ir/node:dev` is a stale
  build without the fork's changes, and `image-branch.yml` publishes `ghcr.io/free-guy-ir/node:<branch>` for every
  pushed branch after its tests pass, moving the tag only while the branch still points at the built commit. So
  `ghcr.io/free-guy-ir/node:main` is the fork's current unreleased build. Upstream's `--dev` selects `pasarguard/node:dev`.
  This mapping was accepted on 2026-11-03 after the node fork's "Build and Push (All Branches)" workflow was checked:
  it publishes `:main` only from `main`, after the tests and drift jobs pass, while `:dev` is a 2026-09-09 build of
  a 2026-07 branch.
- `update --dev` and `update --version` pull the target image before any change, and stop with nothing changed when
  that pull fails, for example for a release whose image was never published. Upstream rewrites the compose file
  first, so a failed pull leaves it on a tag that cannot be pulled. The rewrite then happens under the `.env` lock
  and is refused if the image repository in the compose file changed during the pull. If the following
  `docker compose pull` fails, the compose file is restored byte-identical while it still holds what the switch
  wrote. The same restore runs from the EXIT trap when the update is interrupted by SIGINT, SIGTERM or SIGHUP, under
  the `.env` lock; the trap is armed only once both backup files exist. When the compose file was changed by another
  command meanwhile, the update keeps the copy from before the switch, removes the other one and prints the path.
  The restore removes or keeps the copies and disarms the trap before it prints, and a print that fails, for
  example on a dropped SSH session, does not stop it. `release_node_env_lock` marks the lock as released before it
  unlocks, so a signal that lands while the switch releases the lock makes the restore take the lock again instead
  of restoring without it. Once `docker compose pull` succeeds, the update removes both copies before it restarts
  the node, and from the start of that removal the switch is kept: a signal that lands while the copies are
  removed, before or after `rm`, makes the trap finish the removal and disarm itself without restoring and without
  naming a copy, so it never names a copy that no longer exists or claims that another command changed the file.
  `disarm_switch_guard` clears the trap before the state, so a signal inside it cannot run the trap on cleared
  paths. `install` with `--dev`, `--version` or `--pre-release` writes the tag into the staged compose file and pulls
  that image before it takes the lock, so a yq failure or a missing image stops it before the certificate, `.env`
  or compose file change.
- A digest pin (`image@sha256:...` or `image:tag@sha256:...`) is replaced by the requested tag and reported.
  Upstream's expression turns it into `image@sha256:dev`, which is not a valid reference. The new image reference is
  built in the shell and written with `strenv`, so the tag never becomes part of a yq expression.
- `--version` accepts the fork's suffixed release tags, such as `v0.8.20-degraded-start`, which production nodes
  run. One pattern checks both the requested and the resolved tag: `vX.Y.Z` with an optional `-suffix` of letters,
  digits, dots and hyphens, at most 128 characters. Upstream accepts only `vX.Y.Z` as input. The fork's earlier
  install pattern also accepted `+build` metadata, which is not a valid Docker tag; such a tag is now refused
  before any lookup.
- `update --dev` and `update --version` rewrite the image while holding the `.env` lock, which `install` and
  `core-update` also hold when they write the compose file. The device changes of `l2tp-enable` and `install`
  (`compose_add_device`, `compose_remove_device`) now take it too, and keep a lock their caller already holds.
  `geofiles` only reads the compose file. `edit` opens it in an editor without the lock. Upstream has no such lock.
  When the lock stays held past `NODE_ENV_LOCK_WAIT_SECONDS` (30 seconds by default), the update stops and says the
  image was not switched.
- When a compose override file sets `services.node.image`, `update --dev`, `update --version`, and `install` with
  `--dev`, `--version` or `--pre-release` stop before any change, because Compose would keep running the pinned
  image. An override that yq cannot read stops them, too. A plain `install` and a plain `update` are unchanged and
  keep the existing notice.
- `print_dev_image_note` names the image that `docker-compose.yml` holds after the switch, instead of upstream's
  fixed `pasarguard/node:dev`, so a mirror or the fork's registry is named correctly; `install --dev` prints it after
  the compose file is written. The docs say that a pinned tag stops automatic upgrades until
  `update --version latest`.
- node-serviced runs `pg-node update --no-update-service` from the fork's `main` after a panel-triggered update.
  That path parses no new option, runs no release lookup and leaves `docker-compose.yml` byte-identical, also when
  an override pins the image.
- Tests: all of upstream's install and update cases in `tests/unit_pgnode.sh` with the fork's names and `main` for
  `--dev`, plus suffixed, `+build` and over-long tags, the override cases, the mirror note, a pull that fails before
  and after the switch, digest pins, and an install whose staged tag or pull fails before the lock.
  `tests/test_node_image_switch_interleaving.sh` runs a switch against a writer that holds the lock across a compose
  read-modify-write, against a lock held past the wait, and, with a yq that sleeps between reading and writing the
  file, a switch concurrent with `compose_add_device` and two concurrent switches; it checks that the slow
  read-modify-writes never overlap and that no change is lost. It also interrupts a switched update with SIGTERM
  while another writer holds the lock: the restore waits for the writer, keeps a compose change the writer made
  with the copy from before the switch, restores the file byte-identical when the writer changed nothing, and,
  raced against `compose_add_device`, never loses the device. `tests/unit_pgnode.sh` covers a signal during the
  release, a restore whose message write fails, and SIGTERM, SIGINT, SIGHUP or SIGPIPE just before and just after
  `rm` removes the copies once the pull succeeded, with SIGPIPE at its default and ignored on entry; with SIGPIPE
  ignored, a SIGPIPE sent there leaves the update to finish. The release signal lands right after `flock -u`; a signal between
  marking the lock released and `flock -u` has no test. In that window the restore's `acquire_node_env_lock`
  reopens fd 8, which drops the shell's reference to the locked open file description; the only child that can
  still hold fd 8 there is the short-lived command substitution that names the lock file for the truncate. So the
  lock is released and taken again once that child exits, and a writer that gets it first makes the restore wait,
  or keep the copy from before the switch when it holds the lock past the wait.

## Certificate paths of a custom-name node, and node-serviced (fork only)

A node installed under another name (`pg-node install --name my-node`) gets the volume `/var/lib/my-node:/var/lib/my-node`,
and `sync_env_ssl_paths` points `SSL_CERT_FILE` and `SSL_KEY_FILE` in `.env` at `/var/lib/my-node/certs`. One `.env`
is read by two programs: the node container, through `env_file`, and node-serviced, on the host, through
`godotenv.Overload`.

- `sync_env_ssl_paths` leaves `.env` alone when the node's first volume mounts the data directory at
  `/var/lib/pg-node` (for example `/var/lib/my-node:/var/lib/pg-node`), because there `/var/lib/pg-node/certs` is the
  path that exists inside the container. Upstream rewrites it to `/var/lib/my-node/certs`, which the container cannot
  read, so the node crash-loops at its next recreate.
- On that layout the host has no `/var/lib/pg-node`, or it holds the certificate of a default `pg-node` node on the
  same host. `service-install` therefore writes `BindReadOnlyPaths=/var/lib/my-node:/var/lib/pg-node` into the
  node-serviced unit, so node-serviced sees the data directory where the container sees it, and the readiness probe
  reads the certificate from the host directory that bind names. The line is written only for a custom name, an
  absolute host source that differs from the target, and a `.env` whose certificate or key path lies under the
  target, after `readlink -f` of both paths. When the resolved source and target are the same directory or one lies
  inside the other, for example when `/var/lib/pg-node` is a symlink to `/var/lib/my-node`, no line is written,
  because systemd follows the symlink and would mount the data directory read-only over itself, which breaks
  `core-update` and `geofiles` run by node-serviced. Every other unit is byte-identical to before. `pg-node update`
  does not rewrite the unit, so an existing installation on that layout gets the line from
  `sudo my-node service-install`.
- When `/var/lib/pg-node` does not exist on the host, systemd creates it, empty and owned by root, the first time
  the unit starts with that line, and `my-node uninstall` leaves it. Nothing in the scripts reads its existence
  as an installed default node (`is_node_installed` checks `/opt/pg-node`), so it can be removed by hand once no
  unit names it.
- Residual V2 (owner: the scripts lane, review by 2026-11-10): long-syntax volumes, a data volume that is not the
  first, `${VAR}` interpolation, or a host without mikefarah yq are not recognised and keep the old rewrite, as on
  upstream.
- Residual V3 (owner: the scripts lane, review by 2026-11-10): a node whose `.env` an older script already rewrote
  to `/var/lib/my-node/certs` while it mounts at `/var/lib/pg-node` is not repaired; its `.env` needs a manual fix.
- Tests: the mount cases of `sync_env_ssl_paths` in `tests/unit_pgnode.sh`, and the unit and readiness cases in
  `tests/test_node_service_unit_mode.sh`. Both need mikefarah yq and print a skip line without it.

## Upstream pull request #32, "restore PgBouncer with asyncpg prepared statement compatibility (#882)"

**Status:** open and unmerged upstream. The fork ported its net diff from head `fad1f66` as 5f61243.

**What it does:** PostgreSQL and TimescaleDB installs connect through PgBouncer in transaction mode, which breaks the
panel's asyncpg prepared statements on PgBouncer before 1.24. The port writes the panel URL with
`prepared_statement_cache_size=0`, and gives PgBouncer `MAX_PREPARED_STATEMENTS` and `IGNORE_STARTUP_PARAMETERS`
plus a `pg_isready` health check.

**How the fork's copy differs from the pull request:**

- The pull request makes the panel's database user a PgBouncer `ADMIN_USERS` member, which lets the panel's
  credentials PAUSE or SHUTDOWN the pooler through its console. Nothing needs that. The fork sets `STATS_USERS`
  instead, so the panel user can read `SHOW POOLS` and nothing more. `tests/docker/pgbouncer_compose_health.sh`
  checks both.
- The fork does not take its `postgres:latest` to `postgres:17-alpine` pin. The pin is unrelated to #882, and fork installs made so far run `postgres:latest` (18) on the
same `/var/lib/postgresql` mount, so a new install on 17 would have to restore dumps taken by 18.

**Test:** `tests/docker/pgbouncer_prepared_statements.sh`, run by `.github/workflows/pgbouncer-prepared-statements.yml`
for postgresql and timescaledb, with the compose's own PgBouncer image and with PgBouncer 1.23.

## Time limits on downloads (fork only)

Upstream runs the `curl` calls below with no time limit. When the path to GitHub stalls after the TLS handshake, the
command waits forever: `--connect-timeout` ends once the connection and its TLS handshake are up, and nothing bounds
the transfer after that. On the code before this change, `tests/test_stalled_downloads_give_up.sh` found every one of
these calls still waiting at its limit.

| Call | Runs on | Limits |
|---|---|---|
| the shared-library refresh at the top of `pg-node.sh` and `pasarguard.sh` | every command of an installed copy | `--connect-timeout 5 --speed-limit 1 --speed-time 20 --max-time 60` |
| `github_download_file` and `github_install_script_from_repo` in `lib/github.sh` | `update`, `install-script` and `install` of both scripts | `--connect-timeout 10 --speed-limit 1 --speed-time 30 --max-time 300` |
| the four release lookups in `check_node_version_exists` (`pg-node.sh`) | `pg-node install` and `pg-node update --version` | the same |
| the Xray release list in `get_xray_core` (`pg-node.sh`) | `pg-node core-update`, which node-serviced runs for the panel | the same |
| the six downloads in `geofiles_command` (`pg-node.sh`) | `pg-node geofiles`, which node-serviced runs for the panel | `--connect-timeout 15 --speed-limit 1 --speed-time 30 --max-time 1800` |

- `--speed-limit 1 --speed-time N` ends a transfer after N seconds in which no byte arrived, whatever the file's size.
  `--max-time` ends a transfer that keeps trickling. A limit on the total time alone could not do both, because the
  files range from 3 KB to 90 MB.
- The limits leave room for the largest files measured on 2026-11-28: the libraries are at most 127 KB, `pg-node.sh`
  is 171 KB, the release lists the scripts read are 670 KB (Xray) and 703 KB (the node), and the geofiles are 8 to
  90 MB (Russia's geosite.dat).
- What happens after a failed download is unchanged. A failed library refresh keeps the libraries already installed,
  a failed `update` restores its backup, and `geofiles` stops with curl's exit code before it restarts the node.
- `tests/test_stalled_downloads_give_up.sh` runs each call with the real `curl` against its own local TLS server
  (`tests/stalled_https.py`), which `curl` reaches through a `connect-to` line in a private `.curlrc`. The server
  completes the handshake, reads the request and then sends nothing. Two cases instead send one byte every half
  second, which only `--max-time` stops. A check fails when the call is still running at its limit, ends sooner than
  its timeout allows, never reaches the server, or leaves the installed files changed.
- Still without a time limit: the calls that run only while installing (the get.docker.com and get.acme.sh
  installers, the yq download in `lib/system.sh`, the panel's `.env` and compose templates, `pasarguard install-node`,
  and the Xray download in `install_core.sh`) and the Telegram calls in `lib/pasarguard-backup.sh`.

## Version banner and standalone bundles

**What upstream 81237a3 and 152f09d do:** they print the commit a script runs from. The fork keeps the banner,
with two changes:

- **Honest report (2f10e0f):** `get_script_commit_sha` no longer asks GitHub for main's current head.
  - An installed copy keeps the script it was installed with, so main's head can be a commit it does not contain.
  - A copy without a baked SHA reports `unpinned (main)`.
  - A git HEAD is reported only for the root of a clean checkout of this repository, with `-dirty` when tracked
    files differ.
  - `tests/unit_lib_common.sh` follows the new contract.
- **Baking (4add693):** both standalone release workflows bake the release commit through
  `tools/bake-script-commit.sh`.
  - The tool rewrites only the `SCRIPT_COMMIT_SHA=` assignment line.
  - Upstream's `sed` over every `.sh` file also rewrote the sentinel comparisons, so a bundle never reported the
    commit it was built from.

## Tests only the fork has

These tests are in `tests/`. `.github/workflows/fork-regression-tests.yml` runs all of them except
`test_upstream_parity_check.sh`, which runs in `.github/workflows/upstream-parity.yml`:

- `test_fresh_dump_in_archive.sh`
- `test_restore_failure_restarts_panel.sh`
- `test_fork_script_repo.sh`
- `test_node_serviced_checksum.sh`
- `test_fork_panel_image_detection.sh`
- `test_node_service_unit_mode.sh`
- `test_node_service_lock_only_when_installed.sh`
- `test_standalone_commit_bake.sh`
- `test_node_service_env_interleaving.sh`
- `test_env_writes_hold_lock.sh`
- `test_node_env_write_requires_lock.sh`
- `test_upstream_parity_check.sh`
- `test_fork_workflow_hardening.sh`
- `test_compose_override_honoured.sh`
- `test_restore_keeps_destination_override.sh`
- `test_pgbouncer_console_read_only.sh`
- `test_restore_keeps_host_buffer_pool.sh`
- `test_node_image_switch_interleaving.sh`
- `test_run_isolated.sh`
- `test_roundtrip_removes_its_volumes.sh`
- `test_stalled_downloads_give_up.sh`

The fork's `tests/backup_restore_roundtrip.sh` removes its database container with `docker rm -f -v`, in the EXIT
cleanup and where the TimescaleDB case replaces the container. Upstream's `docker rm -f` leaves the image's anonymous
`/var/lib/mysql` or `/var/lib/postgresql/data` volume behind after every run, which piled up dangling volumes on a
shared test host. `test_roundtrip_removes_its_volumes.sh` runs the roundtrip for MySQL, MariaDB, PostgreSQL and
TimescaleDB against a `docker` stub whose `run` fails, checks that the cleanup removes the container with its
volumes, and checks every `docker rm` in the file.

Every test step of `fork-regression-tests.yml`, `upstream-parity.yml` and `pgbouncer-prepared-statements.yml`,
and every suite in `tests/run_all.sh`, runs through `tests/run_isolated.sh`; the parity check itself and the steps
of `backup-restore.yml` and `script-update-safety.yml` do not. The harness
gives the test a private `TMPDIR`, fails it when it leaves anything there, and removes the directory either way.
It exists because `pg-node.sh`'s transaction and staging code runs `trap - EXIT` in the caller's shell, which
silently dropped the cleanup trap of tests that source it; their `WORK_DIR`s piled up in `/tmp` on the test host.
The harness also lists, before and after the test, the entries the current user owns in `/tmp`, `/var/tmp`,
`/dev/shm` and the scripts' fallback temporary roots (`/var/lib/pasarguard-scripts/tmp`,
`/var/lib/pasarguard/tmp`, `/var/lib/pg-node/tmp`), or in `RUN_ISOLATED_WATCH`. A new entry left there fails the
test when `RUN_ISOLATED_STRICT=true` or `CI=true`, and is a warning otherwise, because on a shared test host another
process of the same user can create one at the same time. The harness never deletes anything outside its own
`TMPDIR`. Files a test leaves anywhere else, such as a path it builds itself, are outside this check.
In `tests/run_all.sh` the fork adds the two PR #25 suites and calls each suite through the harness.
