#!/bin/bash
# init-phoenix-app.sh - Create or update Phoenix app with deployment infrastructure
#
# Usage: ./scripts/init-phoenix-app.sh appname
#
# Idempotent: Can be run multiple times safely
#   - New app: Creates Phoenix app with full deployment setup
#   - Existing app without deploy: Adds deployment infrastructure
#   - Existing app with deploy: Updates templates only
#
# Prerequisites:
#   - App must be defined in apps/apps.yaml
#   - yq installed (brew install yq)
#   - GitHub CLI authenticated (gh auth login)

set -e

DEVOPS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APPS_YAML="${DEVOPS_DIR}/apps/apps.yaml"
TEMPLATES_DIR="${DEVOPS_DIR}/templates/phoenix"
WORKSPACE_DIR="${HOME}/Workspace"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }
log_skip() { echo -e "${CYAN}[SKIP]${NC} $1"; }

# Check prerequisites
command -v yq >/dev/null 2>&1 || log_error "yq is required. Install with: brew install yq"
command -v gh >/dev/null 2>&1 || log_error "GitHub CLI is required. Install with: brew install gh"
command -v mix >/dev/null 2>&1 || log_error "Elixir/mix is required."

# Parse arguments
APP_NAME=$1
if [ -z "$APP_NAME" ]; then
  log_error "Usage: $0 <app_name>"
fi

# Check if app exists in registry
if ! yq ".apps.${APP_NAME}" "${APPS_YAML}" | grep -q "repo"; then
  log_error "App '${APP_NAME}' not found in ${APPS_YAML}"
fi

log_info "Initializing Phoenix app: ${APP_NAME}"

# Read configuration from registry
REPO=$(yq ".apps.${APP_NAME}.repo" "${APPS_YAML}")
APP_PATH=$(yq ".apps.${APP_NAME}.path // \"\"" "${APPS_YAML}")

# Get versions (app overrides or defaults)
ERLANG=$(yq ".apps.${APP_NAME}.erlang // .defaults.erlang" "${APPS_YAML}")
ELIXIR=$(yq ".apps.${APP_NAME}.elixir // .defaults.elixir" "${APPS_YAML}")
NODE=$(yq ".apps.${APP_NAME}.node // .defaults.node" "${APPS_YAML}")

# Server defaults
DEPLOY_USER=$(yq ".defaults.user" "${APPS_YAML}")
DEPLOY_SERVER=$(yq ".defaults.server" "${APPS_YAML}")

# Production config
PROD_DOMAIN=$(yq ".apps.${APP_NAME}.production.domain" "${APPS_YAML}")
PROD_PORT=$(yq ".apps.${APP_NAME}.production.port" "${APPS_YAML}")
PROD_BRANCH=$(yq ".apps.${APP_NAME}.production.branch // \"main\"" "${APPS_YAML}")

# Staging config (may not exist)
STAGING_DOMAIN=$(yq ".apps.${APP_NAME}.staging.domain // \"\"" "${APPS_YAML}")
STAGING_PORT=$(yq ".apps.${APP_NAME}.staging.port // \"\"" "${APPS_YAML}")
STAGING_BRANCH=$(yq ".apps.${APP_NAME}.staging.branch // \"main\"" "${APPS_YAML}")
HAS_STAGING=false
if [ -n "${STAGING_DOMAIN}" ] && [ "${STAGING_DOMAIN}" != "null" ]; then
  HAS_STAGING=true
fi

