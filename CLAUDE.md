@AGENTS.md

## Deployment (Google Cloud Run)

- GCP project `my-sure-516520`, region `asia-southeast1` (console: https://console.cloud.google.com/run/services?project=my-sure-516520)
- Live at https://sure.dev4ever.app: Cloudflare DNS-only CNAME `sure` -> `ghs.googlehosted.com`, via a Cloud Run domain mapping to `sure-web`
- Services: `sure-web` (default command, runs `db:prepare` on boot) and `sure-worker` (Sidekiq, `--no-cpu-throttling --min-instances 1`, with a throwaway TCP listener for the startup probe). Both run as service account `sure-run@my-sure-516520.iam.gserviceaccount.com`.
- Backing services:
  - Postgres on Neon (https://console.neon.tech): use the direct host, not `-pooler`; `PGSSLMODE=require`
  - Redis on Upstash (https://console.upstash.com): `rediss://` TLS URL; needs a paid or fixed plan, since Sidekiq exhausts free-tier command limits
  - Active Storage on Cloudflare R2 (https://dash.cloudflare.com): `ACTIVE_STORAGE_SERVICE=cloudflare`, bucket `dev4ever`
- Image: built from this repo, pushed to Docker Hub `acelectic/sure:<tag>` (tag defaults to the git short sha), then copied to Artifact Registry `asia-southeast1-docker.pkg.dev/my-sure-516520/sure/sure`, since Cloud Run cannot pull from Docker Hub.

### Deploy workflow

1. Fill in `.env.production` (gitignored, `chmod 600`). Non-secret settings and secret values live there. Values may be quoted; the scripts strip quotes.
2. `bin/setup-cloudrun-secrets.sh` copies the secrets into Secret Manager (`sure-secret-key-base`, `sure-db-password`, `sure-redis-url`, `sure-r2-access-key-id`, `sure-r2-secret-access-key`) and grants `sure-run` read access. Run it again after changing a secret value; it adds a new version.
3. `bin/deploy-cloudrun.sh` builds, pushes and deploys both services. It needs Docker running, `docker login` for Docker Hub, and `gcloud` logged in with access to the project. Shell variables override `.env.production`. Set `MAP_DOMAIN=true` only to create a domain mapping.
4. Check `https://sure.dev4ever.app/up` returns 200.

### Rules

- Never commit `.env.production` or print secret values. Never rotate `SECRET_KEY_BASE`; it seeds the encryption keys and rotating it makes stored data unreadable.
- Cloudflare DNS can be managed with the `cf` CLI (`cf dns records ... -z dev4ever.app`). Keep the `sure` record DNS-only until Google issues the certificate; if proxied later, set SSL/TLS to Full (strict).
- Setup details for the generic Docker install: `docs/hosting/docker.md`
