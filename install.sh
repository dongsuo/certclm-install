#!/usr/bin/env bash
# install.sh — one-command CertCLM server deployment.
#
#   curl -fsSL https://raw.githubusercontent.com/dongsuo/certclm-install/main/install.sh | bash
#
# The script deploys the CertCLM control plane as a Docker container:
# registry login → /opt/certclm/{docker-compose.yml,.env} → compose up →
# health check. Re-running it is safe and is the supported upgrade path:
# existing secrets in .env are reused, never regenerated.
#
# Inputs (environment variables; missing required ones are prompted on the tty):
#   CERTCLM_DEPLOY_TOKEN_USER  registry deploy-token username (required)
#   CERTCLM_DEPLOY_TOKEN       registry deploy-token value   (required)
#   CERTCLM_IMAGE              pinned image reference
#                              (default: registry.gitlab.com/xxf/certclm/certclm:latest)
#   CERTCLM_DIR                install directory             (default: /opt/certclm)
#   CERTCLM_PORT               host port for the console     (default: 8090)
#   CERTCLM_BIND               host bind address             (default: all interfaces;
#                              use 127.0.0.1 behind a reverse proxy)
#   CERTCLM_LICENSE            path to license.sig           (default: ./license.sig if present)
#   CERTCLM_ADMIN_PASSWORD     initial admin password        (default: generated once)
#   CERTCLM_MASTER_KEY         64-hex secret key             (default: generated once)
#   CERTCLM_INSTALL_DOCKER=1   allow automatic Docker installation when missing
#   CERTCLM_NONINTERACTIVE=1   never prompt; fail on missing input instead
set -euo pipefail
umask 022

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# --- privilege handling ------------------------------------------------------
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    die "root privileges required: re-run as root or install sudo"
  fi
fi

# --- tty-aware prompting (stdin is the script itself under `curl | bash`) ----
PROMPTABLE=0
if [ "${CERTCLM_NONINTERACTIVE:-0}" != "1" ] && [ -r /dev/tty ]; then
  PROMPTABLE=1
fi

prompt() { # prompt <var> <message> [secret]
  local var="$1" msg="$2" secret="${3:-}"
  [ -n "${!var:-}" ] && return 0
  [ "$PROMPTABLE" = "1" ] || die "\$$var is required (set it in the environment or run interactively)"
  local reply
  if [ -n "$secret" ]; then
    read -r -s -p "$msg: " reply < /dev/tty
    printf '\n' > /dev/tty
  else
    read -r -p "$msg: " reply < /dev/tty
  fi
  [ -n "$reply" ] || die "\$$var must not be empty"
  printf -v "$var" '%s' "$reply"
}

confirm() { # confirm <question> → 0/1
  [ "$PROMPTABLE" = "1" ] || return 1
  local reply
  read -r -p "$1 [y/N] " reply < /dev/tty
  case "$reply" in [yY]|[yY][eE][sS]) return 0 ;; *) return 1 ;; esac
}

gen_hex() { # gen_hex <bytes> — openssl with a /dev/urandom fallback
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$1"
  else
    head -c "$1" /dev/urandom | od -A n -t x1 | tr -d ' \n'
  fi
}

# --- preflight ---------------------------------------------------------------
command -v curl >/dev/null 2>&1 || die "curl is required"
[ "$(uname -s)" = "Linux" ] || die "this installer targets Linux servers; on macOS use Docker Desktop manually"
case "$(uname -m)" in
  x86_64|amd64|aarch64|arm64) ;;
  *) die "unsupported architecture: $(uname -m) (need x86_64 or arm64)" ;;
esac

IMAGE="${CERTCLM_IMAGE:-registry.gitlab.com/xxf/certclm/certclm:latest}"
DIR="${CERTCLM_DIR:-/opt/certclm}"
PORT="${CERTCLM_PORT:-8090}"
case "$PORT" in
  ''|*[!0-9]*) die "CERTCLM_PORT must be a number, got '$PORT'" ;;
