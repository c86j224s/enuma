HOST ?= 127.0.0.1
PORT ?=
PROD_PORT ?= 8797
DEV_PORT ?= 8798
CARGO_PATH := /opt/homebrew/opt/rustup/bin:$(HOME)/.cargo/bin:/opt/homebrew/bin:$(PATH)
NARU_BIN ?= $(shell command -v naru 2>/dev/null || ([ -x "$(HOME)/.local/share/naru/current/naru" ] && echo "$(HOME)/.local/share/naru/current/naru") || true)
NARU_SERVICE ?= enuma
NARU_PROD_LABEL ?= prod
NARU_DEV_LABEL ?= dev
TAILNET ?= 0
TAILNET_ONLY ?= 0
TAILNET_HTTPS ?= 1
TAILNET_SERVE ?= 0
ADDR ?=
DB ?= ./data/enuma.db
WEB_DIR ?= ./app/build/web
DEPLOY_DIR ?= $(HOME)/.local/share/enuma
DEPLOY_DB ?= $(DEPLOY_DIR)/data/enuma.db
LAUNCHD_LABEL ?= com.enuma.server

define RESOLVE_PORT
if [ -n "$(PORT)" ]; then \
	TARGET_PORT="$(PORT)"; \
elif [ -n "$(NARU_BIN)" ] && [ -x "$(NARU_BIN)" ]; then \
	NARU_PORT="$$("$(NARU_BIN)" port "$(NARU_SERVICE)" "$$TARGET_LABEL" 2>/dev/null | tr -d '[:space:]' || true)"; \
	if [ -n "$$NARU_PORT" ]; then \
		TARGET_PORT="$$NARU_PORT"; \
	else \
		TARGET_PORT="$$FALLBACK_PORT"; \
	fi; \
else \
	TARGET_PORT="$$FALLBACK_PORT"; \
fi
endef

define RESOLVE_LISTEN_ADDR
if [ -n "$(ADDR)" ]; then \
	LISTEN_ADDR="$(ADDR)"; \
elif [ "$(TAILNET)" = "1" ] || [ "$(TAILNET)" = "true" ]; then \
	TS_BIN="$$(command -v tailscale || true)"; \
	if [ -z "$$TS_BIN" ] && [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then \
		TS_BIN=/Applications/Tailscale.app/Contents/MacOS/Tailscale; \
	fi; \
	if [ -z "$$TS_BIN" ]; then \
		echo "Error: tailscale CLI not found in PATH or /Applications/Tailscale.app" >&2; \
		exit 1; \
	fi; \
	TS_IP="$$($$TS_BIN ip -4 2>/dev/null | head -n 1 | tr -d '[:space:]')"; \
	if [ -z "$$TS_IP" ]; then \
		echo "Error: could not resolve Tailnet IPv4 address via 'tailscale ip -4'. Is Tailscale connected?" >&2; \
		exit 1; \
	fi; \
	if [ "$(TAILNET_ONLY)" = "1" ] || [ "$(TAILNET_ONLY)" = "true" ]; then \
		LISTEN_ADDR="$$TS_IP:$$TARGET_PORT"; \
	else \
		LISTEN_ADDR="127.0.0.1:$$TARGET_PORT,$$TS_IP:$$TARGET_PORT"; \
	fi; \
else \
	RAW_HOST="$(HOST)"; \
	case "$$RAW_HOST" in \
		\[*\]) LISTEN_ADDR="$$RAW_HOST:$$TARGET_PORT" ;; \
		*:*) LISTEN_ADDR="[$$RAW_HOST]:$$TARGET_PORT" ;; \
		*) LISTEN_ADDR="$$RAW_HOST:$$TARGET_PORT" ;; \
	esac; \
fi
endef

.PHONY: bridge web server build macos run run-tailnet pull-run pull-run-tailnet deploy deploy-tailnet deploy-tailnet-https deploy-status deploy-logs deploy-stop naru-register naru-status test verify

bridge:
	./scripts/gen_bridge.sh

web:
	cd app && flutter pub get && flutter build web

server:
	PATH="$(CARGO_PATH)" cargo build --release -p enuma_server

build: web server

macos:
	cd app && PATH="$(CARGO_PATH)" flutter build macos --debug

