#!/bin/bash
set -e

export HOME="/root"

### =========================
### Paths
### =========================
ACME_HOME="/root/.acme.sh"
ACME="$ACME_HOME/acme.sh"

### =========================
### Environment Configuration
### =========================
# 1. ACME Core Config
ACME_DOMAIN_SETS="${ACME_DOMAIN_SETS:-}"
ACME_EMAIL="${ACME_EMAIL:?ACME_EMAIL is required}"
ACME_SSL_DIR="${ACME_SSL_DIR:-/etc/nginx/ssl}"
ACME_KEY_TYPE="${ACME_KEY_TYPE:-ec-256}"
ACME_CA="${ACME_CA:-letsencrypt}"

# 2. ACME Behavior Config
ACME_FORCE_REISSUE="${ACME_FORCE_REISSUE:-false}"
ACME_AUTOUPDATE="${ACME_AUTOUPDATE:-true}"
ACME_VERBOSE="${ACME_VERBOSE:-false}"
ACME_DNS_PROPAGATION_SECONDS="${ACME_DNS_PROPAGATION_SECONDS:-120}"
ACME_RENEWAL_INTERVAL="${ACME_RENEWAL_INTERVAL:-12h}"

# 3. Bootstrap Config
BOOTSTRAP_VALIDATE_CF_TOKEN="${BOOTSTRAP_VALIDATE_CF_TOKEN:-true}"

