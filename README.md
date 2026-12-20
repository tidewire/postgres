# postgres

[![ci](https://github.com/tidewire/postgres/actions/workflows/ci.yml/badge.svg)](https://github.com/tidewire/postgres/actions/workflows/ci.yml)

PostgreSQL 18 (Alpine) with the provisioning schema of the [tidewire SIP server](https://github.com/tidewire/sip-server): users, groups, trunks, settings and the voicemail views read by [kamailio](https://github.com/tidewire/kamailio) and [media](https://github.com/tidewire/media).

Image: `ghcr.io/tidewire/postgres` with tags `latest` and `sha-<commit>`.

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
