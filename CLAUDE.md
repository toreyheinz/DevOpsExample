# DevOps Repository - Phoenix Deployment

VPS infrastructure and deployment scripts for Phoenix/Elixir applications.

## Setup

Before using, update `apps/apps.yaml` with your server details:
- `defaults.server` - SSH hostname
- `defaults.vps_ip` - Server IP address
- `defaults.user` - SSH user
- `defaults.certbot_email` - Email for Let's Encrypt

## Server Access

```bash
ssh <user>@<server>
```

## Critical Knowledge

### DNS First
Always configure a DNS A record pointing to your VPS IP **before** nginx/SSL setup.

### Port Allocation
- **4000-4099**: Phoenix/Elixir apps
- All services bind to localhost, proxied via nginx

### asdf Sourcing
Systemd services for asdf-managed languages must source asdf:
```ini
ExecStart=/bin/bash -c 'source /home/dev/.asdf/asdf.sh && command'
```

### Systemd Environment Variables
**Problem**: Special characters in `Environment=` cause parsing errors.
**Solution**: Use `EnvironmentFile` instead (mode 600):
```ini
[Service]
EnvironmentFile=/home/dev/.appname.env
```

## Deployment Workflow

### First Deploy
```bash
# 1. Add app to apps/apps.yaml
# 2. Local setup (creates Phoenix app + deployment infrastructure)
./scripts/init-phoenix-app.sh appname

# 3. Server setup + first deploy (dirs, DB, .env, deploy, service, nginx, certbot)
./scripts/setup-server-app.sh appname staging

# Optional: --setup-only for dirs/DB/.env without deploying
./scripts/setup-server-app.sh appname staging --setup-only
```

### Subsequent Deploys
```bash
mix deploy staging
mix deploy production
```

### Phoenix/Elixir Details
- `mix release` for production builds
- Deploy to `/var/www/<domain>/releases/`
- Symlink `/var/www/<domain>/current` to latest
- Service naming: `{app}-{env}` (e.g., `myapp-staging`, `myapp-production`)
- Nginx configs named by domain for multi-env support
- All config via `.env` environment variables

### After `mix deploy.nginx`
Must re-run certbot (overwrites SSL config):
```bash
ssh <user>@<server> 'sudo certbot --nginx -d <domain>'
```

## Troubleshooting

### Service won't start
```bash
sudo systemctl status <service>
sudo journalctl -u <service> -n 50
```

### 502 Bad Gateway
```bash
sudo ss -tulpn | grep <PORT>
sudo tail -f /var/log/nginx/<app>_error.log
```

### Database connection errors
- Check password for special characters
- Verify environment file exists (mode 600)
- Test connection manually
