import Config

# Deployment configuration for Mix.Tasks.Deploy
# See: lib/mix/tasks/deploy.ex

# Shared configuration across all environments
config :deploy,
  repository: "git@github.com:${GITHUB_REPO}.git",
  shared_dirs: ["tmp", "logs"],
  shared_files: [".env"],
  build_script: "./build.sh",
  app_name: "${APP_NAME}"

# Production environment configuration
config :deploy, :production,
  branch: "${PRODUCTION_BRANCH}",
  user: "${DEPLOY_USER}",
  domain: "${DEPLOY_SERVER}",
  port: 22,
  deploy_to: "/var/www/${PRODUCTION_DOMAIN}",
  url: "https://${PRODUCTION_DOMAIN}",
  app_port: ${PRODUCTION_PORT}

# Staging environment configuration
config :deploy, :staging,
  branch: "${STAGING_BRANCH}",
  user: "${DEPLOY_USER}",
  domain: "${DEPLOY_SERVER}",
  port: 22,
  deploy_to: "/var/www/${STAGING_DOMAIN}",
  url: "https://${STAGING_DOMAIN}",
  app_port: ${STAGING_PORT}
