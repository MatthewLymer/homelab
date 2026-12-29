# AGENTS.md

This file provides guidance to AI coding agents when working with code in this repository.

## Overview

Self-hosted homelab infrastructure running on **TrueNAS** (on-premises) with cloud management via **Google Cloud Platform**. Services run in Docker Compose containers, with DNS, SSL, secrets, and backups managed through Terraform and GCP.

**Domain:** `lymer.ca` with wildcard subdomains `*.lymer.ca`

## Common Commands

### Local Development
```bash
docker compose up                    # Start all services locally (uses .data/ for volumes)
docker compose up <service>          # Start a single service
docker compose logs -f <service>     # Follow logs for a service
```

### Production Deployment
```bash
./publish.sh                         # Full deploy: syncs configs, pulls secrets, starts containers
```

### Terraform (inside each module directory)
```bash
terraform init
terraform plan
terraform apply
```

Each workload under `infrastructure/` has its own Terraform state (separate `backend` config per module).

## Architecture

### Deployment Model
- **Local compose:** `compose.yml` is the base; `compose.production.yml` overlays production paths and `restart: unless-stopped` policies.
- **`publish.sh`:** Orchestrates deployment — grants Docker access on TrueNAS, creates remote directories, pulls secrets from GCP Secret Manager, tars/syncs configs, and brings containers up.
- **Secrets:** All credentials are fetched from GCP Secret Manager at deploy time in `publish.sh`. Some are written to service subdirectories under `$WORKSPACE_ROOT` on TrueNAS and mounted read-only (e.g. `certbot_sa_key.json`, `homelink_sa_key.json`, `allowed-emails.txt` for `oauth2-proxy-*`); others are passed to `docker compose` as environment variables (Transmission OpenVPN creds, OAuth2 proxy client/cookie secrets, Sonarr/Radarr API keys, RomM DB/auth secrets).

### Services (compose.yml)
| Service | Role | Internal Port | Nginx Subdomain |
|---------|------|--------------|-----------------|
| nginx | Reverse proxy + SSL termination | 443 (HTTPS), 80 (HTTP) — host 13448, 10808 | — |
| certbot | DNS-01 SSL cert renewal (12h cycle) | — | — |
| homelink | Dynamic DNS updater (15min poll) | — | — |
| autoheal | Restarts unhealthy containers | — | — |
| actual | Budget manager | 5006 | `budget.*` |
| jellyfin | Media server | 8096 | `media.*` |
| transmission | Torrent client + OpenVPN | 9091 | `transmission.*` |
| sonarr | TV media manager (search, grab, monitor) | 8989 | `sonarr.*` |
| radarr | Movie manager (search, grab, monitor) | 7878 | `radarr.*` |
| prowlarr | Indexer manager | 9696 | `prowlarr.*` |
| unpackerr | Archive extractor for Sonarr/Radarr | 5656 | — |
| oauth2-proxy-administrators | Google auth handler for admin-only services | 4180 | `auth-administrators.*` |
| oauth2-proxy-requesters | Google auth handler for requester-accessible services | 4180 | `auth-requesters.*` |
| seerr | Media request manager | 5055 | `requests.*` |
| romm-db | MariaDB database for RomM | 3306 | — |
| romm | ROM/game library manager | 8080 | `gaming.*` |

### Nginx Routing Pattern
Nginx uses dynamic `$target` variables resolved via Docker's internal DNS (`resolver 127.0.0.11`) so services can be unavailable without crashing nginx:
```nginx
set $target "http://actual:5006";
proxy_pass $target;
```
Custom configs go in `workloads/nginx/conf.d/custom/` (mounted read-only at `/etc/nginx/conf.d/custom/`), and templates go in `workloads/nginx/templates/` (mounted read-only at `/etc/nginx/templates/`). `default.conf.template` loads `custom/default.conf` without clobbering the base image's files. See `workloads/nginx/README.md` for details.

Nginx hot-reloads when SSL certificates change (checked every 60 min via `workloads/nginx/docker-entrypoint.d/50-hot-reload.sh`).

### SSL / DNS
- Certbot uses DNS-01 validation via a GCP service account (no port 80/443 needed).
- `homelink` fetches the external IP from `icanhazip.com` and updates the `*.lymer.ca` A record in Cloud DNS.

### Terraform Structure (`infrastructure/`)
Each subdirectory is an independent Terraform module with its own GCS backend:
- `project/` — GCP project, DNS zone, billing, MX records
- `wl-certbot/` — Service account + Secret Manager entry for certbot
- `wl-homelink/` — Service account + Secret Manager entry for homelink
- `wl-transmission/` — OpenVPN credentials in Secret Manager
- `wl-backups/` — Cloud Storage backup infrastructure
- `wl-lymersite/` — Apex `lymer.ca` A/AAAA and `www.lymer.ca` CNAME DNS records

### Media Pipeline
Sonarr (TV) and Radarr (movies) use Prowlarr for indexers, trigger Transmission for downloads (into `/tv-sonarr` and `/radarr` directories), and manage their own file organization, with Unpackerr extracting archives. Transmission's `on-torrent-done.sh` explicitly skips transfers in `/tv-sonarr` and `/radarr`, and only organizes manually-initiated downloads via hardlinks into `/data/shows/`, `/data/movies/`, or `/data/other/`. Jellyfin serves the library from shared NAS paths (`/mnt/main/`).

### Finances Automation (`workloads/finances/`)
Standalone Node.js/TypeScript Express app with its own `docker-compose.yaml`. Uses Selenium (standalone-chromium) to scrape TD Easyweb accounts. Has a Finite State Machine for MFA flows and stores data in an encrypted volume.

## Key Files
- `compose.yml` — All service definitions
- `compose.production.yml` — Production path/restart overrides
- `.env` — `DOMAIN`, `ZONE`, `GOOGLE_PROJECT` (non-sensitive)
- `publish.sh` — Deployment script; sets `SSH_CREDS=deployer@truenas.local`, `WORKSPACE_ROOT=/mnt/main/home/deployer/homelab`
- `workloads/nginx/conf.d/custom/` — Nginx virtual host configs
- `workloads/nginx/templates/` — Nginx config templates
- `workloads/transmission/scripts/` — Post-download organization scripts
