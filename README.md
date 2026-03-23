# Phoenix VPS Deployment

Deploy Phoenix/Elixir apps to a VPS with automated infrastructure setup. Handles the full lifecycle: app creation, server provisioning, database setup, nginx, SSL, systemd services, and zero-downtime deploys.

## Prerequisites

- **Local**: Elixir, Node.js, [yq](https://github.com/mikefarah/yq), [GitHub CLI](https://cli.github.com/)
- **Server**: Ubuntu/Debian VPS with PostgreSQL, nginx, certbot, asdf (Erlang + Elixir)
- **DNS**: Ability to create A records pointing to your VPS

## Quick Start

### 1. Configure your server

Edit `apps/apps.yaml` and fill in the defaults:

```yaml
defaults:
  user: dev
  server: ssh.yourserver.com
  vps_ip: "123.45.67.89"
  certbot_email: you@example.com
  erlang: "27.0"
  elixir: "1.18.1-otp-27"
  node: "22.11.0"
```

### 2. Register your app

Add an entry under `apps:` in `apps/apps.yaml`:

```yaml
apps:
  myapp:
    repo: yourorg/MyApp
    production:
      domain: myapp.example.com
      port: 4000
      db: myapp_prod
      branch: main
```

### 3. Initialize the app locally

```bash
./scripts/init-phoenix-app.sh myapp
```

This creates the Phoenix app (if needed) and adds deployment infrastructure: mix tasks, nginx config, systemd service template, build script, and `config/deploy.exs`.

### 4. Create DNS record

Add an A record: `myapp.example.com` -> `123.45.67.89`

### 5. Setup server and deploy

```bash
./scripts/setup-server-app.sh myapp production
```

This provisions everything on the server (directories, PostgreSQL database, `.env`, first deploy, systemd service, nginx config, SSL certificate) in one command.

### 6. Subsequent deploys

From your Phoenix app directory:

```bash
mix deploy production
```

## Project Structure

```
apps/apps.yaml                  # App registry (your apps + server config)
scripts/
  init-phoenix-app.sh           # Local setup: create app + deploy infrastructure
  setup-server-app.sh           # Server setup: provision + first deploy
templates/phoenix/
  build.sh                      # Server-side build script
  config/deploy.exs             # Deploy config template
  deploy/nginx.conf             # Nginx reverse proxy template
  deploy/app.service            # Systemd service template
  lib/mix/tasks/                # Mix tasks: deploy, deploy.nginx, deploy.service
  rel/env.sh.eex                # Release environment loader
```

## How It Works

**Local side** (`init-phoenix-app.sh`):
- Creates a new Phoenix app or adds deploy infrastructure to an existing one
- Copies mix tasks that handle SSH-based deployment
- Generates `config/deploy.exs` with environment-specific settings

**Server side** (`setup-server-app.sh`):
- Verifies DNS, creates directory structure under `/var/www/<domain>/`
- Creates PostgreSQL database and user
- Generates `.env` with `SECRET_KEY_BASE`, `DATABASE_URL`, etc.
- Runs first deploy via `mix deploy`
- Installs systemd service and nginx config
- Runs certbot for SSL

**Deploys** (`mix deploy <env>`):
- Clones/fetches code on the server
- Runs `build.sh` (deps, compile, assets, migrations, release)
- Symlinks `current` to new release
- Restarts the systemd service
- Keeps last 5 releases for rollback

## Claude Code Skill

This repo includes a Claude Code skill at `.claude/commands/deploy-phoenix/SKILL.md` that provides guided deployment. If you use [Claude Code](https://docs.anthropic.com/en/docs/claude-code), you can run `/deploy-phoenix` from within a Phoenix app directory to walk through the full setup interactively.

To use from other project directories, copy the skill to your global Claude Code commands:
```bash
cp -r .claude/commands/deploy-phoenix ~/.claude/commands/
```

Then update the `DEVOPS_REPO` path in the skill to match where you cloned this repo.
