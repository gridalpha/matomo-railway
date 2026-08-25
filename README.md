# Matomo on Railway

Deployment wrapper around the official [`matomo`](https://hub.docker.com/_/matomo)
image, for running [Matomo](https://matomo.org/) on [Railway](https://railway.com).

The upstream image is used unchanged. This repository only adds what Railway
needs and upstream's `docker-compose.yml` cannot express here.

## What it changes, and why

| Railway constraint | What this repo does |
|---|---|
| The managed database only exposes its superuser | `bootstrap-db.php` creates Matomo's own database and a least-privilege user at boot, idempotently |
| The edge appends its own hop to `X-Forwarded-For`, and Matomo reads the **last** entry by default — so every visit would be attributed to a Railway proxy | `common.config.ini.php` sets `proxy_client_headers[]` and `proxy_ip_read_last_in_list = 0`, which takes the leftmost entry |
| TLS terminates at the edge; the container only speaks plain HTTP | `assume_secure_protocol = 1`, and `force_ssl` is left off so the anonymous plain-HTTP health check is not redirected |
| The edge routes strictly by Host and answers an unknown one itself | `enable_trusted_host_check = 0`, so a custom domain added later needs no config change |
| One volume per service, and Matomo keeps its salt, its plugin list and every Marketplace-installed plugin on that volume | `console core:archive` runs as a supervised loop beside Apache instead of as a sibling cron container, which is upstream's single-host shape |
| A health check path may not contain a dot, and `/` is a redirect | `/healthz` is aliased to a small PHP file outside the document root that opens a database connection |
| `php:*-apache` images can ship a second MPM that `mod_php` cannot start with | The entrypoint re-normalises the MPM set on every boot, then tests the config |
| Apache's prefork defaults assume a dedicated host | Worker count is derived from the container's cgroup memory limit |
| The edge adds no HSTS | Apache sets `Strict-Transport-Security` |
| A managed MySQL refuses both forms of `LOAD DATA INFILE` — the server-side form reads the database server's own filesystem, and `local_infile` is off | `enable_load_data_infile = 0`, so Matomo goes straight to ordinary inserts instead of logging two failures per bulk write |

## Variables

| Variable | Required | Notes |
|---|---|---|
| `MATOMO_DATABASE_HOST` | yes | Read by Matomo's installer; `host` or `host:port` |
| `MATOMO_DATABASE_DBNAME` | yes | Also the database `bootstrap-db.php` creates |
| `MATOMO_DATABASE_USERNAME` | yes | Also the account `bootstrap-db.php` creates |
| `MATOMO_DATABASE_PASSWORD` | yes | Rotating it re-applies on the next boot |
| `MATOMO_DATABASE_TABLES_PREFIX` | no | Default `matomo_` |
| `MATOMO_DATABASE_ADMIN_URL` | no | Superuser URL used once per boot to provision the database and user. Omit to point Matomo at a database you provisioned yourself |
| `MATOMO_ARCHIVE_INTERVAL_SECONDS` | no | Default `3600`, which is upstream's recommended cron frequency |
| `MATOMO_ARCHIVE_ENABLED` | no | Default `true`. Setting `false` requires re-enabling browser archiving in `config.ini.php`, or reports stop updating |
| `MATOMO_SITE_URL` | no | Overrides the `--url` the archiver passes; defaults to `https://$RAILWAY_PUBLIC_DOMAIN` |
| `MATOMO_SMTP_HOST` | no | Setting it appends a `[mail]` section. Without a relay Matomo still signs in normally, but password resets and scheduled report emails are dropped |
| `MATOMO_SMTP_PORT` / `_ENCRYPTION` / `_AUTH` / `_USERNAME` / `_PASSWORD` / `_FROM` | no | Defaults `587` / `tls` / `Login`; credentials are only written when a username is set |
| `PHP_MEMORY_LIMIT` | no | Image default `256M`; archiving benefits from more |
| `PORT` | no | Apache's listen port, default `80` |

`config/common.config.ini.php` is rewritten on every deploy. Put your own
overrides in `config/config.ini.php`, which Matomo reads afterwards and which
wins on every key — that is also where the admin UI writes.

## First run

Matomo has no command-line installer, so the first visit opens its setup wizard.
The database step arrives pre-filled from the variables above; the wizard then
creates the super user and the first tracked website. Matomo has no public
signup route: every later user is created by an administrator.

## License

Matomo is published under the GNU GPLv3. This wrapper carries no code from it.
