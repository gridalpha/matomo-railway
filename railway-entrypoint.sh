#!/bin/bash
# Prepares the container for Railway, then hands over to Matomo's own entrypoint,
# which seeds /var/www/html from the image before railway-start.sh takes over.
# Every step here is idempotent: Railway re-runs it on every boot.
set -euo pipefail

log() { echo >&2 "railway: $*"; }

HTTP_PORT="${PORT:-80}"

# -------------------------------------------------------------------- apache
# php:*-apache builds normalise the MPM at build time, but the /etc/apache2 the
# running container gets is not always the one the build produced, and mod_php
# refuses to start with mpm_event loaded beside mpm_prefork. Cheap to repeat.
a2dismod -f mpm_event mpm_worker >/dev/null 2>&1 || true
rm -f /etc/apache2/mods-enabled/mpm_event.* /etc/apache2/mods-enabled/mpm_worker.*
a2enmod mpm_prefork >/dev/null 2>&1 || true

sed -ri "s/^Listen [0-9]+/Listen ${HTTP_PORT}/" /etc/apache2/ports.conf
sed -ri "s|<VirtualHost \*:[0-9]+>|<VirtualHost *:${HTTP_PORT}>|" \
    /etc/apache2/sites-enabled/000-default.conf

# Apache's prefork defaults assume a dedicated host: 150 workers times PHP's
# memory limit is an OOM kill on any container. Size the pool from the cgroup so
# that resizing the service retunes it, rather than from the host's 48 cores.
memory_bytes="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)"
case "$memory_bytes" in
    '' | max | *[!0-9]*) memory_mb=1024 ;;
    *) memory_mb=$((memory_bytes / 1024 / 1024)) ;;
esac

workers=$((memory_mb / 128))
[ "$workers" -lt 4 ] && workers=4
[ "$workers" -gt 32 ] && workers=32

cat > /etc/apache2/conf-enabled/zz-railway-mpm.conf <<EOF
<IfModule mpm_prefork_module>
    StartServers 2
    MinSpareServers 2
    MaxSpareServers 5
    MaxRequestWorkers ${workers}
    MaxConnectionsPerChild 1000
</IfModule>
EOF

log "apache: port ${HTTP_PORT}, ${workers} workers (container memory ${memory_mb}MB)"
apache2ctl -t

# ------------------------------------------------------------------ database
# Managed databases hand out their superuser. Give Matomo its own database and a
# least-privilege user instead, at boot, so that a template deploy needs no
# manual SQL step. Skipped when the operator points Matomo at their own server.
if [ -n "${MATOMO_DATABASE_ADMIN_URL:-}" ]; then
    php /usr/local/bin/bootstrap-db.php
else
    log "no MATOMO_DATABASE_ADMIN_URL — using the supplied database credentials as-is"
fi

# Matomo's own entrypoint seeds /var/www/html from /usr/src/matomo the first time
# the volume is empty, then execs its argument. railway-start.sh therefore runs
# with the application tree already in place.
exec /entrypoint.sh /usr/local/bin/railway-start.sh "$@"
