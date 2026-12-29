# 에누마 macOS 서비스 운영 규칙

## 현재 사용법

저장소 루트에서 실행한다. 실제 동작은 [Makefile](../Makefile)과 [배포 스크립트](../scripts/deploy-launchd.sh)에서 확인한다. 이 문서는 Flutter Web과 Rust 서버의 배포에 적용한다. 네이티브 앱 빌드와 브리지 생성은 별도 작업이다. `make test`가 호출하는 `make verify`와 기존 검증 절차를 유지한다.

| 목적 | 현재 명령과 동작 |
| --- | --- |
| 개발 | `make run`은 현재 소스를 빌드해 개발 DB로 실행한다. 기본 포트는 8798다. |
| 개발 갱신 | `make pull-run`은 현재 브랜치를 `git pull --ff-only`로 갱신하고 실행한다. 테일넷 개발은 `make run-tailnet` 또는 `make pull-run-tailnet`을 사용한다. |
| 빌드 | `make build`로 웹과 서버를 빌드한다. |
| 운영 배포 | `make deploy`는 현재 소스를 빌드하고 launchd 서비스를 교체한다. 기본 포트는 8797다. 테일넷 배포는 `make deploy-tailnet`을 사용한다. |
| 점검 | `make deploy-status`와 `make deploy-logs`로 확인한다. 각 주소의 `/api/v1/health` 응답과 실제 웹 접속도 확인한다. |
| 중지 | `make deploy-stop`은 서비스를 중지하고 관리 중인 HTTPS 경로를 해제할 수 있다. |

- 운영 기본 경로는 `~/.local/share/enuma/`이다. 개발 DB와 운영 DB를 분리하고 배포 전 `DEPLOY_DIR`, `DEPLOY_DB` 재정의 여부를 확인한다.
- 포트는 `PORT` 지정값, 선택적 로컬 레지스트리 조회값, 앱 기본값 순으로 결정한다. 레지스트리 설치나 별도 저장소 권한을 요구하지 않는다.
- `deploy-tailnet`은 기본적으로 로컬 루프백(`127.0.0.1`) 업스트림과 Tailscale Serve HTTPS(`ts.net` 포트, `IPNExtension`이 테일넷 IPv4/IPv6 바인딩)를 사용해 소켓 충돌 없이 HTTPS를 제공한다. 평문 직접 바인딩은 `TAILNET_HTTPS=0`(로컬+테일넷 IP) 또는 `TAILNET_HTTPS=0 TAILNET_ONLY=1`(테일넷 IP 단독)을 사용한다. 일반 `deploy`는 이전 Serve 경로를 끌 수 있다. 저장된 설정을 확인하기 전에는 재배포로 상태를 점검하지 않는다.

`make update`는 기존 LaunchAgent의 주소와 DB 경로를 읽고 Serve 구성을 유지한다. `make stop`도 HTTPS 설정을 남긴다. `deploy-stop`으로 해제한 HTTPS는 `make deploy-tailnet`으로 다시 설정한다. 외부 HTTPS 접속은 별도 확인한다.

## 공통 운영 규격 v1

Python 3.9 이상과 curl이 필요하다. `make test-ops`는 임시 디렉터리에서 갱신과 복구 경로를 검사한다. 기본 추적 대상은 `origin/main`이다. 다른 대상을 쓰면 `DEPLOY_REMOTE`, `DEPLOY_BRANCH`를 지정한다. 사용자 지정 `DEPLOY_DIR`, `LAUNCHD_LABEL`은 명령마다 동일하게 지정한다. `current`와 `previous`가 설치 루트의 `releases/` 아래를 가리킨다. 롤백에는 주소가 같은 두 버전이 필요하다. DB 스키마 호환성과 백업을 먼저 확인한다.

1. `make update`는 이 Mac의 운영 배포를 최신 원격 커밋으로 갱신한다. `make deploy`는 소스를 당겨오지 않는다. 업데이트 전에 배포 브랜치와 upstream을 확인한다. 미커밋 작업, 다른 브랜치, 로컬 전용 커밋, 분기가 있으면 중단한다. 강제 초기화나 자동 stash를 하지 않는다.
2. 빠른 진행만 허용하고 가져온 원격 커밋과 HEAD를 대조한다. 갱신한 Makefile에서 기존 배포 절차를 호출한다. 이 Mac의 DB, 포트, 자동 실행, 테일넷 직접 연결 및 HTTPS 설정을 유지한다. 기존 설정이 불명확하면 서비스 교체 전에 중단한다. 첫 설치는 기본적으로 로컬에서만 실행한다.
3. 새 버전의 서버와 웹 파일을 소스 트리와 임시 경로 밖에 준비한다. 갱신 또는 빌드 실패 시 현재 버전을 유지한다. `make rollback`은 DB를 덮어쓰지 않고 호환되는 직전 정상 버전으로 복구한다.
4. `make start`, `make stop`, `make restart`는 설치한 버전만 제어한다. `make status`, `make logs`, `make health`는 조회만 한다. 필수 구성 요소가 응답하지 않으면 `health`는 실패로 종료한다.
5. 임시 데이터로 로컬 전용과 테일넷 배포를 각각 검증한다. 재시작해도 버전이 바뀌지 않는지, 실패 후 이전 서비스가 유지되는지 확인한다. 배포 결과에는 활성 버전과 접속 상태를 표시하고 공개 문서에는 실제 기기 정보와 인증 정보를 남기지 않는다.
