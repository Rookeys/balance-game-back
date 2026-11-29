#!/bin/bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()  { echo -e "${GREEN}[+]${NC} $1"; }
info() { echo -e "${BLUE}[i]${NC} $1"; }
warn() { echo -e "${YELLOW}[!]${NC} $1"; }
err()  { echo -e "${RED}[x]${NC} $1"; exit 1; }

[[ $EUID -ne 0 ]] && err "root 권한으로 실행해주세요: sudo bash $0"

COMPOSE_FILE="/root/docker-compose.yml"
ENV_FILE="/root/.env"
BACKUP_DIR="/home/lab303"

# ─────────────────────────────────────────────────────────────
# STEP 1. MySQL 백업 (8.0 → 8.4 업그레이드 전 필수)
# ─────────────────────────────────────────────────────────────
log "=== [1/7] MySQL 전체 백업 (업그레이드 전) ==="
BACKUP_FILE="${BACKUP_DIR}/mysql_backup_$(date +%Y%m%d_%H%M%S).sql"
docker exec mysql bash -c 'mysqldump -u root -p"$MYSQL_ROOT_PASSWORD" --all-databases --single-transaction --routines --triggers' \
    > "$BACKUP_FILE" 2>/dev/null
info "백업 완료: $BACKUP_FILE  ($(du -sh "$BACKUP_FILE" | cut -f1))"

# ─────────────────────────────────────────────────────────────
# STEP 2. PostgreSQL 환경변수 추가 (/root/.env)
# ─────────────────────────────────────────────────────────────
log "=== [2/7] PostgreSQL 환경변수 설정 ==="
if ! grep -q "^POSTGRES_PASSWORD=" "$ENV_FILE" 2>/dev/null; then
    PG_PASS=$(openssl rand -base64 32 | tr -d '=+/\n' | head -c 32)
    printf '\n# PostgreSQL 18.7\nPOSTGRES_USER=postgres\nPOSTGRES_PASSWORD=%s\nPOSTGRES_DB=postgres\n' "$PG_PASS" >> "$ENV_FILE"
    echo ""
    warn "======================================================"
    warn "PostgreSQL 비밀번호가 생성됐습니다:"
    warn "  POSTGRES_PASSWORD=$PG_PASS"
    warn "이 정보를 안전한 곳에 보관하세요."
    warn "======================================================"
    echo ""
else
    info "PostgreSQL 환경변수 이미 존재 — 건너뜀"
fi

# ─────────────────────────────────────────────────────────────
# STEP 3. PostgreSQL 데이터 디렉토리 생성
# ─────────────────────────────────────────────────────────────
log "=== [3/7] PostgreSQL 데이터 디렉토리 준비 ==="
mkdir -p /root/postgres/data
info "/root/postgres/data 준비 완료"

# ─────────────────────────────────────────────────────────────
# STEP 4. docker-compose.yml 업데이트
# ─────────────────────────────────────────────────────────────
log "=== [4/7] /root/docker-compose.yml 업데이트 ==="
cp "${COMPOSE_FILE}" "${COMPOSE_FILE}.bak.$(date +%Y%m%d_%H%M%S)"
info "기존 compose 파일 백업 완료"

cat > "$COMPOSE_FILE" <<'COMPOSE_EOF'
name: root

