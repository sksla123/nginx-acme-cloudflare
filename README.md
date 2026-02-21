# 🌐 Nginx + acme.sh + Cloudflare DNS-01 (Docker)

`nginx:alpine` 기반 컨테이너에 `acme.sh`를 내장하여
**Cloudflare DNS-01 챌린지로 와일드카드 인증서를 자동 발급 및 갱신**하는 스택입니다.

* Nginx 설정, SSL 산출물, acme storage를 분리 마운트
* 컨테이너 재생성 시에도 계정/인증서 상태 유지
* Cloudflare API 토큰 부팅 시 검증

---

## 📁 Directory Structure

```text
project/
├── build/
│   ├── Dockerfile               # nginx:alpine + runtime tools
│   └── entrypoint.sh            # Restore → Bootstrap → Issue → Install → Loop
├── acme/                        # /root/.acme.sh (acme storage)
├── nginx/                       # /etc/nginx 전체 마운트
├── ssl/                         # /etc/nginx/ssl (최종 key/fullchain)
├── secrets/
│   └── cloudflare-api-token.txt
└── docker-compose.yaml
```

---

## 🧠 Runtime Flow (Entrypoint Logic)

컨테이너 시작 시 다음 순서로 실행됩니다.

### 1️⃣ Restore Nginx Config

* `/etc/nginx`가 비어 있으면 (`ssl/` 제외)
* 이미지 기본 설정을 `/etc/nginx_default`에서 복구

---

### 2️⃣ acme.sh 설치 및 업데이트

* `acme.sh`가 없으면 자동 설치
* `ACME_AUTOUPDATE=true`면 auto-upgrade 수행

---

### 3️⃣ Cloudflare Token 로드 및 검증

* Docker secret `/run/secrets/cf_api_token` 읽기
* `CF_Token` export
* `BOOTSTRAP_VALIDATE_CF_TOKEN=true`면 API 검증 수행

---

### 4️⃣ Domain Set Loop (핵심 로직)

`ACME_DOMAIN_SETS`는 세미콜론(`;`) 단위로 분리됩니다.

예:

```
example.com *.example.com;
api.example.com;
```

각 세트에 대해:

1. 기존 SSL 파일 존재 여부 확인
2. 없으면 acme storage 복구 시도
3. 없으면 `--issue --dns dns_cf` 신규 발급
4. 성공 시 `nginx -s reload`

---

### 5️⃣ Maintenance Loop

* Nginx 실행
* `ACME_RENEWAL_INTERVAL` 주기로:

```
acme.sh --cron
```

실행

---

## 🛠️ Environment Variables

| 변수                           | 필수  | 기본값              | 설명                               |
| ---------------------------- | --- | ---------------- | -------------------------------- |
| **ACME_DOMAIN_SETS**         | YES | -                | 세미콜론 구분 발급 세트                    |
| **ACME_EMAIL**               | YES | -                | 계정 이메일                           |
| ACME_SSL_DIR                 | NO  | `/etc/nginx/ssl` | 설치 경로                            |
| ACME_KEY_TYPE                | NO  | `ec-256`         | 키 타입                             |
| ACME_CA                      | NO  | `letsencrypt`    | CA 선택                            |
| ACME_FORCE_REISSUE           | NO  | `false`          | 강제 재발급                           |
| ACME_AUTOUPDATE              | NO  | `true`           | acme.sh auto upgrade             |
| ACME_VERBOSE                 | NO  | `false`          | debug 모드                         |
| ACME_DNS_PROPAGATION_SECONDS | NO  | `120`            | DNS 대기 시간                        |
| ACME_RENEWAL_INTERVAL        | NO  | `12h`            | 갱신 루프 주기                         |
| BOOTSTRAP_VALIDATE_CF_TOKEN  | NO  | `true`           | 토큰 즉시 검증                         |
| **ACME_FORCE_IPV4**          | NO  | `false`          | 발급/갱신 시 IPv4 강제 (`--force-ipv4`) |

---

## 🔵 ACME_FORCE_IPV4 동작 설명

`ACME_FORCE_IPV4=true` 설정 시:

* 신규 발급 (`--issue`)
* 갱신 루프 (`--cron`)

모두 `--force-ipv4` 플래그가 주입됩니다.

IPv6 DNS 경로 문제, AAAA 라우팅 문제 환경에서 안정적으로 동작합니다.

---

## 📄 docker-compose.yaml (Current Structure)

```yaml
version: "3.9"

services:
  nginx-acme:
    build:
      context: ./build
      dockerfile: Dockerfile
    image: sksla-nginx-acme:v0.1
    container_name: nginx-acme

    ports:
      - "80:80"
      - "443:443"

    environment:
      ACME_DOMAIN_SETS: "example.com *.example.com; api.example.com;"
      ACME_EMAIL: "admin@example.com"
      ACME_CA: "letsencrypt"
      ACME_KEY_TYPE: "ec-256"
      ACME_DNS_PROPAGATION_SECONDS: "120"
      ACME_FORCE_REISSUE: "false"
      ACME_FORCE_IPV4: "true"

    volumes:
      - ./nginx:/etc/nginx
      - ./ssl:/etc/nginx/ssl
      - ./acme:/root/.acme.sh

    networks:
      - ngx-net

    secrets:
      - cf_api_token

    restart: always

networks:
  ngx-net:
    external: true

secrets:
  cf_api_token:
    file: ./secrets/cloudflare-api-token.txt
```

---

## 🚀 Setup

### 1️⃣ 네트워크 생성

```bash
docker network create ngx-net
```

### 2️⃣ 디렉토리 준비

```bash
mkdir -p ./acme ./nginx/conf.d ./ssl ./secrets
```

