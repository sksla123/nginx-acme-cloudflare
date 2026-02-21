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

| 유형          | 파일명                           |
| ----------- | ----------------------------- |
| Wildcard 포함 | `__.domain.com.fullchain.pem` |
| Wildcard 포함 | `__.domain.com.key.pem`       |
| 단일 도메인      | `domain.com.fullchain.pem`    |
| 단일 도메인      | `domain.com.key.pem`          |

예:

```
ACME_DOMAIN_SETS="example.com *.example.com;"
```

→

```
ssl/__.example.com.fullchain.pem
ssl/__.example.com.key.pem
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