services:

  # ── Nginx 1.28 (stable) ──────────────────────────────────────
  nginx:
    image: nginx:1.28
    container_name: nginx
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "80:80"
      - "443:443"
      - "3128:3128"
    volumes:
      - /etc/letsencrypt:/etc/letsencrypt:ro
      - /root/nginx/certbot/www:/var/www/certbot
      - /root/nginx/conf/nginx.conf:/etc/nginx/nginx.conf:ro
      - /root/nginx/conf/balancegame.site.conf:/etc/nginx/conf.d/balancegame.site.conf:ro
      - /root/nginx/conf/forward-proxy.conf:/etc/nginx/conf.d/forward-proxy.conf:ro
    command: >
      /bin/sh -c
      'while :; do sleep 6h & wait $${!}; nginx -s reload; done & nginx -g "daemon off;"'
    healthcheck:
      test: ["CMD-SHELL", "wget -q --spider http://localhost/ 2>&1 | grep -v 'failed' || nginx -t"]
      interval: 30s
      timeout: 10s
      retries: 3

  # ── Redis 8.12 Master ─────────────────────────────────────────
  redis-master:
    image: redis:8.12
    container_name: redis-master
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "6379:6379"
    volumes:
      - /root/redis/master:/data
    command: ["redis-server", "--appendonly", "yes"]
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5

  # ── Redis 8.12 Slave ──────────────────────────────────────────
  redis-slave:
    image: redis:8.12
    container_name: redis-slave
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "6380:6379"
    depends_on:
      redis-master:
        condition: service_healthy
    volumes:
      - /root/redis/slave:/data
    command: ["redis-server", "--replicaof", "redis-master", "6379"]
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5

  # ── MySQL 8.4 LTS (auto in-place upgrade from 8.0) ───────────
  mysql:
    image: mysql:8.4
    container_name: mysql
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "3306:3306"
      - "33060:33060"
    volumes:
      - /root/mysql/conf/security.cnf:/etc/mysql/conf.d/security.cnf:ro
      - /root/mysql/data:/var/lib/mysql
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      MYSQL_DATABASE: ${MYSQL_DATABASE}
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 40s

  # ── Jenkins 2.580.3 LTS ───────────────────────────────────────
  jenkins:
    image: jenkins/jenkins:2.580.3-lts
    container_name: jenkins
    restart: unless-stopped
    user: root
    networks:
      - nginx_network
    ports:
      - "8080:8080"
      - "50000:50000"
    volumes:
      - /home/jenkins:/var/jenkins_home
      - /usr/bin/docker:/usr/bin/docker:ro
      - /var/run/docker.sock:/var/run/docker.sock
    healthcheck:
      test: ["CMD-SHELL", "curl -sf http://localhost:8080/login | grep -q 'Jenkins' || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 90s

  # ── PostgreSQL 18.7 (신규) ────────────────────────────────────
  postgres:
    image: postgres:18.7
    container_name: postgres
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "5432:5432"
    volumes:
      - /root/postgres/data:/var/lib/postgresql/data
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 30s

networks:
  nginx_network:
    name: root_nginx_network
COMPOSE_EOF

info "docker-compose.yml 작성 완료"

# /home/lab303 사본도 동기화 (상대경로 버전)
cat > /home/lab303/docker-compose.yml <<'COMPOSE_EOF2'
name: root

services:

  nginx:
    image: nginx:1.28
    container_name: nginx
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "80:80"
      - "443:443"
      - "3128:3128"
    volumes:
      - /etc/letsencrypt:/etc/letsencrypt:ro
      - ./nginx/certbot/www:/var/www/certbot
      - ./nginx/conf/nginx.conf:/etc/nginx/nginx.conf:ro
      - ./nginx/conf/balancegame.site.conf:/etc/nginx/conf.d/balancegame.site.conf:ro
      - ./nginx/conf/forward-proxy.conf:/etc/nginx/conf.d/forward-proxy.conf:ro
    command: >
      /bin/sh -c
      'while :; do sleep 6h & wait $${!}; nginx -s reload; done & nginx -g "daemon off;"'
    healthcheck:
      test: ["CMD-SHELL", "wget -q --spider http://localhost/ 2>&1 | grep -v 'failed' || nginx -t"]
      interval: 30s
      timeout: 10s
      retries: 3

  redis-master:
    image: redis:8.12
    container_name: redis-master
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "6379:6379"
    volumes:
      - ./redis/master:/data
    command: ["redis-server", "--appendonly", "yes"]
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5

  redis-slave:
    image: redis:8.12
    container_name: redis-slave
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "6380:6379"
    depends_on:
      redis-master:
        condition: service_healthy
    volumes:
      - ./redis/slave:/data
    command: ["redis-server", "--replicaof", "redis-master", "6379"]
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5

  mysql:
    image: mysql:8.4
    container_name: mysql
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "3306:3306"
      - "33060:33060"
    volumes:
      - /root/mysql/conf/security.cnf:/etc/mysql/conf.d/security.cnf:ro
      - /root/mysql/data:/var/lib/mysql
    environment:
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      MYSQL_DATABASE: ${MYSQL_DATABASE}
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 40s

  jenkins:
    image: jenkins/jenkins:2.580.3-lts
    container_name: jenkins
    restart: unless-stopped
    user: root
    networks:
      - nginx_network
    ports:
      - "8080:8080"
      - "50000:50000"
    volumes:
      - /home/jenkins:/var/jenkins_home
      - /usr/bin/docker:/usr/bin/docker:ro
      - /var/run/docker.sock:/var/run/docker.sock
    healthcheck:
      test: ["CMD-SHELL", "curl -sf http://localhost:8080/login | grep -q 'Jenkins' || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 5
      start_period: 90s

  postgres:
    image: postgres:18.7
    container_name: postgres
    restart: unless-stopped
    networks:
      - nginx_network
    ports:
      - "5432:5432"
    volumes:
      - /root/postgres/data:/var/lib/postgresql/data
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 30s

networks:
  nginx_network:
    name: root_nginx_network
COMPOSE_EOF2
chown lab303:lab303 /home/lab303/docker-compose.yml
info "/home/lab303/docker-compose.yml 동기화 완료"

# ─────────────────────────────────────────────────────────────
# STEP 5. Jenkins 수동 컨테이너 제거 (compose로 전환)
# ─────────────────────────────────────────────────────────────
log "=== [5/7] Jenkins 컨테이너 compose 전환 ==="
if docker ps -q --filter name=^jenkins$ | grep -q .; then
    docker stop jenkins
    docker rm jenkins
    info "Jenkins 수동 컨테이너 제거 완료"
else
    info "Jenkins 컨테이너 없음 — 건너뜀"
fi

# ─────────────────────────────────────────────────────────────
# STEP 6. 새 이미지 pull + compose up
# ─────────────────────────────────────────────────────────────
log "=== [6/7] 이미지 다운로드 및 서비스 재시작 ==="
info "이미지 병렬 다운로드 중..."
docker pull nginx:1.28          &
docker pull redis:8.12          &
docker pull mysql:8.4           &
docker pull jenkins/jenkins:2.580.3-lts &
docker pull postgres:18.7       &
wait
info "이미지 다운로드 완료"

warn "서비스 순차 재시작 — 약 30-60초 다운타임 발생합니다"
docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d --remove-orphans

# ─────────────────────────────────────────────────────────────
# STEP 7. 서비스 검증
# ─────────────────────────────────────────────────────────────
log "=== [7/7] 서비스 검증 ==="
echo ""
info "컨테이너 상태 대기 중 (30초)..."
sleep 30

echo ""
log "--- 컨테이너 상태 ---"
docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" ps

echo ""
log "--- 개별 서비스 헬스체크 ---"

# Nginx
if docker exec nginx nginx -t 2>&1 | grep -q "successful"; then
    log "  nginx   : OK (config test passed)"
else
    warn "  nginx   : 설정 확인 필요"
fi

# Redis
if docker exec redis-master redis-cli ping 2>/dev/null | grep -q "PONG"; then
    log "  redis   : OK (master PONG)"
else
    warn "  redis   : 응답 없음"
fi

# MySQL (업그레이드 완료까지 최대 60초 대기)
info "  mysql   : 8.0→8.4 업그레이드 대기 중 (최대 60초)..."
for i in $(seq 1 12); do
    if docker exec mysql mysqladmin ping -h localhost --silent 2>/dev/null; then
        log "  mysql   : OK (ping success)"
        break
    fi
    sleep 5
    [[ $i -eq 12 ]] && warn "  mysql   : 아직 미준비 — 'docker logs mysql' 확인 필요"
done

# PostgreSQL
for i in $(seq 1 6); do
    if docker exec postgres pg_isready 2>/dev/null | grep -q "accepting"; then
        log "  postgres: OK (accepting connections)"
        break
    fi
    sleep 5
    [[ $i -eq 6 ]] && warn "  postgres: 아직 미준비 — 'docker logs postgres' 확인 필요"
done

# Jenkins
info "  jenkins : 초기화 중 (최대 90초)..."
for i in $(seq 1 9); do
    if curl -sf http://localhost:8080/login 2>/dev/null | grep -q "Jenkins"; then
        log "  jenkins : OK (login page accessible)"
        break
    fi
    sleep 10
    [[ $i -eq 9 ]] && warn "  jenkins : 아직 미준비 — 'docker logs jenkins' 확인 필요"
done

# 최종 버전 확인
echo ""
log "=== 최종 버전 확인 ==="
echo "  nginx   : $(docker exec nginx nginx -v 2>&1)"
echo "  redis   : $(docker exec redis-master redis-server --version 2>/dev/null | awk '{print $3}')"
echo "  mysql   : $(docker exec mysql mysql --version 2>/dev/null | awk '{print $3}')"
echo "  postgres: $(docker exec postgres postgres --version 2>/dev/null)"
echo "  jenkins : $(docker exec jenkins java -jar /usr/share/jenkins/jenkins.war --version 2>/dev/null | head -1)"

echo ""
log "========================================"
log "완료! 주요 변경 사항 요약"
log "========================================"
info "- nginx   : mainline → 1.28 (stable 고정)"
info "- redis   : latest(8.6.0) → 8.12"
info "- mysql   : 8.0.45 → 8.4 LTS (데이터 자동 업그레이드)"
info "- jenkins : 2.541.1 → 2.580.3-lts (compose 추가)"
info "- postgres: 신규 18.7 추가 (port 5432)"
info ""
info "MySQL 백업 위치: $BACKUP_FILE"
info "compose 파일  : $COMPOSE_FILE"
info "환경변수 파일  : $ENV_FILE"
info ""
warn "balance-game(CI/CD 배포) 컨테이너는 compose 미포함 — 기존대로 유지"