esac
BIND="${CERTCLM_BIND:-}"
if [ -n "$BIND" ]; then
  case "$BIND" in
    *[!0-9a-fA-F.:]*) die "CERTCLM_BIND must be an IP literal (digits, dots, colons only), got '$BIND'" ;;
  esac
  BIND="${BIND}:"
fi
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "CERTCLM_PORT out of range: $PORT"
case "$DIR" in /*) ;; *) die "CERTCLM_DIR must be an absolute path, got '$DIR'" ;; esac
case "$DIR" in
  *"'"*|*'`'*|*'$'*|*' '*) die "CERTCLM_DIR contains unsupported characters (spaces/quotes): '$DIR'" ;;
esac

# --- docker + compose --------------------------------------------------------
install_docker() {
  log "installing Docker via get.docker.com"
  local tmp
  tmp="$(mktemp)"
  curl -fsSL https://get.docker.com -o "$tmp" || die "failed to download docker install script"
  $SUDO sh "$tmp" || { rm -f "$tmp"; die "docker installation failed"; }
  rm -f "$tmp"
}

if ! command -v docker >/dev/null 2>&1; then
  if [ "${CERTCLM_INSTALL_DOCKER:-0}" = "1" ] || confirm "Docker is not installed. Install it now via get.docker.com?"; then
    install_docker
  else
    die "docker is required (https://docs.docker.com/engine/install/) — or re-run with CERTCLM_INSTALL_DOCKER=1"
  fi
fi

COMPOSE=""
if $SUDO docker compose version >/dev/null 2>&1; then
  COMPOSE="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE="docker-compose"
else
  die "docker compose plugin not found (install docker-compose-plugin, or re-run with CERTCLM_INSTALL_DOCKER=1 on a fresh host)"
fi

# --- inputs ------------------------------------------------------------------
REGISTRY_HOST="${IMAGE%%/*}"
[ "$REGISTRY_HOST" != "$IMAGE" ] || die "CERTCLM_IMAGE must be a full registry reference, got '$IMAGE'"

log "collecting deployment inputs"
prompt CERTCLM_DEPLOY_TOKEN_USER "deploy token username (customer-…)"
prompt CERTCLM_DEPLOY_TOKEN "deploy token value" secret

LICENSE_SRC=""
if [ -n "${CERTCLM_LICENSE:-}" ]; then
  [ -f "$CERTCLM_LICENSE" ] || die "CERTCLM_LICENSE points at a missing file: $CERTCLM_LICENSE"
  LICENSE_SRC="$CERTCLM_LICENSE"
elif [ -f ./license.sig ]; then
  LICENSE_SRC="$PWD/license.sig"
  log "found ./license.sig — installing as a licensed deployment"
fi

# --- registry login (password-stdin keeps the token out of ps and shell history)
log "logging in to $REGISTRY_HOST"
printf '%s' "$CERTCLM_DEPLOY_TOKEN" | $SUDO docker login "$REGISTRY_HOST" \
  -u "$CERTCLM_DEPLOY_TOKEN_USER" --password-stdin >/dev/null \
  || die "registry login failed — check the deploy token from your delivery"
unset CERTCLM_DEPLOY_TOKEN

# --- install directory -------------------------------------------------------
log "preparing $DIR"
$SUDO install -d -o root -g root -m 0755 "$DIR"

# Secrets: reuse an existing .env so re-runs never rotate keys underneath a
# live database. Generate only what is missing.
EXISTING_ADMIN="" EXISTING_MASTER=""
if $SUDO test -f "$DIR/.env"; then
  # .env is mode 0600 root-owned — reading it needs the same privilege used to write it.
  EXISTING_ADMIN="$($SUDO sed -n 's/^CERTCLM_ADMIN_PASSWORD=//p' "$DIR/.env" | head -1)"
  EXISTING_MASTER="$($SUDO sed -n 's/^CERTCLM_MASTER_KEY=//p' "$DIR/.env" | head -1)"
fi

ADMIN_PASSWORD="${CERTCLM_ADMIN_PASSWORD:-${EXISTING_ADMIN:-}}"
MASTER_KEY="${CERTCLM_MASTER_KEY:-${EXISTING_MASTER:-}}"
GENERATED_PW=""
if [ -z "$ADMIN_PASSWORD" ]; then
  ADMIN_PASSWORD="$(gen_hex 16)"
  GENERATED_PW=1
fi
if [ -z "$MASTER_KEY" ]; then
  MASTER_KEY="$(gen_hex 32)"
fi
case "$MASTER_KEY" in
  *[!0-9a-fA-F]*) die "CERTCLM_MASTER_KEY must be hex (openssl rand -hex 32)" ;;
esac

# license.sig is not a secret (it is a signed grant); 0644 lets the
# container's non-root user read it through the bind mount.
if [ -n "$LICENSE_SRC" ]; then
  $SUDO install -m 0644 "$LICENSE_SRC" "$DIR/license.sig"
fi

LICENSE_VOLUME=""
if $SUDO test -f "$DIR/license.sig"; then
  LICENSE_VOLUME="      - ./license.sig:/var/lib/certclm/license.sig:ro"
fi

$SUDO tee "$DIR/docker-compose.yml" >/dev/null <<YAML
# Written by certclm-install $(date -u +%Y-%m-%dT%H:%M:%SZ). Re-running the
# installer regenerates this file; edit with care.
services:
  certclm:
    image: $IMAGE
    ports:
      - "${BIND}${PORT}:8090"
    volumes:
      - certclm-data:/var/lib/certclm
$LICENSE_VOLUME
    environment:
      CERTCLM_ADMIN_PASSWORD: \${CERTCLM_ADMIN_PASSWORD}
      CERTCLM_MASTER_KEY: \${CERTCLM_MASTER_KEY}
    restart: unless-stopped

volumes:
  certclm-data:
YAML

$SUDO sh -c "umask 077 && cat > '$DIR/.env'" <<ENV
CERTCLM_ADMIN_PASSWORD=$ADMIN_PASSWORD
CERTCLM_MASTER_KEY=$MASTER_KEY
ENV

# --- deploy ------------------------------------------------------------------
log "pulling image"
$SUDO sh -c "cd '$DIR' && $COMPOSE pull" || die "image pull failed — check registry token permissions and image reference"
log "starting CertCLM"
$SUDO sh -c "cd '$DIR' && $COMPOSE up -d"

log "waiting for the control plane to become healthy"
healthy=0
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$PORT/healthz" >/dev/null 2>&1; then
    healthy=1
    break
  fi
  sleep 1
done
if [ "$healthy" != "1" ]; then
  $SUDO sh -c "cd '$DIR' && $COMPOSE logs --tail 50" >&2 || true
  die "server did not become healthy within 30s — see container logs above"
fi

# --- summary -----------------------------------------------------------------
printf '\n\033[1;32mCertCLM is running.\033[0m\n\n'
printf '  console:   http://%s:%s\n' "$(hostname -I 2>/dev/null | awk '{print $1}' || echo '127.0.0.1')" "$PORT"
printf '  user:      admin\n'
if [ -n "$GENERATED_PW" ]; then
  printf '  password:  %s   (generated once — store it in a safe place; it is also in %s/.env)\n' "$ADMIN_PASSWORD" "$DIR"
else
  printf '  password:  (unchanged — see %s/.env)\n' "$DIR"
fi
printf '\n'
printf 'IMPORTANT: %s/.env holds CERTCLM_MASTER_KEY, which encrypts stored credentials\n' "$DIR"
printf 'at rest. Back it up: losing it makes stored secrets unrecoverable.\n\n'
printf 'next steps:\n'
printf '  - open the console, finish onboarding, issue your first certificate\n'
printf '  - upgrade:   re-run this installer (secrets are reused, never rotated)\n'
if $SUDO test -f "$DIR/license.sig"; then
  printf '  - renew license: overwrite %s/license.sig in place (cat new.sig > %s/license.sig);\n' "$DIR" "$DIR"
  printf '    the server hot-reloads it — do NOT mv a file over it (Docker bind mount)\n'
fi
printf '  - logs:      cd %s && %s logs -f\n' "$DIR" "$COMPOSE"
