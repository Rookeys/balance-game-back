#!/bin/bash
# stack.sh — docker compose 스택 관리 스크립트
# 사용법: ./stack.sh [명령] [서비스명(선택)]

COMPOSE_FILE="/root/docker-compose.yml"
ENV_FILE="/root/.env"
DC="sudo docker compose -f $COMPOSE_FILE --env-file $ENV_FILE"

SERVICES="nginx redis-master redis-slave mysql jenkins postgres"

usage() {
    cat <<EOF
사용법: $(basename "$0") <명령> [서비스명]

명령:
  up        [서비스]   전체 또는 특정 서비스 시작
  down                 전체 스택 중지 및 제거
  restart   [서비스]   전체 또는 특정 서비스 재시작
  logs      [서비스]   로그 출력 (Ctrl+C로 종료)
  ps / status          컨테이너 상태 확인
  pull                 모든 이미지 최신 버전 pull

서비스 목록: $SERVICES
EOF
}

case "${1:-}" in
    up|start)
        $DC up -d ${2:-}
        ;;
    down|stop)
        $DC down
        ;;
    restart)
        $DC restart ${2:-}
        ;;
    logs)
        $DC logs -f --tail=100 ${2:-}
        ;;
    ps|status)
        $DC ps
        ;;
    pull)
        $DC pull
        ;;
    *)
        usage
        exit 1
        ;;
esac
