# Enuma (에누마)
> *"When thoughts ignite into constellations."*

생각 조각, 메모, 일기, 문서를 **우주 공간 / 시냅스 성좌 뷰**로 시각화하는 고성능 로컬 퍼스트 지식 저장소입니다.  
네이티브(macOS / Windows / Linux / iOS / Android)에서는 **Flutter (Impeller) + Rust (`flutter_rust_bridge` v2 Zero-Copy Flat Buffer)** 로 동작하며, 원격·모바일 즉시 테스트를 위해 동일한 `enuma_core` 엔진을 바이너리 Flat Buffer(`/api/v1/frame.bin`)로 서빙하는 **Tailnet 웹 서버(`enuma-server`)** 를 함께 제공합니다.

---

## 디렉터리 구조
- `rust/enuma_core/` — Rust 코어 엔진 (SQLite WAL + FTS5 `< 1ms` 전문 검색, `[[성단]]` · `#태그` 인라인/멀티라인 문서 파서, `Float32` Zero-Copy Flat Buffer, FRB v2 바인딩)
- `rust/enuma_server/` — Flutter Web 번들, IEEE-754 바이너리 Flat Buffer(`/api/v1/frame.bin`) 및 노트/문서 영속화 API 서빙용 경량 HTTP 서버
- `app/` — Flutter 클라이언트 (`CosmosCustomPainter` 단일 패스 `Canvas.drawRawAtlas` + `Canvas.drawRawPoints` + GLSL 셰이더, 1줄↔멀티라인 자동 확장 Quick Capture 바, Star 문서 시트, 로컬 내장 `JetBrainsMono` + `IBMPlexSansKR` 폰트)
- `scripts/` — `gen_bridge.sh` (FRB v2 코드젠), `verify_all.sh` (4대 결정론적 검증 게이트), `deploy-launchd.sh` (macOS `launchd` + Tailscale Serve HTTPS 배포)

---

빌드와 배포 전 [macOS 운영 규칙](docs/macos-service-policy.md)에서 현재 지원하는 명령과 테일넷 설정을 확인하세요.

## 빠른 시작 (다른 머신에서 클론 후 바로 실행)

필수 도구: **Rust (`rustup` stable)**, **Flutter (`3.24+`)**

### 1. 네이티브 데스크톱 / 모바일 앱 실행 (Zero-Copy FFI + Impeller)
Cargokit이 포함되어 있어 별도 수동 빌드 없이 `flutter run` 시 Rust 라이브러리가 자동 컴파일·링크됩니다.
```bash
cd app
flutter pub get
flutter run -d macos      # Windows는 -d windows, Linux는 -d linux, 모바일은 -d ios / -d android
```

### 2. 웹 + Rust 서버 한 번에 빌드·실행 (개발/포그라운드 — 기본 `8798`)
```bash
make run                         # Flutter Web + Rust 서버 빌드 후 127.0.0.1:8798 실행
make run-tailnet                 # 127.0.0.1:8798 + Tailscale IPv4 동시 바인딩 실행
make run-tailnet TAILNET_ONLY=1  # Tailscale IPv4 단독 바인딩 실행
make pull-run                    # git pull 후 개발 서버 재빌드·실행
make pull-run-tailnet            # git pull 후 로컬 + Tailnet IP 개발 서버 재빌드·실행
make build                       # 실행 없이 웹 + 서버 바이너리만 빌드
```

### 3. 전용 런타임 배포 + macOS `launchd` 상시 실행 (프로덕션 — 기본 `8797`)
개발 리포의 빌드/수정 작업과 분리해 `~/.local/share/enuma`에 바이너리·웹 번들·DB를 두고 백그라운드 LaunchAgent 및 Tailscale Serve HTTPS(`ts.net:8797`)로 운영합니다.
```bash
make deploy              # 현재 소스로 로컬 전용 설치
make update              # 깨끗한 main에서 이 Mac의 설치 설정으로 운영 갱신
make status              # 설치 버전, 프로세스, 웹과 API 응답 확인
make deploy-tailnet       # 빌드 후 ~/.local/share/enuma 배포 + launchd(127.0.0.1:8797) 기동 + tailscale serve HTTPS(ts.net:8797) 활성화
make deploy-tailnet TAILNET_HTTPS=0               # Serve HTTPS 없이 로컬 + Tailnet IPv4 평문 HTTP 직접 바인딩 배포
make deploy-tailnet TAILNET_HTTPS=0 TAILNET_ONLY=1 # Tailnet IPv4 단독 평문 HTTP 바인딩 배포
make deploy-status        # launchd 상태, 각 주소 /api/v1/health 및 HTTPS(ts.net) URL 확인
make deploy-logs          # 최근 stdout / stderr 로그 확인
make deploy-stop          # LaunchAgent 중지 (HTTPS serve 해제, 데이터 유지)
```

### 4. Naru 포트 레지스트리 연동 (선택)

기본 빌드와 실행에는 Naru가 필요하지 않습니다. 아래 등록·조회 명령은 로컬에 Naru CLI가 있을 때만 사용합니다.

프로덕션(`8797`)과 개발(`8798`) 포트를 Naru(`~/.naru/registry.sqlite3`)에 등록해 충돌 없이 관리합니다.
```bash
make naru-register        # enuma prod(8797) / dev(8798) 등록 및 점유 상태 출력
make naru-status          # Naru에 등록된 enuma 포트 점유 상태 조회
```

---

## 결정론적 검증 게이트 (Verification Gates)
```bash
make verify               # 아래 4개 게이트 일괄 실행
```
1. `cargo clippy --all-targets -- -D warnings`
2. `cargo test`
3. `cargo test --release bench_smoke`
4. `cd app && flutter analyze && flutter test`

`flutter_rust_bridge` 바인딩을 재생성해야 할 때만 `./scripts/gen_bridge.sh` (또는 `make bridge`)를 실행하며, `app/lib/src/rust/` 및 `rust/enuma_core/src/frb_generated.rs`는 절대 수동 수정하지 않습니다.

---

## 라이선스
Copyright (c) 2026 최진성 (`c86j224s`). **All Rights Reserved.**  
자세한 내용은 [LICENSE](LICENSE)를 참고하세요.
