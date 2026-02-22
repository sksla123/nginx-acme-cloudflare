FROM nginx:1.29.5-alpine-slim

RUN apk add --no-cache \
    bash \
    curl \
    openssl \
    ca-certificates \
    socat

# -------------------------
# Nginx default backup
# -------------------------
RUN mkdir -p /etc/nginx_default \
 && cp -pRP /etc/nginx/* /etc/nginx_default/

# -------------------------
# Entrypoint
# -------------------------
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

CMD ["/entrypoint.sh"]
