# syntax=docker/dockerfile:1.7

ARG NGINX_VERSION=1.30.9-alpine3.24
FROM nginx:${NGINX_VERSION}

# Upgrade Alpine packages to pick up latest security fixes and install gettext (envsubst)
RUN apk upgrade --no-cache \
    && apk add --no-cache gettext curl

# Remove default site config and prepare mount points owned by non-root nginx user (UID/GID 101)
RUN rm -rf /etc/nginx/conf.d/* \
    && mkdir -p /var/www/html/pub/static /var/www/html/pub/media /etc/nginx/templates /tmp/conf.d \
    && chown -R nginx:nginx /var/www/html/pub /var/cache/nginx /var/run /tmp/conf.d

COPY --chown=root:nginx --chmod=0444 nginx.conf /etc/nginx/nginx.conf
COPY --chown=root:nginx --chmod=0444 default.conf.template /etc/nginx/templates/default.conf.template
COPY --chown=root:nginx --chmod=0555 entrypoint.sh /usr/local/bin/nginx-entrypoint.sh

USER nginx

EXPOSE 8080 8443

HEALTHCHECK --interval=15s --timeout=5s --start-period=10s --retries=3 \
    CMD curl -kfsS https://127.0.0.1:8443/nginx-health >/dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/nginx-entrypoint.sh"]
