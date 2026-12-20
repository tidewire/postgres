# postgres

[![ci](https://github.com/tidewire/postgres/actions/workflows/ci.yml/badge.svg)](https://github.com/tidewire/postgres/actions/workflows/ci.yml)

PostgreSQL 18 on a minimal Arch Linux (glibc) rootfs with the provisioning schema of the [tidewire SIP server](https://github.com/tidewire/sip-server): users, groups, trunks, settings and the voicemail views read by [kamailio](https://github.com/tidewire/kamailio) and [media](https://github.com/tidewire/media).

Image: `ghcr.io/tidewire/postgres` with tags `latest` and `sha-<commit>`.

## Image
* `FROM scratch` with a rootfs built from an Arch Linux Archive snapshot (`ARG ARCH_SNAPSHOT`, `ARG POSTGRES_VERSION`): postgresql, bash, coreutils, findutils, sed, grep, gawk, gzip/xz/zstd, tzdata and the locales `C.UTF-8` and `en_US.UTF-8` (`LANG=en_US.utf8`). No package manager, no docs, no setuid bits, no JIT (llvm-libs removed), no PL/Perl, PL/Python or PL/Tcl (as in the official image).
* Runs as `USER 10063:10063` (`postgres`); the volume `/var/lib/postgresql` and `/run/postgresql` belong to 10063, starting as root is refused.
* `docker-entrypoint.sh` is vendored from [docker-library/postgres](https://github.com/docker-library/postgres) (MIT, upstream commit in its header) without the gosu step, so `POSTGRES_*` (and `*_FILE`), `POSTGRES_INITDB_ARGS`, `/docker-entrypoint-initdb.d` and the first-start initdb behave as in the official image. `PGDATA` is `/var/lib/postgresql/18/docker`.

## Migrating from the Alpine image
Do **not** reuse a data volume of the old Alpine (musl) image: glibc sorts text differently, so the indexes of an existing cluster would be wrong (and its files belong to uid 70, not 10063). Move the data with `pg_dump` from the old container and `pg_restore` into a new, empty volume started with this image.

## Contents
* `init/` copied to `/docker-entrypoint-initdb.d/`, loaded when the data volume is created for the first time
* `migrations/` updates for existing databases, apply them in order:

  `docker compose exec -T postgres psql -U kamailio kamailio < migrations/009-media.sql` (variables a migration needs are in its header)
* `examples/example-data.sql` users and all trunk types

## Environment
| Variable | Description |
|---|---|
| `POSTGRES_DB`, `POSTGRES_USER` | `kamailio` |
| `POSTGRES_PASSWORD` | password of the user `kamailio` |
| `SIP_REALM` | digest realm, stored as setting `realm` on first start |
| `PUBLIC_IP` | stored as setting `lan_contact` (`<PUBLIC_IP>:5060`) on first start |

Users, trunks and the SQL helper functions (`kam_add_user`, `kam_user_trunk`, ...) are described in the [sip-server README](https://github.com/tidewire/sip-server#users-groups-and-trunks).

## Health
`HEALTHCHECK`: `pg_isready` for `POSTGRES_USER` / `POSTGRES_DB`. The server runs with `log_checkpoints=off` (no log lines every 5 minutes).

## Build
`docker build -t ghcr.io/tidewire/postgres .`
