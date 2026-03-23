# Phoenix Deployment Templates

These templates are used by `init-phoenix-app.sh` to create new Phoenix applications with deployment infrastructure pre-configured.

## Template Variables

The following variables are replaced during app initialization:

| Variable | Description | Example |
|----------|-------------|---------|
| `${APP_NAME}` | Application name (snake_case) | `myapp` |
| `${GITHUB_REPO}` | GitHub repository (org/name) | `myorg/MyApp` |
| `${DEPLOY_USER}` | SSH user for deployment | `dev` |
| `${DEPLOY_SERVER}` | SSH hostname for deployment | `ssh.example.com` |
| `${PRODUCTION_DOMAIN}` | Production domain | `myapp.com` |
| `${PRODUCTION_PORT}` | Production port | `4010` |
| `${STAGING_DOMAIN}` | Staging domain | `myapp-staging.example.com` |
| `${STAGING_PORT}` | Staging port | `4011` |
| `${DEPLOY_TO}` | Server deploy path | `/var/www/myapp.com` |
| `${APP_PORT}` | Port for nginx template | `4010` |
| `${SERVER_NAME}` | Domain for nginx template | `myapp.com` |
| `${PHX_HOST}` | Phoenix host for systemd | `myapp.com` |

## Files

### config/deploy.exs
Deployment configuration for `mix deploy`, `mix deploy.nginx`, etc.

### deploy/nginx.conf
Nginx reverse proxy configuration. Proxies all requests to Phoenix (including static files).

### deploy/app.service
Systemd service template.

### build.sh
Server-side build script. Runs on the VPS during deployment.

### rel/env.sh.eex
Release environment script. Loads `.env` from shared directory.

### lib/mix/tasks/
Mix tasks for deployment:
- `deploy.ex` - Main deployment task (`mix deploy [env]`)
- `deploy.nginx.ex` - Update nginx config (`mix deploy.nginx [env]`)
- `deploy.service.ex` - Update systemd service (`mix deploy.service [env]`)
- `deploy.setup.ex` - Initial server setup (`mix deploy.setup [env]`)

## Workflow

1. **DevOps**: Run `init-phoenix-app.sh appname` - Creates new Phoenix app with these templates
2. **DevOps**: Run `setup-server-app.sh appname staging` - Sets up server infrastructure
3. **App**: Run `mix deploy staging` - Deploy to staging
4. **App**: Run `mix deploy production` - Deploy to production

## Notes

- Templates use `${VAR}` placeholder syntax (bash-style)
- Nginx config proxies ALL requests to Phoenix (no static file handling)
- Build script sources asdf explicitly for non-interactive SSH
- rel/env.sh.eex loads environment from shared/.env
