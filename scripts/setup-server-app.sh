#!/bin/bash
# setup-server-app.sh - Setup server infrastructure and first deploy for Phoenix app
#
# Usage: ./scripts/setup-server-app.sh appname staging
#        ./scripts/setup-server-app.sh appname production
#        ./scripts/setup-server-app.sh appname staging --setup-only
#
# Full run (default): dirs, DB, .env, deploy, service, nginx, certbot, enable
# --setup-only: dirs, DB, .env only (skip deploy steps)
#
# Prerequisites:
#   - App must be defined in apps/apps.yaml
#   - yq installed (brew install yq)
#   - DNS A record configured for the domain
#   - SSH access to server configured

set -e

DEVOPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APPS_YAML="${DEVOPS_DIR}/apps/apps.yaml"
VPS_IP=$(yq ".defaults.vps_ip" "${APPS_YAML}")

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }
log_step() { echo -e "${CYAN}[STEP]${NC} $1"; }

# Check prerequisites
command -v yq >/dev/null 2>&1 || log_error "yq is required. Install with: brew install yq"

# Parse arguments
SETUP_ONLY=false
APP_NAME=""
ENV=""

for arg in "$@"; do
  case "$arg" in
    --setup-only) SETUP_ONLY=true ;;
    *)
      if [ -z "$APP_NAME" ]; then
        APP_NAME="$arg"
      elif [ -z "$ENV" ]; then
        ENV="$arg"
      fi
      ;;
  esac
done

if [ -z "$APP_NAME" ] || [ -z "$ENV" ]; then
  log_error "Usage: $0 <app_name> <staging|production> [--setup-only]"
fi

if [ "$ENV" != "staging" ] && [ "$ENV" != "production" ]; then
  log_error "Environment must be 'staging' or 'production'"
fi

# Check if app exists in registry
if ! yq ".apps.${APP_NAME}" "${APPS_YAML}" | grep -q "repo"; then
  log_error "App '${APP_NAME}' not found in ${APPS_YAML}"
fi

# Validate the requested environment exists in apps.yaml
ENV_DOMAIN=$(yq ".apps.${APP_NAME}.${ENV}.domain // \"\"" "${APPS_YAML}")
if [ -z "${ENV_DOMAIN}" ] || [ "${ENV_DOMAIN}" = "null" ]; then
  log_error "Environment '${ENV}' not configured for '${APP_NAME}' in ${APPS_YAML}"
fi

log_info "Setting up ${APP_NAME} for ${ENV} environment"
if [ "$SETUP_ONLY" = true ]; then
  log_info "Mode: setup-only (dirs, DB, .env)"
fi

# Read configuration from registry
SERVER_USER=$(yq ".defaults.user" "${APPS_YAML}")
SERVER_HOST=$(yq ".defaults.server" "${APPS_YAML}")
CERTBOT_EMAIL=$(yq ".defaults.certbot_email" "${APPS_YAML}")

DOMAIN=$(yq ".apps.${APP_NAME}.${ENV}.domain" "${APPS_YAML}")
PORT=$(yq ".apps.${APP_NAME}.${ENV}.port" "${APPS_YAML}")
DB_NAME=$(yq ".apps.${APP_NAME}.${ENV}.db" "${APPS_YAML}")
POOL_SIZE=$(yq ".apps.${APP_NAME}.${ENV}.pool_size // 10" "${APPS_YAML}")

DEPLOY_TO="/var/www/${DOMAIN}"
SERVICE_NAME="${APP_NAME}-${ENV}"

# Resolve local app directory from apps.yaml path field
APP_PATH=$(yq ".apps.${APP_NAME}.path // \"\"" "${APPS_YAML}")
WORKSPACE_DIR="${HOME}/Workspace"

