# Matomo on Railway.
#
# The official image is used as-is; everything added here exists because Railway
# differs from the docker-compose deployment upstream documents:
#
#   * the managed database only hands out its superuser
#   * TLS terminates at an edge that appends its own X-Forwarded-For hop, while
#     Matomo reads the *last* entry of that header by default
#   * one volume per service, so the archiving cron upstream runs as a sibling
#     container runs beside Apache in this one instead
#   * a health check needs an anonymous 200 whose path has no dot in it
#
# `latest` is deliberate: this image is the deployable unit of a public Railway
# template, and a pinned tag would freeze every future deployment on today's
# release. Matomo only seeds /var/www/html on the first boot anyway — after that
# the instance updates itself through Matomo's own updater.
FROM matomo:latest

USER root

# mod_headers carries the HSTS that Railway's edge does not add on its own;
# deflate and expires are what upstream's own recommended vhost turns on.
RUN set -eux; \
    a2enmod headers deflate expires

COPY railway-entrypoint.sh /usr/local/bin/railway-entrypoint.sh
COPY railway-start.sh /usr/local/bin/railway-start.sh
COPY bootstrap-db.php /usr/local/bin/bootstrap-db.php
COPY railway-apache.conf /etc/apache2/conf-available/zz-railway.conf
COPY healthz.php /opt/matomo-health/healthz.php

# Syntax-check the committed scripts here: a typo then fails the build in
# seconds instead of crash-looping a container whose log shows an exit code.
RUN set -eux; \
    chmod +x /usr/local/bin/railway-entrypoint.sh /usr/local/bin/railway-start.sh; \
    bash -n /usr/local/bin/railway-entrypoint.sh; \
    bash -n /usr/local/bin/railway-start.sh; \
    php -l /usr/local/bin/bootstrap-db.php; \
    php -l /opt/matomo-health/healthz.php; \
    a2enconf zz-railway

WORKDIR /var/www/html

ENTRYPOINT ["railway-entrypoint.sh"]
CMD ["apache2-foreground"]
