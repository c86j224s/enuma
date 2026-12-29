# 에누마 작업 지침

빌드·배포·서비스 실행·포트·테일넷을 다루기 전에 [macOS 운영 규칙](docs/macos-service-policy.md)과 이 체크아웃의 `Makefile`, `scripts/deploy-launchd.sh`를 확인한다.

- 개발 갱신은 `make pull-run`이다. 운영 갱신은 `make update`다. `make test-ops`에서 배포와 복구를 검증한다. 개발 실행으로 운영 배포를 대체하지 않는다.
- 기존 테일넷 배포에 일반 `make deploy`를 실행하면 HTTPS 경로가 해제될 수 있다. 현재 접속 방식, 포트, DB 경로와 자동 실행 설정을 보존한다.
- 다른 세션의 변경을 초기화하거나 숨기지 않는다. 명령의 동작을 변경할 때는 같은 변경에 운영 규칙과 README를 갱신하고 격리된 데이터로 검증한다.
