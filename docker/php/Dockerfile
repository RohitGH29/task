# syntax=docker/dockerfile:1.7

# -----------------------------------------------------------------------------
# Pinned versions aligned with Adobe Commerce / Magento Open Source 2.4.9
# System Requirements: PHP 8.5, Composer 2.10, MariaDB 12.3, OpenSearch 3,
# Valkey 9, nginx 1.30.
# -----------------------------------------------------------------------------
ARG PHP_VERSION=8.5.14-fpm-alpine3.25
ARG COMPOSER_VERSION=2.10.3
ARG MAGENTO_VERSION=2.4.9
# SHA-256 of https://github.com/magento/magento2/archive/refs/tags/2.4.9.tar.gz
ARG MAGENTO_SHA256=d0d6538a27ab4c5cbe547827c417ba88b1dce0713730d23c3a58063ae540a6da

# =============================================================================
# Stage 1: Hardened runtime base (shared libs only, no compilers or headers)
# =============================================================================
FROM php:${PHP_VERSION} AS base

RUN apk upgrade --no-cache \
    && apk add --no-cache \
        fcgi \
        freetype \
        icu-libs \
        libjpeg-turbo \
        libpng \
        libwebp \
        libxslt \
        libzip \
        zlib

# =============================================================================
# Stage 2: Compile PHP extensions required by Magento 2.4.9
# =============================================================================
FROM base AS ext-builder

RUN apk add --no-cache --virtual .build-deps \
        $PHPIZE_DEPS \
        freetype-dev \
        icu-dev \
        libjpeg-turbo-dev \
        libpng-dev \
        libwebp-dev \
        libxml2-dev \
        libxslt-dev \
        libzip-dev \
        linux-headers \
        zlib-dev \
    && docker-php-ext-configure gd \
        --with-freetype \
        --with-jpeg \
        --with-webp \
    && docker-php-ext-install -j"$(nproc)" \
        bcmath \
        ftp \
        gd \
        intl \
        pcntl \
        pdo_mysql \
        soap \
        sockets \
        xsl \
        zip \
    && apk del .build-deps

# =============================================================================
# Stage 3: Fetch Magento Open Source source archive & install production deps
# =============================================================================
FROM ext-builder AS app-builder

ARG MAGENTO_VERSION
ARG MAGENTO_SHA256

COPY --from=composer:2.10.3 /usr/bin/composer /usr/bin/composer

RUN apk add --no-cache \
        curl \
        tar \
        unzip

WORKDIR /build

# Download official Magento Open Source release tarball and verify checksum.
# This avoids requiring repo.magento.com keys for public Open Source installs.
RUN set -eux; \
    curl -fsSL "https://github.com/magento/magento2/archive/refs/tags/${MAGENTO_VERSION}.tar.gz" -o /tmp/magento.tar.gz; \
    echo "${MAGENTO_SHA256}  /tmp/magento.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/magento.tar.gz --strip-components=1 -C /build; \
    rm -f /tmp/magento.tar.gz

# Install production Composer dependencies only.
# Optional BuildKit secret "composer_auth" allows private packages / repo.magento.com
# keys without ever storing auth.json in Git or any image layer.
RUN --mount=type=secret,id=composer_auth,required=false,target=/tmp/composer_auth.json \
    --mount=type=cache,target=/tmp/composer-cache \
    set -eux; \
    if [ -s /tmp/composer_auth.json ]; then \
        export COMPOSER_AUTH="$(cat /tmp/composer_auth.json)"; \
    fi; \
    COMPOSER_HOME=/tmp/composer-cache \
    COMPOSER_MEMORY_LIMIT=-1 \
    composer install \
        --no-dev \
        --prefer-dist \
        --no-interaction \
        --optimize-autoloader \
        --no-progress; \
    COMPOSER_HOME=/tmp/composer-cache \
    COMPOSER_MEMORY_LIMIT=-1 \
    composer update \
        --no-dev \
        --prefer-dist \
        --no-interaction \
        --optimize-autoloader \
        --no-progress \
        --with-all-dependencies \
        composer/composer \
        guzzlehttp/guzzle \
        mtdowling/jmespath.php \
        phpseclib/phpseclib \
        symfony/cache \
        symfony/http-foundation \
        symfony/http-kernel \
        symfony/mailer \
        symfony/mime \
        symfony/yaml \
        web-token/jwt-framework \
        webonyx/graphql-php; \
    rm -rf /build/dev/tests /build/var/cache/* /build/var/page_cache/* /build/var/log/* /build/auth.json; \
    mkdir -p /build/var /build/generated /build/pub/media /build/pub/static /build/app/etc; \
    chmod +x /build/bin/magento

# =============================================================================
# Stage 4: Final lean, non-root runtime image (no Composer, no build tools)
# =============================================================================
FROM base AS runtime

# Copy only compiled PHP extensions and their loader configs from ext-builder
COPY --from=ext-builder /usr/local/lib/php/extensions/ /usr/local/lib/php/extensions/
COPY --from=ext-builder /usr/local/etc/php/conf.d/ /usr/local/etc/php/conf.d/

# Hardened PHP and PHP-FPM configuration
COPY php.ini /usr/local/etc/php/conf.d/99-magento.ini
COPY zz-docker-fpm.conf /usr/local/etc/php-fpm.d/zz-docker-fpm.conf

WORKDIR /var/www/html

# Immutable application code owned by root:www-data (read-only to PHP worker!)
COPY --from=app-builder --chown=root:www-data /build /var/www/html

# Mutable runtime directories owned by www-data (UID/GID 82).
# Docker preserves this ownership when seeding empty named volumes on first mount.
RUN mkdir -p \
        /var/www/html/app/etc \
        /var/www/html/var \
        /var/www/html/generated \
        /var/www/html/pub/media \
        /var/www/html/pub/static \
    && chown -R www-data:www-data \
        /var/www/html/app/etc \
        /var/www/html/var \
        /var/www/html/generated \
        /var/www/html/pub/media \
        /var/www/html/pub/static \
    && chmod 0555 /var/www/html/bin/magento

COPY --chown=root:www-data --chmod=0555 scripts/install.sh /usr/local/bin/magento-install
COPY --chown=root:www-data --chmod=0555 scripts/cron.sh /usr/local/bin/magento-cron

# Run strictly as non-root www-data (UID 82, GID 82)
USER www-data

EXPOSE 9000

HEALTHCHECK --interval=15s --timeout=5s --start-period=20s --retries=5 \
    CMD SCRIPT_NAME=/fpm-ping SCRIPT_FILENAME=/fpm-ping REQUEST_METHOD=GET cgi-fcgi -bind -connect 127.0.0.1:9000 | grep -q pong || exit 1

CMD ["php-fpm", "-F"]