if [ -n "${APP_PATH}" ] && [ "${APP_PATH}" != "null" ]; then
  if [[ "${APP_PATH}" == /* ]]; then
    APP_DIR="${APP_PATH}"
  else
    PROJECT_NAME=$(echo "${APP_NAME}" | sed 's/\b\(.\)/\u\1/g' | tr -d '_')
    APP_DIR="${WORKSPACE_DIR}/${PROJECT_NAME}/${APP_PATH}"
  fi
else
  PROJECT_NAME=$(echo "${APP_NAME}" | sed 's/\b\(.\)/\u\1/g' | tr -d '_')
  APP_DIR="${WORKSPACE_DIR}/${PROJECT_NAME}"
fi

log_info "Configuration:"
echo "  Server: ${SERVER_USER}@${SERVER_HOST}"
echo "  Domain: ${DOMAIN}"
echo "  Port: ${PORT}"
echo "  Database: ${DB_NAME}"
echo "  Deploy to: ${DEPLOY_TO}"
echo "  App dir: ${APP_DIR}"

# Function to run SSH commands
ssh_exec() {
  ssh -T -A "${SERVER_USER}@${SERVER_HOST}" "$1"
}

# ─── Step 1: DNS Check ───────────────────────────────────────────────
log_step "1. Checking DNS configuration..."

DNS_RESOLVED=$(dig +short "${DOMAIN}" | head -1)

if [ "${DNS_RESOLVED}" = "${VPS_IP}" ]; then
  log_info "DNS verified: ${DOMAIN} → ${VPS_IP}"
elif [ -n "${DNS_RESOLVED}" ]; then
  log_warn "DNS resolves to ${DNS_RESOLVED} (expected ${VPS_IP})"
  log_warn "If using Cloudflare proxy, this is expected"
  read -p "Continue anyway? [Y/n] " -n 1 -r
  echo
  [[ $REPLY =~ ^[Nn]$ ]] && log_error "Aborted. Configure DNS first."
else
  log_warn "DNS not yet resolving for ${DOMAIN}"
  echo ""
  echo "Create an A record in Cloudflare:"
  echo "  Type: A"
  echo "  Name: ${DOMAIN}"
  echo "  Content: ${VPS_IP}"
  echo ""
  read -p "Press Enter when DNS is configured (or Ctrl+C to abort)..."

  # Re-check after user confirms
  DNS_RESOLVED=$(dig +short "${DOMAIN}" | head -1)
  if [ -z "${DNS_RESOLVED}" ]; then
    log_warn "DNS still not resolving — continuing anyway (propagation may take time)"
  else
    log_info "DNS resolving: ${DOMAIN} → ${DNS_RESOLVED}"
  fi
fi

# ─── Step 2: Create directory structure ──────────────────────────────
log_step "2. Creating directory structure..."
ssh_exec "
  sudo mkdir -p ${DEPLOY_TO}/{releases,shared,shared/config,shared/logs,shared/tmp,shared/uploads}
  sudo chown -R ${SERVER_USER}:${SERVER_USER} ${DEPLOY_TO}
"
log_info "Created: ${DEPLOY_TO}"

# ─── Step 3: Create PostgreSQL database and user ─────────────────────
# Check if credentials already exist (for idempotency)
log_step "3. Checking for existing credentials..."
EXISTING_ENV=$(ssh_exec "cat ${DEPLOY_TO}/shared/.env 2>/dev/null" || echo "")

if [ -n "$EXISTING_ENV" ]; then
  log_info "Found existing .env - reusing credentials"
  DB_USER="${APP_NAME}"
  DB_PASS=$(echo "$EXISTING_ENV" | grep "DATABASE_URL" | sed 's/.*:\/\/[^:]*:\([^@]*\)@.*/\1/')
  SECRET_KEY_BASE=$(echo "$EXISTING_ENV" | grep "SECRET_KEY_BASE" | cut -d= -f2)
else
  log_info "Generating new credentials"
  DB_USER="${APP_NAME}"
  DB_PASS=$(openssl rand -base64 16 | tr -dc 'a-zA-Z0-9' | head -c 16)
  SECRET_KEY_BASE=$(openssl rand -base64 64 | tr -d '\n')
fi

log_step "4. Setting up PostgreSQL database..."
ssh_exec "
  sudo -u postgres psql <<SQL
  -- Create user if not exists
  DO \\\$\\\$
  BEGIN
    IF NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '${DB_USER}') THEN
      CREATE ROLE ${DB_USER} WITH LOGIN PASSWORD '${DB_PASS}';
    END IF;
  END
  \\\$\\\$;

  -- Always update password to match .env (handles regeneration case)
  ALTER ROLE ${DB_USER} WITH PASSWORD '${DB_PASS}';

  -- Create database if not exists
  SELECT 'CREATE DATABASE ${DB_NAME} OWNER ${DB_USER}'
  WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${DB_NAME}')\gexec

  -- Ensure proper ownership and permissions
  ALTER DATABASE ${DB_NAME} OWNER TO ${DB_USER};
  GRANT ALL PRIVILEGES ON DATABASE ${DB_NAME} TO ${DB_USER};
SQL
"
log_info "Created database: ${DB_NAME} (user: ${DB_USER})"

# ─── Step 5: Create .env file ───────────────────────────────────────
log_step "5. Creating environment files..."
ssh_exec "
  cat > ${DEPLOY_TO}/shared/.env << 'EOF'
PHX_SERVER=true
PHX_HOST=${DOMAIN}
PORT=${PORT}
DATABASE_URL=postgres://${DB_USER}:${DB_PASS}@localhost/${DB_NAME}
SECRET_KEY_BASE=${SECRET_KEY_BASE}
POOL_SIZE=${POOL_SIZE}
EOF
"
log_info "Created: ${DEPLOY_TO}/shared/.env"

# ─── Step 6: Show credentials ───────────────────────────────────────
log_step "6. Credentials:"
echo ""
echo "Database:"
echo "  User: ${DB_USER}"
echo "  Password: ${DB_PASS}"
echo "  Database: ${DB_NAME}"
echo ""
echo "Secret Key Base: ${SECRET_KEY_BASE}"
echo ""

# ─── If --setup-only, stop here ─────────────────────────────────────
if [ "$SETUP_ONLY" = true ]; then
  log_info "Server setup complete for ${APP_NAME} (${ENV})! (setup-only mode)"
  echo ""
  echo "Next steps:"
  echo "  1. cd ${APP_DIR} && mix deploy ${ENV}"
  echo "  2. mix deploy.service ${ENV}"
  echo "  3. mix deploy.nginx ${ENV}"
  echo "  4. ssh ${SERVER_USER}@${SERVER_HOST} 'sudo certbot --nginx -d ${DOMAIN}'"
  echo "  5. ssh ${SERVER_USER}@${SERVER_HOST} 'sudo systemctl enable ${SERVICE_NAME}'"
  exit 0
fi

# ─── Step 7: First deploy ───────────────────────────────────────────
log_step "7. Running first deploy..."

if [ ! -d "${APP_DIR}" ]; then
  log_error "App directory not found: ${APP_DIR}\n  Run init-phoenix-app.sh first."
fi

if [ ! -f "${APP_DIR}/mix.exs" ]; then
  log_error "No mix.exs found in ${APP_DIR}\n  Run init-phoenix-app.sh first."
fi

# On first deploy, mix deploy will fail trying to restart the service
# (which doesn't exist yet — Steps 8-9 install it). Allow that failure.
if (cd "${APP_DIR}" && mix deploy "${ENV}"); then
  log_info "Code deployed"
else
  log_warn "Deploy completed but service restart failed (expected on first deploy)"
fi

# ─── Step 8: Install systemd service ────────────────────────────────
log_step "8. Installing systemd service..."
(cd "${APP_DIR}" && mix deploy.service "${ENV}")
log_info "Systemd service installed"

# ─── Step 9: Install nginx config ───────────────────────────────────
log_step "9. Installing nginx configuration..."
(cd "${APP_DIR}" && mix deploy.nginx "${ENV}")
log_info "Nginx config installed"

# ─── Step 10: SSL certificate ───────────────────────────────────────
log_step "10. Setting up SSL certificate..."
ssh_exec "sudo certbot --non-interactive --agree-tos -m ${CERTBOT_EMAIL} --nginx -d ${DOMAIN}" \
  && log_info "SSL certificate installed for ${DOMAIN}" \
  || log_warn "Certbot failed — you may need to run manually: sudo certbot --nginx -d ${DOMAIN}"

# ─── Step 11: Enable service ────────────────────────────────────────
log_step "11. Enabling service..."
ssh_exec "sudo systemctl enable ${SERVICE_NAME}"
log_info "Service ${SERVICE_NAME} enabled"

# ─── Done ────────────────────────────────────────────────────────────
log_info "Setup and first deploy complete for ${APP_NAME} (${ENV})!"
echo ""
echo "  URL: https://${DOMAIN}"
echo "  Service: ${SERVICE_NAME}"
echo ""
echo "Subsequent deploys: cd ${APP_DIR} && mix deploy ${ENV}"
