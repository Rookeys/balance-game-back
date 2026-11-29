#!/bin/bash
# PostgreSQL 18+ 볼륨 경로 수정 (data 서브디렉토리 → 상위 디렉토리 마운트)
set -euo pipefail

[[ $EUID -ne 0 ]] && { echo "sudo로 실행해주세요: sudo bash $0"; exit 1; }

COMPOSE_FILE="/root/docker-compose.yml"

# /root/docker-compose.yml 수정
sed -i 's|/root/postgres/data:/var/lib/postgresql/data|/root/postgres:/var/lib/postgresql|g' "$COMPOSE_FILE"
echo "[/root] 수정 완료"

# /home/lab303/docker-compose.yml 수정
sed -i 's|/root/postgres/data:/var/lib/postgresql/data|/root/postgres:/var/lib/postgresql|g' /home/lab303/docker-compose.yml
echo "[/home/lab303] 수정 완료"

# upgrade_compose.sh 수정 (다음 실행 시 반영)
sed -i 's|/root/postgres/data:/var/lib/postgresql/data|/root/postgres:/var/lib/postgresql|g' /home/lab303/upgrade_compose.sh
echo "[upgrade_compose.sh] 수정 완료"

# postgres 재시작
docker compose -f "$COMPOSE_FILE" --env-file /root/.env up -d postgres

echo ""
echo "대기 중 (20초)..."
sleep 20

# 확인
echo "--- postgres 상태 ---"
docker ps --filter name=^postgres$ --format "{{.Names}}\t{{.Status}}"
echo "--- pg_isready ---"
docker exec postgres pg_isready 2>&1 || echo "아직 초기화 중"
echo "--- postgres 버전 ---"
docker exec postgres postgres --version 2>&1 || true
