#!/bin/bash
# MySQL 8.0 → 8.4 auth plugin 마이그레이션
# mysql_native_password(제거됨) → caching_sha2_password
set -euo pipefail

[[ $EUID -ne 0 ]] && { echo "sudo로 실행해주세요: sudo bash $0"; exit 1; }

CONF="/root/mysql/conf/security.cnf"
ENV_FILE="/root/.env"
MYSQL_PASS=$(grep "^MYSQL_ROOT_PASSWORD=" "$ENV_FILE" | cut -d= -f2-)

log()  { echo -e "\033[0;32m[+]\033[0m $1"; }
info() { echo -e "\033[0;34m[i]\033[0m $1"; }
warn() { echo -e "\033[1;33m[!]\033[0m $1"; }

# ─── STEP 1. mysql_native_password 임시 활성화 ───────────────
log "=== [1/4] mysql_native_password 임시 활성화 ==="
if ! grep -q "mysql_native_password" "$CONF"; then
    # [mysqld] 섹션 아래에 추가
    sed -i '/^\[mysqld\]/a mysql_native_password=ON' "$CONF"
    info "설정 추가 완료"
else
    sed -i 's/mysql_native_password=OFF/mysql_native_password=ON/' "$CONF"
    info "설정 수정 완료"
fi

# ─── STEP 2. MySQL 재시작 후 대기 ────────────────────────────
log "=== [2/4] MySQL 재시작 ==="
docker compose -f /root/docker-compose.yml --env-file "$ENV_FILE" restart mysql
info "재시작 완료. 준비 대기 중..."
for i in $(seq 1 12); do
    docker exec mysql mysqladmin ping -h localhost --silent 2>/dev/null && break
    sleep 5
    [[ $i -eq 12 ]] && { echo "MySQL 기동 실패. docker logs mysql 확인 필요."; exit 1; }
done
log "MySQL 준비 완료"

# ─── STEP 3. 모든 계정 → caching_sha2_password 마이그레이션 ──
log "=== [3/4] 인증 플러그인 마이그레이션 ==="
docker exec mysql bash -c "mysql -u root -p\"$MYSQL_PASS\" 2>/dev/null <<'SQL'
-- native_password 사용 중인 계정 목록 확인
SELECT user, host, plugin FROM mysql.user WHERE plugin = 'mysql_native_password';

-- 모든 native_password 계정을 caching_sha2_password로 변경
ALTER USER (
    SELECT CONCAT(\"'\", user, \"'@'\", host, \"'\")
    FROM mysql.user
    WHERE plugin = 'mysql_native_password'
);
SQL
"

# ALTER USER 개별 실행 (서브쿼리 미지원 대응)
docker exec mysql bash -c "mysql -u root -p\"$MYSQL_PASS\" -N -e \"
    SELECT CONCAT(\\\"ALTER USER '\\\", user, \\\"'@'\\\", host, \\\"' IDENTIFIED WITH caching_sha2_password BY '\$MYSQL_PASS';\\\")
    FROM mysql.user
    WHERE plugin = 'mysql_native_password';
\" 2>/dev/null | mysql -u root -p\"$MYSQL_PASS\" 2>/dev/null"

docker exec mysql bash -c "mysql -u root -p\"$MYSQL_PASS\" -e \"FLUSH PRIVILEGES;\" 2>/dev/null"
log "마이그레이션 완료"

# 결과 확인
info "현재 계정 인증 방식:"
docker exec mysql bash -c "mysql -u root -p\"$MYSQL_PASS\" -e \"SELECT user, host, plugin FROM mysql.user;\" 2>/dev/null"

# ─── STEP 4. mysql_native_password 비활성화 → 재시작 ─────────
log "=== [4/4] mysql_native_password 비활성화 후 최종 재시작 ==="
sed -i 's/mysql_native_password=ON/mysql_native_password=OFF/' "$CONF"
info "설정 비활성화 완료"

docker compose -f /root/docker-compose.yml --env-file "$ENV_FILE" restart mysql
info "재시작 완료. 준비 대기 중..."
for i in $(seq 1 12); do
    docker exec mysql mysqladmin ping -h localhost --silent 2>/dev/null && break
    sleep 5
    [[ $i -eq 12 ]] && { echo "MySQL 기동 실패. docker logs mysql 확인 필요."; exit 1; }
done
log "MySQL 준비 완료"

# ─── 최종 검증 ───────────────────────────────────────────────
echo ""
log "=== 최종 검증 ==="
docker exec mysql bash -c "mysql -u root -p\"$MYSQL_PASS\" -e \"SELECT user, host, plugin FROM mysql.user;\" 2>/dev/null"
echo ""
info "balance-game 로그 확인 (30초 후):"
sleep 30
docker logs balance-game --tail=10 2>&1 | grep -E "ERROR|WARN|Started|HikariPool|Connected" || true

echo ""
log "완료. HikariPool 에러가 사라졌으면 정상입니다."