### =========================
### 0. Restore Nginx Config
### =========================
if [ -z "$(ls -A /etc/nginx | grep -vE '^ssl$')" ]; then
    echo "[INFO] /etc/nginx is empty (ignoring 'ssl' dir). Restoring from /etc/nginx_default..." >&2
    cp -pRPn /etc/nginx_default/* /etc/nginx/
fi

### =========================
### 1. Setup acme.sh
### =========================
if [ ! -x "$ACME" ]; then
  echo "[INFO] acme.sh not found. Installing..." >&2
  curl https://get.acme.sh | sh
fi

if [ "$ACME_AUTOUPDATE" = "true" ]; then
    "$ACME" --upgrade --auto-upgrade >/dev/null 2>&1 || true
else
    "$ACME" --upgrade --auto-upgrade 0 >/dev/null 2>&1 || true
fi

### =========================
### 2. Cloudflare Token Check
### =========================
# acme.sh는 내부적으로 CF_Token 변수를 사용하므로 export 필요
export CF_Token="$(cat /run/secrets/cf_api_token)"

if [ "$BOOTSTRAP_VALIDATE_CF_TOKEN" = "true" ]; then
  echo "[INFO] Validating Cloudflare API token..." >&2
  curl -fsSL -H "Authorization: Bearer $CF_Token" \
    https://api.cloudflare.com/client/v4/user/tokens/verify \
    | grep -q '"success":true' \
    || { echo "[ERROR] Invalid Cloudflare API token" >&2; exit 1; }
fi

### =========================
### 3. Loop Through Domain Sets
### =========================
mkdir -p "$ACME_SSL_DIR"

ACME_LOG_FLAGS=""
[ "$ACME_VERBOSE" = "true" ] && ACME_LOG_FLAGS="--debug --log"
ACME_FORCE_FLAG=""
[ "$ACME_FORCE_REISSUE" = "true" ] && ACME_FORCE_FLAG="--force"

if [ -z "$ACME_DOMAIN_SETS" ]; then
    echo "[ERROR] ACME_DOMAIN_SETS is empty." >&2
    exit 1
fi

# 세미콜론(;)을 줄바꿈으로 치환하여 루프 실행
echo "$ACME_DOMAIN_SETS" | tr ';' '\n' | while read -r current_set; do
    [ -z "$current_set" ] && continue
    current_set=$(echo "$current_set" | xargs)
    
    echo "---------------------------------------------------"
    echo "[INFO] Processing Set: $current_set"
    
    DOMAINS_CMD=""
    PRIMARY_DOMAIN=""
    IS_WILDCARD=false
    
    for d in $current_set; do
        DOMAINS_CMD="$DOMAINS_CMD -d $d"
        [ -z "$PRIMARY_DOMAIN" ] && PRIMARY_DOMAIN="$d"
        if echo "$d" | grep -q "\*"; then
            IS_WILDCARD=true
        fi
    done

    # [작명 로직] __ 사용
    if [ "$IS_WILDCARD" = "true" ]; then
        CLEAN_DOMAIN=$(echo "$PRIMARY_DOMAIN" | sed 's/^\*\.//')
        CERT_NAME="__.${CLEAN_DOMAIN}"
    else
        CERT_NAME="${PRIMARY_DOMAIN}"
    fi

    echo "[INFO] Primary: $PRIMARY_DOMAIN | Filename: ${CERT_NAME}.fullchain.pem"

    # --- 발급/복구 로직 ---
    NEED_ISSUE=false

    if [ "$ACME_FORCE_REISSUE" = "true" ]; then
        echo "[INFO] ACME_FORCE_REISSUE is true."
        NEED_ISSUE=true
    elif [ ! -f "$ACME_SSL_DIR/${CERT_NAME}.fullchain.pem" ]; then
        echo "[INFO] Certificate ($CERT_NAME) missing. Checking storage..."
        
        if "$ACME" --install-cert -d "$PRIMARY_DOMAIN" \
            --key-file       "$ACME_SSL_DIR/${CERT_NAME}.key.pem" \
            --fullchain-file "$ACME_SSL_DIR/${CERT_NAME}.fullchain.pem" \
            --reloadcmd      "nginx -s reload || true"; then
            echo "[INFO] Restored $CERT_NAME from storage."
            NEED_ISSUE=false
        else
            echo "[INFO] Not found in storage. Need issuance."
            NEED_ISSUE=true
        fi
    else
        echo "[INFO] Valid certificate found ($CERT_NAME). Skipping."
        NEED_ISSUE=false
    fi

    # 발급(Issue) 실행
    if [ "$NEED_ISSUE" = "true" ]; then
        echo "[INFO] Issuing certificate for $CERT_NAME..."
        "$ACME" --set-default-ca --server "$ACME_CA"

        if "$ACME" --issue \
            --dns dns_cf \
            --dnssleep "$ACME_DNS_PROPAGATION_SECONDS" \
            $DOMAINS_CMD \
            --keylength "$ACME_KEY_TYPE" \
            --accountemail "$ACME_EMAIL" \
            $ACME_FORCE_FLAG \
            $ACME_LOG_FLAGS; then
            
            echo "[INFO] Issuance successful. Installing..."
            "$ACME" --install-cert -d "$PRIMARY_DOMAIN" \
                --key-file       "$ACME_SSL_DIR/${CERT_NAME}.key.pem" \
                --fullchain-file "$ACME_SSL_DIR/${CERT_NAME}.fullchain.pem" \
                --reloadcmd      "nginx -s reload || true"
        else
            echo "[ERROR] Failed to issue certificate for $CERT_NAME."
        fi
    fi
done

### =========================
### 4. Start Nginx
### =========================
echo "---------------------------------------------------"
echo "[INFO] Starting Nginx..." >&2
nginx -t
nginx -g "daemon off;" &
NGINX_PID=$!

### =========================
### 5. Maintenance Loop
### =========================
INTERVAL_SEC=$(echo "$ACME_RENEWAL_INTERVAL" | awk \
  '/s$/ {print substr($0,1,length($0)-1)} \
   /m$/ {print substr($0,1,length($0)-1)*60} \
   /h$/ {print substr($0,1,length($0)-1)*3600} \
   /d$/ {print substr($0,1,length($0)-1)*86400} \
   !/[smhd]$/ {print $0}')
[ -z "$INTERVAL_SEC" ] && INTERVAL_SEC=43200

echo "[INFO] Entering maintenance loop (Interval: ${INTERVAL_SEC}s)" >&2

while true; do
  if ! kill -0 $NGINX_PID 2>/dev/null; then
    echo "[ERROR] Nginx process died. Exiting..." >&2
    exit 1
  fi
  "$ACME" --cron --home "$ACME_HOME" $ACME_LOG_FLAGS
  sleep "$INTERVAL_SEC"
done
