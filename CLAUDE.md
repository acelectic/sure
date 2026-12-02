@AGENTS.md

## Deployment (Google Cloud Run)

- GCP project: `my-sure-516520` (console: https://console.cloud.google.com/run/services?project=my-sure-516520)
- Domain: https://sure.dev4ever.app (Cloudflare DNS, mapped to Cloud Run service `sure-web`)
- Services: `sure-web` (default command) and `sure-worker` (`bundle exec sidekiq`, `--no-cpu-throttling --min-instances 1`), same image
- Backing services:
  - Postgres on Neon (https://console.neon.tech): direct host, not `-pooler`; `PGSSLMODE=require`
  - Redis on Upstash (https://console.upstash.com): `rediss://` TLS URL; use a paid or fixed plan, since Sidekiq exhausts free-tier command limits
  - Active Storage on Cloudflare R2 (https://dash.cloudflare.com): `ACTIVE_STORAGE_SERVICE=cloudflare`
  - DNS for `dev4ever.app` on Cloudflare: `sure` record is DNS-only (grey cloud) while Google issues the certificate
- Secrets (`SECRET_KEY_BASE`, DB password, `REDIS_URL`, R2 keys) live in Secret Manager; never commit them. Never rotate `SECRET_KEY_BASE`.
- Setup details: `docs/hosting/docker.md`
