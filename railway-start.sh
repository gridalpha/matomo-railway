#!/bin/bash
# Runs after Matomo's own entrypoint has seeded /var/www/html. Writes the
# platform configuration Matomo cannot take from environment variables, starts
# the report archiver, and hands over to Apache.
set -euo pipefail

log() { echo >&2 "railway: $*"; }

APP_DIR=/var/www/html
CONFIG_DIR="${APP_DIR}/config"
ARCHIVE_INTERVAL="${MATOMO_ARCHIVE_INTERVAL_SECONDS:-3600}"
PUBLIC_DOMAIN="${RAILWAY_PUBLIC_DOMAIN:-}"

if [ -n "${MATOMO_SITE_URL:-}" ]; then
    SITE_URL="${MATOMO_SITE_URL}"
elif [ -n "$PUBLIC_DOMAIN" ]; then
    SITE_URL="https://${PUBLIC_DOMAIN}"
else
    SITE_URL="http://127.0.0.1:${PORT:-80}"
fi

# ------------------------------------------------------------- configuration
# Matomo reads config/common.config.ini.php before config/config.ini.php and
# never writes to it, which makes it the one place platform defaults survive the
# installer, the admin UI and Matomo's own auto-updater. Anything an operator
# puts in config.ini.php still wins, because that file is read last.
mkdir -p "$CONFIG_DIR"

cat > "${CONFIG_DIR}/.common.config.ini.php.tmp" <<'INI'
; <?php exit; ?> DO NOT REMOVE THIS LINE
; Managed by the Railway image and rewritten on every deploy. Put your own
; overrides in config.ini.php, which Matomo reads after this file.

[General]
; Railway's edge overwrites any client-supplied X-Forwarded-For and appends its
; own hop, so the leftmost entry is the real visitor. Matomo's default is to
; read the *last* entry, which here is the edge's own rotating address — every
; visit would be attributed to one of Railway's proxies.
proxy_client_headers[] = "HTTP_X_FORWARDED_FOR"
proxy_ip_read_last_in_list = 0

; TLS terminates at the edge and the container only ever speaks plain HTTP, so
; Matomo has to be told the request was secure. force_ssl stays off: the edge
; already redirects http->https, and a redirect would starve the health check,
; which is an anonymous plain-HTTP request from inside the private network.
assume_secure_protocol = 1

; The edge routes strictly by Host and answers an unknown one itself, so the
; trusted-host check protects nothing here while breaking every custom domain
; added after installation.
enable_trusted_host_check = 0

; Reports are archived by the core:archive loop running beside Apache in this
; container, which is what upstream's hourly cron does. Browser requests must
; not trigger archiving as well.
enable_browser_archiving_triggering = 0

; LOAD DATA INFILE cannot work against a managed database: the non-LOCAL form
; reads a file on the server's own filesystem, and the LOCAL form is refused by
; the server (`local_infile` is off and not settable). Left enabled, Matomo
; retries both on every bulk insert and logs the two failures as errors before
; falling back to ordinary INSERTs.
enable_load_data_infile = 0
INI

install -o www-data -g www-data -m 0640 \
    "${CONFIG_DIR}/.common.config.ini.php.tmp" \
    "${CONFIG_DIR}/common.config.ini.php"
rm -f "${CONFIG_DIR}/.common.config.ini.php.tmp"

log "wrote ${CONFIG_DIR}/common.config.ini.php"

# Optional outbound mail. Matomo signs in with a username and password, so a
# relay is not needed to use it — but password resets, scheduled report emails
# and system alerts are silently dropped without one. Appended rather than
# templated in, so an instance with no relay carries no half-filled [mail].
if [ -n "${MATOMO_SMTP_HOST:-}" ]; then
    {
        if [ -n "${MATOMO_SMTP_FROM:-}" ]; then
            printf 'noreply_email_address = "%s"\n' "$MATOMO_SMTP_FROM"
        fi
        printf '\n[mail]\n'
        printf 'transport = "smtp"\n'
        printf 'host = "%s"\n' "$MATOMO_SMTP_HOST"
        printf 'port = "%s"\n' "${MATOMO_SMTP_PORT:-587}"
        printf 'encryption = "%s"\n' "${MATOMO_SMTP_ENCRYPTION:-tls}"
        if [ -n "${MATOMO_SMTP_USERNAME:-}" ]; then
            printf 'type = "%s"\n' "${MATOMO_SMTP_AUTH:-Login}"
            printf 'username = "%s"\n' "$MATOMO_SMTP_USERNAME"
            printf 'password = "%s"\n' "${MATOMO_SMTP_PASSWORD:-}"
        fi
    } >> "${CONFIG_DIR}/common.config.ini.php"

    log "outbound mail relayed through ${MATOMO_SMTP_HOST}"
fi

# ------------------------------------------------------------------ archiver
# Upstream runs `console core:archive` from cron on the same filesystem as the
# web server. Railway volumes are strictly 1:1 and Matomo keeps its salt, its
# plugin list and every Marketplace-installed plugin on that filesystem, so a
# separate archiver service would silently drift from the app. It runs here.
archive_once() {
    if [ ! -s "${CONFIG_DIR}/config.ini.php" ]; then
        log "archiver: Matomo is not installed yet — nothing to archive"
        return 0
    fi

    HOME=/var/www setpriv --reuid=www-data --regid=www-data --init-groups \
        php "${APP_DIR}/console" core:archive \
        --url="$SITE_URL" --no-interaction --no-ansi \
        || log "archiver: core:archive exited $? — retrying in ${ARCHIVE_INTERVAL}s"
}

if [ "${MATOMO_ARCHIVE_ENABLED:-true}" = "true" ]; then
    (
        while true; do
            archive_once
            sleep "$ARCHIVE_INTERVAL"
        done
    ) &
    log "archiver started (pid $!), every ${ARCHIVE_INTERVAL}s against ${SITE_URL}"
else
    log "archiver disabled — set enable_browser_archiving_triggering=1 in config.ini.php"
fi

exec "$@"