run: build
	@set -eu; \
	TARGET_LABEL="$(NARU_DEV_LABEL)"; \
	FALLBACK_PORT="$(DEV_PORT)"; \
	$(RESOLVE_PORT); \
	$(RESOLVE_LISTEN_ADDR); \
	echo "Starting enuma (dev) on $$LISTEN_ADDR"; \
	exec ./target/release/enuma-server -addr "$$LISTEN_ADDR" -db "$(DB)" -web-dir "$(WEB_DIR)"

run-tailnet:
	$(MAKE) run TAILNET=1

pull-run:
	git pull --ff-only && $(MAKE) run

pull-run-tailnet:
	git pull --ff-only && $(MAKE) run TAILNET=1

deploy: build
	@set -eu; \
	TARGET_LABEL="$(NARU_PROD_LABEL)"; \
	FALLBACK_PORT="$(PROD_PORT)"; \
	$(RESOLVE_PORT); \
	$(RESOLVE_LISTEN_ADDR); \
	DEPLOY_DIR="$(DEPLOY_DIR)" DEPLOY_DB="$(DEPLOY_DB)" LAUNCHD_LABEL="$(LAUNCHD_LABEL)" \
		TAILNET_SERVE="$(TAILNET_SERVE)" \
		LISTEN_ADDR="$$LISTEN_ADDR" SRC_BIN="./target/release/enuma-server" SRC_WEB="./app/build/web" \
		./scripts/deploy-launchd.sh deploy

deploy-tailnet:
	@if [ "$(TAILNET_HTTPS)" = "1" ] || [ "$(TAILNET_HTTPS)" = "true" ]; then \
		$(MAKE) deploy TAILNET=0 TAILNET_SERVE=1; \
	else \
		$(MAKE) deploy TAILNET=1 TAILNET_SERVE=0; \
	fi

deploy-tailnet-https: deploy-tailnet

deploy-status:
	@DEPLOY_DIR="$(DEPLOY_DIR)" DEPLOY_DB="$(DEPLOY_DB)" LAUNCHD_LABEL="$(LAUNCHD_LABEL)" \
		./scripts/deploy-launchd.sh status

deploy-logs:
	@DEPLOY_DIR="$(DEPLOY_DIR)" DEPLOY_DB="$(DEPLOY_DB)" LAUNCHD_LABEL="$(LAUNCHD_LABEL)" \
		./scripts/deploy-launchd.sh logs

deploy-stop:
	@DEPLOY_DIR="$(DEPLOY_DIR)" DEPLOY_DB="$(DEPLOY_DB)" LAUNCHD_LABEL="$(LAUNCHD_LABEL)" \
		./scripts/deploy-launchd.sh stop

naru-register:
	@set -eu; \
	if [ -z "$(NARU_BIN)" ] || [ ! -x "$(NARU_BIN)" ]; then \
		echo "Error: naru binary not found. Set NARU_BIN=/path/to/naru." >&2; \
		exit 1; \
	fi; \
	if ! "$(NARU_BIN)" set "$(NARU_SERVICE)" "$(NARU_PROD_LABEL)" "$(PROD_PORT)" --adopt 2>/dev/null; then \
		"$(NARU_BIN)" set "$(NARU_SERVICE)" "$(NARU_PROD_LABEL)" "$(PROD_PORT)"; \
	fi; \
	if ! "$(NARU_BIN)" set "$(NARU_SERVICE)" "$(NARU_DEV_LABEL)" "$(DEV_PORT)" 2>/dev/null; then \
		"$(NARU_BIN)" set "$(NARU_SERVICE)" "$(NARU_DEV_LABEL)" "$(DEV_PORT)" --adopt; \
	fi; \
	"$(NARU_BIN)" list "$(NARU_SERVICE)"

naru-status:
	@set -eu; \
	if [ -z "$(NARU_BIN)" ] || [ ! -x "$(NARU_BIN)" ]; then \
		echo "Error: naru binary not found. Set NARU_BIN=/path/to/naru." >&2; \
		exit 1; \
	fi; \
	"$(NARU_BIN)" list "$(NARU_SERVICE)"

test: verify

verify:
	./scripts/verify_all.sh

.PHONY: dev update start stop restart status logs health rollback test-ops
dev: run

update:
	sh scripts/update.sh

start stop restart status logs health rollback:
	@DEPLOY_DIR="$(DEPLOY_DIR)" LAUNCHD_LABEL="$(LAUNCHD_LABEL)" python3 -B scripts/service.py $@

test-ops:
	python3 -B scripts/tests/mac_service_test.py
	python3 -B scripts/tests/enuma_settings_test.py