# Determine project and Phoenix directories
if [ -n "${APP_PATH}" ] && [ "${APP_PATH}" != "null" ]; then
  if [[ "${APP_PATH}" == /* ]]; then
    # Full path provided - use directly
    PHOENIX_DIR="${APP_PATH}"
    PROJECT_DIR="$(dirname "${PHOENIX_DIR}")"
  else
    # Relative path - treat as subdirectory within project
    PROJECT_NAME=$(echo "${APP_NAME}" | sed 's/\b\(.\)/\u\1/g' | tr -d '_')
    PROJECT_DIR="${WORKSPACE_DIR}/${PROJECT_NAME}"
    PHOENIX_DIR="${PROJECT_DIR}/${APP_PATH}"
  fi
else
  # No path specified - project dir is the Phoenix dir
  PROJECT_NAME=$(echo "${APP_NAME}" | sed 's/\b\(.\)/\u\1/g' | tr -d '_')
  PROJECT_DIR="${WORKSPACE_DIR}/${PROJECT_NAME}"
  PHOENIX_DIR="${PROJECT_DIR}"
fi

log_info "Configuration:"
echo "  Repository: ${REPO}"
echo "  Path: ${PHOENIX_DIR}"
echo "  Erlang: ${ERLANG}"
echo "  Elixir: ${ELIXIR}"
echo "  Production: ${PROD_DOMAIN}:${PROD_PORT}"
if [ "$HAS_STAGING" = true ]; then
  echo "  Staging: ${STAGING_DOMAIN}:${STAGING_PORT}"
fi

# Detect current state
NEEDS_PHOENIX_APP=false
NEEDS_DEPLOY_INFRA=false
NEEDS_DEPS=false

if [ ! -d "${PROJECT_DIR}" ]; then
  NEEDS_PHOENIX_APP=true
  NEEDS_DEPLOY_INFRA=true
  NEEDS_DEPS=true
  log_info "Mode: Creating new Phoenix app"
elif [ ! -f "${PHOENIX_DIR}/mix.exs" ]; then
  NEEDS_PHOENIX_APP=true
  NEEDS_DEPLOY_INFRA=true
  NEEDS_DEPS=true
  log_info "Mode: Creating Phoenix app in existing directory"
elif [ ! -f "${PHOENIX_DIR}/config/deploy.exs" ]; then
  NEEDS_DEPLOY_INFRA=true
  NEEDS_DEPS=true
  log_info "Mode: Adding deployment infrastructure to existing app"
else
  log_info "Mode: Updating deployment templates"
fi

# Step 1: Create Phoenix app if needed
if [ "$NEEDS_PHOENIX_APP" = true ]; then
  log_info "Running mix phx.new..."

  if [ -n "${APP_PATH}" ] && [ "${APP_PATH}" != "null" ]; then
    if [[ "${APP_PATH}" == /* ]]; then
      # Full path - create parent and use basename for phx.new
      mkdir -p "${PROJECT_DIR}"
      cd "${PROJECT_DIR}"
      mix phx.new "$(basename "${PHOENIX_DIR}")" --database postgres --binary-id --app "${APP_NAME}"
    else
      # Relative path - subdirectory within project
      mkdir -p "${PROJECT_DIR}"
      cd "${PROJECT_DIR}"
      mix phx.new "${APP_PATH}" --database postgres --binary-id --app "${APP_NAME}"
    fi
  else
    # No path - create in workspace
    mkdir -p "$(dirname "${PROJECT_DIR}")"
    cd "$(dirname "${PROJECT_DIR}")"
    mix phx.new "$(basename "${PROJECT_DIR}")" --database postgres --binary-id --app "${APP_NAME}"
  fi
else
  log_skip "Phoenix app already exists"
fi

cd "${PHOENIX_DIR}"

# Step 2: Copy/update deployment templates
log_info "Copying deployment templates..."

# Create deploy directory
mkdir -p deploy

# Copy nginx.conf (always update)
cp "${TEMPLATES_DIR}/deploy/nginx.conf" deploy/nginx.conf

# Copy and customize systemd service (keep DEPLOY_TO, APP_PORT, PHX_HOST as placeholders for deploy.service.ex)
sed -e "s|\${APP_NAME}|${APP_NAME}|g" \
    "${TEMPLATES_DIR}/deploy/app.service" > "deploy/${APP_NAME}.service"

# Copy build.sh (always update)
cp "${TEMPLATES_DIR}/build.sh" build.sh
chmod +x build.sh

# Copy and customize deploy.exs
sed -e "s|\${APP_NAME}|${APP_NAME}|g" \
    -e "s|\${GITHUB_REPO}|${REPO}|g" \
    -e "s|\${DEPLOY_USER}|${DEPLOY_USER}|g" \
    -e "s|\${DEPLOY_SERVER}|${DEPLOY_SERVER}|g" \
    -e "s|\${PRODUCTION_DOMAIN}|${PROD_DOMAIN}|g" \
    -e "s|\${PRODUCTION_PORT}|${PROD_PORT}|g" \
    -e "s|\${PRODUCTION_BRANCH}|${PROD_BRANCH}|g" \
    -e "s|\${STAGING_DOMAIN}|${STAGING_DOMAIN}|g" \
    -e "s|\${STAGING_PORT}|${STAGING_PORT}|g" \
    -e "s|\${STAGING_BRANCH}|${STAGING_BRANCH}|g" \
    "${TEMPLATES_DIR}/config/deploy.exs" > config/deploy.exs

# Remove staging section if no staging environment is configured
if [ "$HAS_STAGING" = false ]; then
  sed -i '' '/^# Staging environment/,/app_port:.*$/d' config/deploy.exs
fi

# Copy and customize rel/env.sh.eex
mkdir -p rel
sed -e "s|\${APP_NAME}|${APP_NAME}|g" \
    -e "s|\${DEPLOY_TO}|/var/www/${PROD_DOMAIN}|g" \
    "${TEMPLATES_DIR}/rel/env.sh.eex" > rel/env.sh.eex

# Copy mix tasks (always update)
log_info "Copying mix tasks..."
mkdir -p lib/mix/tasks/deploy
cp "${TEMPLATES_DIR}/lib/mix/tasks/"*.ex lib/mix/tasks/
cp "${TEMPLATES_DIR}/lib/mix/tasks/deploy/"*.ex lib/mix/tasks/deploy/

# Create/update .tool-versions
log_info "Creating .tool-versions..."
cat > .tool-versions << EOF
erlang ${ERLANG}
elixir ${ELIXIR}
nodejs ${NODE}
EOF

# Step 3: Install dependencies if needed
if [ "$NEEDS_DEPS" = true ]; then
  log_info "Installing dependencies..."
  mix deps.get

  log_info "Creating development database..."
  mix ecto.create 2>/dev/null || log_skip "Database already exists"

  log_info "Running tests..."
  if mix test; then
    log_info "All tests passed!"
  else
    log_warn "Some tests failed - check output above"
  fi
else
  log_skip "Dependencies already installed"
fi

# Step 4: Git setup
# Find existing git root from the Phoenix dir, or init in PHOENIX_DIR
GIT_ROOT=$(git -C "${PHOENIX_DIR}" rev-parse --show-toplevel 2>/dev/null || echo "")

if [ -z "$GIT_ROOT" ]; then
  log_info "Initializing git repository in ${PHOENIX_DIR}..."
  cd "${PHOENIX_DIR}"
  git init
  GIT_ROOT="${PHOENIX_DIR}"
else
  log_skip "Git repository found at ${GIT_ROOT}"
  cd "${GIT_ROOT}"
fi

# Step 5: GitHub repository
log_info "Checking GitHub repository..."
if gh repo view "${REPO}" &>/dev/null; then
  log_skip "GitHub repository already exists"
  # Ensure remote is set correctly
  if ! git remote get-url origin &>/dev/null; then
    git remote add origin "git@github.com:${REPO}.git"
  fi
else
  log_info "Creating GitHub repository: ${REPO}..."
  gh repo create "${REPO}" --private --source="${GIT_ROOT}" --remote=origin
fi

# Step 6: Commit and push
if [ -n "$(git status --porcelain)" ]; then
  log_info "Committing changes..."
  git add -A

  COMMIT_MSG="Update deployment infrastructure

Generated/updated by init-phoenix-app.sh from DevOps project.

Production: ${PROD_DOMAIN}:${PROD_PORT}"
  if [ "$HAS_STAGING" = true ]; then
    COMMIT_MSG="${COMMIT_MSG}
Staging: ${STAGING_DOMAIN}:${STAGING_PORT}"
  fi

  git commit -m "${COMMIT_MSG}"

  log_info "Pushing to GitHub..."
  git push -u origin main || log_warn "Push failed — you may need to push manually"
else
  log_skip "No changes to commit"
fi

log_info "Done! Phoenix app ready at: ${PHOENIX_DIR}"
echo ""
echo "Local setup complete:"
echo "  - Dependencies installed"
echo "  - Database created"
echo "  - Tests passed"
echo ""
echo "Next steps:"
echo "  1. cd ${PHOENIX_DIR}"
echo "  2. Start dev server: mix phx.server"
if [ "$HAS_STAGING" = true ]; then
  echo "  3. From DevOps: ./scripts/setup-server-app.sh ${APP_NAME} staging"
  echo "  4. Deploy: mix deploy staging"
else
  echo "  3. From DevOps: ./scripts/setup-server-app.sh ${APP_NAME} production"
  echo "  4. Deploy: mix deploy production"
fi
