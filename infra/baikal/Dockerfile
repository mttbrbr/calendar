FROM php:8.2-apache-bookworm@sha256:5714c8607608e50d880a5f222fab556edecd4a11b9c50c81fce1c7932c1cf604

ARG BAIKAL_VERSION=0.13.0
ARG BAIKAL_SHA256=81e74df123230e863f608d228fdd7b9a1a788f60b04d37e6973c302192e83f32
RUN apt-get update \
    && apt-get install -y --no-install-recommends libsqlite3-dev libonig-dev unzip ca-certificates \
    && docker-php-ext-install pdo_sqlite mbstring \
    && curl --fail --location --proto '=https' --tlsv1.2 \
       "https://github.com/sabre-io/Baikal/releases/download/${BAIKAL_VERSION}/baikal-${BAIKAL_VERSION}.zip" -o /tmp/baikal.zip \
    && echo "${BAIKAL_SHA256}  /tmp/baikal.zip" | sha256sum -c - \
    && unzip -q /tmp/baikal.zip -d /var/www \
    && rm /tmp/baikal.zip \
    && rm -rf /var/lib/apt/lists/* \
    && sed -i 's!/var/www/html!/var/www/baikal/html!g' /etc/apache2/sites-available/000-default.conf \
    && a2enmod rewrite
COPY seed.php /usr/local/bin/calendar-seed.php
COPY entrypoint.sh /usr/local/bin/calendar-entrypoint
RUN chmod +x /usr/local/bin/calendar-entrypoint
ENTRYPOINT ["calendar-entrypoint"]
CMD ["apache2-foreground"]