### 3️⃣ Cloudflare Token 저장

`./secrets/cloudflare-api-token.txt`

* 최소 권한: Zone:DNS:Edit
* 한 줄로 토큰만 저장

```bash
chmod 600 ./secrets/cloudflare-api-token.txt
```

### 4️⃣ 실행

```bash
docker compose up --build -d
docker logs -f nginx-acme
```

---

## 🔑 Certificate Naming Convention

`ACME_DOMAIN_SETS`는 **세미콜론(`;`)으로 구분된 “세트(Set)”들의 목록**입니다.
각 세트 내부에서는 **공백으로 도메인들을 나열**합니다.

* **세트 안에 `*.` 와일드카드가 하나라도 포함되면** → 파일명은 `__.{base-domain}` 규칙을 사용합니다.
* **세트가 와일드카드 없이 단일 도메인만 포함하면** → 파일명은 `{domain}` 그대로 사용합니다.
* 인증서는 각 세트의 **PRIMARY_DOMAIN(세트에서 첫 번째 도메인)** 기준으로 `--install-cert -d <PRIMARY_DOMAIN>`가 수행됩니다.

### ✅ 파일명 규칙 요약

| 세트 유형                      | 파일명(prefix)        | 산출물                                                    |
| -------------------------- | ------------------ | ------------------------------------------------------ |
| Wildcard 포함 세트             | `__.{base-domain}` | `__.domain.com.fullchain.pem`, `__.domain.com.key.pem` |
| Wildcard 미포함(단일/멀티 SAN) 세트 | `{PRIMARY_DOMAIN}` | `domain.com.fullchain.pem`, `domain.com.key.pem`       |

> `base-domain`은 세트의 첫 도메인(Primary)에서 `*.`를 제거한 값입니다.
> 예: `PRIMARY_DOMAIN=*.example.com` → `base-domain=example.com`

---

### 1) Single Set 예시 (Wildcard 포함)

```bash
ACME_DOMAIN_SETS="example.com *.example.com;"
```

→ 생성되는 파일:

```text
ssl/__.example.com.fullchain.pem
ssl/__.example.com.key.pem
```

---

### 2) Single Set 예시 (Wildcard 없음, 단일 도메인)

```bash
ACME_DOMAIN_SETS="api.example.com;"
```

→ 생성되는 파일:

```text
ssl/api.example.com.fullchain.pem
ssl/api.example.com.key.pem
```

---

### 3) Single Set 예시 (Wildcard 없음, 멀티 SAN)

세트 내부에 여러 도메인을 넣으면 **하나의 인증서에 SAN으로 묶여 발급**됩니다.
이때 파일명은 **세트의 첫 도메인(PRIMARY_DOMAIN)** 기준입니다.

```bash
ACME_DOMAIN_SETS="api.example.com www.example.com;"
```

→ 생성되는 파일:

```text
ssl/api.example.com.fullchain.pem
ssl/api.example.com.key.pem
```

---

### 4) ✅ Multiple Sets 예시 (여러 세트를 한 번에)

세미콜론으로 세트를 나누고, 각 세트 안에 필요한 도메인을 공백으로 넣습니다.

```bash
ACME_DOMAIN_SETS="\
example.com *.example.com; \
ddns.example.com *.ddns.example.com; \
nb.example.com *.nb.example.com netbird.example.com; \
api.example.com; \
"
```

각 세트별 파일 산출 결과:

1. `example.com *.example.com;`
   →

```text
ssl/__.example.com.fullchain.pem
ssl/__.example.com.key.pem
```

2. `ddns.example.com *.ddns.example.com;`
   →

```text
ssl/__.ddns.example.com.fullchain.pem
ssl/__.ddns.example.com.key.pem
```

3. `nb.example.com *.nb.example.com netbird.example.com;`

* 와일드카드 포함 → `__.nb.example.com`으로 생성
  →

```text
ssl/__.nb.example.com.fullchain.pem
ssl/__.nb.example.com.key.pem
```

4. `api.example.com;`
   →

```text
ssl/api.example.com.fullchain.pem
ssl/api.example.com.key.pem
```

---

### ⚠️ Important Notes (운영 시 주의)

* 세트 내 **첫 번째 도메인이 PRIMARY_DOMAIN**이므로, 파일명/설치 기준이 됩니다.

  * 예: `nb.example.com *.nb.example.com netbird.example.com;` → PRIMARY는 `nb.example.com`
* 와일드카드를 쓰는 세트는 **Nginx 설정에서 항상 `__.base-domain` 파일을 참조**해야 합니다.
* 도메인 세트 문자열은 공백/세미콜론을 포함하므로, **docker-compose에서는 따옴표로 감싸는 것을 권장**합니다.

```yaml
environment:
  ACME_DOMAIN_SETS: "example.com *.example.com; api.example.com;"
```

---


## 🧩 Nginx Config Example

```nginx
server {
    listen 443 ssl;
    server_name example.com *.example.com;

    ssl_certificate     /etc/nginx/ssl/__.example.com.fullchain.pem;
    ssl_certificate_key /etc/nginx/ssl/__.example.com.key.pem;

    location / {
        return 200 "ok\n";
    }
}
```

---

## 🔍 Operational Notes

* `./acme`는 계정/인증서 캐시를 포함하므로 삭제하지 않는 것이 좋습니다.
* 발급 성공 시 자동으로 `nginx -s reload` 실행
* 세트 단위로 처리되므로 일부 도메인 실패 시 전체가 중단되지 않을 수 있음
* `ACME_FORCE_REISSUE=true`는 API rate limit에 영향을 줄 수 있으므로 사용 후 반드시 false로 끄고 재시작해야 함.

---