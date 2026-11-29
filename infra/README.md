# infra

서버 인프라 구성 파일 모음입니다.

## 스택 구성

| 서비스 | 이미지 | 포트 |
|--------|--------|------|
| nginx | nginx:1.28 | 80, 443, 3128 |
| redis-master | redis:8.12 | 6379 |
| redis-slave | redis:8.12 | 6380 |
| mysql | mysql:8.4 | 3306 |
| jenkins | jenkins/jenkins:2.580.3-lts | 8080, 50000 |
| postgres | postgres:18.7 | 5432 |

## 환경변수

실제 운영 시 `/root/.env` 파일에 아래 항목을 설정합니다. 이 파일은 git에 포함하지 않습니다.

```
MYSQL_ROOT_PASSWORD=...
MYSQL_DATABASE=balancegame
POSTGRES_USER=postgres
POSTGRES_PASSWORD=...
POSTGRES_DB=postgres
```

## 사용법

```bash
# 전체 스택 시작
./stack.sh up

# 특정 서비스 재시작
./stack.sh restart nginx

# 로그 확인
./stack.sh logs jenkins

# 상태 확인
./stack.sh ps
```

## 최초 구성 순서

```bash
# 1. 버전 업그레이드 및 전체 구성
sudo bash upgrade_compose.sh

# 2. MySQL 인증 플러그인 마이그레이션 (8.0 → 8.4 이후)
sudo bash fix_mysql_auth.sh

# 3. PostgreSQL 볼륨 경로 수정 (18+ 신규 구조)
sudo bash fix_postgres_volume.sh
```
