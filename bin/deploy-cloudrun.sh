#!/usr/bin/env bash
# Deploy Sure to Google Cloud Run: web + Sidekiq worker from one image.
# Backing services: Neon (Postgres), Upstash (Redis), Cloudflare R2 (storage).
#
# Usage:  REGION=asia-southeast1 DB_HOST=ep-xxx.neon.tech POSTGRES_USER=... \
#         CLOUDFLARE_ACCOUNT_ID=... CLOUDFLARE_BUCKET=... bin/deploy-cloudrun.sh
#
# Secrets are never passed through this script. Create them once in Secret Manager
# (names below) and make sure the Cloud Run runtime service account can read them.
set -euo pipefail

# Prefill from .env.production (KEY=VALUE lines only, never executed); shell env wins.
ENV_FILE="${ENV_FILE:-$(dirname "$0")/../.env.production}"
if [ -f "$ENV_FILE" ]; then
  while IFS='=' read -r k v; do
    case "$k" in ''|\#*) continue ;; esac
    v="${v%\"}"; v="${v#\"}"; v="${v%\'}"; v="${v#\'}" # strip surrounding quotes
    [ -z "${!k:-}" ] && export "$k=$v"
  done < "$ENV_FILE"
fi

PROJECT="${PROJECT:-my-sure-516520}"
REGION="${REGION:?Set REGION, e.g. asia-southeast1}"
DOMAIN="${DOMAIN:-sure.dev4ever.app}"
SOURCE_IMAGE="${SOURCE_IMAGE:-acelectic/sure}" # Docker Hub repo the image is pushed to
SURE_IMAGE_TAG="${SURE_IMAGE_TAG:-$(git rev-parse --short HEAD)}" # default: current commit
REPO="${REPO:-sure}"
MAP_DOMAIN="${MAP_DOMAIN:-false}" # true = also create the Cloud Run domain mapping

# Non-secret config, required
: "${DB_HOST:?Neon DIRECT host (not -pooler)}"
case "$DB_HOST$POSTGRES_USER$CLOUDFLARE_ACCOUNT_ID$CLOUDFLARE_BUCKET" in *CHANGEME*) echo "Fill in the CHANGEME values in .env.production" >&2; exit 1 ;; esac
: "${POSTGRES_USER:?}"
: "${CLOUDFLARE_ACCOUNT_ID:?}"
: "${CLOUDFLARE_BUCKET:?}"
POSTGRES_DB="${POSTGRES_DB:-sure_production}"

# Secret Manager secret names (override if yours differ)
S_KEY="${S_KEY:-sure-secret-key-base}"
S_DB="${S_DB:-sure-db-password}"
S_REDIS="${S_REDIS:-sure-redis-url}"
S_R2_ID="${S_R2_ID:-sure-r2-access-key-id}"
S_R2_SECRET="${S_R2_SECRET:-sure-r2-secret-access-key}"

RUNTIME_SA="${RUNTIME_SA:-sure-run@${PROJECT}.iam.gserviceaccount.com}"
IMAGE="${REGION}-docker.pkg.dev/${PROJECT}/${REPO}/sure:${SURE_IMAGE_TAG}"
gc() { gcloud --project "$PROJECT" "$@"; }

echo "==> Checking secrets exist"
for s in "$S_KEY" "$S_DB" "$S_REDIS" "$S_R2_ID" "$S_R2_SECRET"; do
  gc secrets describe "$s" >/dev/null || { echo "Missing secret: $s" >&2; exit 1; }
done

echo "==> Enabling APIs"
gc services enable run.googleapis.com artifactregistry.googleapis.com secretmanager.googleapis.com

echo "==> Building ${SOURCE_IMAGE}:${SURE_IMAGE_TAG} and pushing to Docker Hub (needs docker login)"
docker info >/dev/null 2>&1 || { echo "Docker is not running" >&2; exit 1; }
# Builds for the host platform; Cloud Run needs linux/amd64, so build on an x86_64 machine.
# .dockerignore keeps /.env* (including .env.production) out of the build context.
docker build --build-arg "BUILD_COMMIT_SHA=$(git rev-parse HEAD)" \
  -t "${SOURCE_IMAGE}:${SURE_IMAGE_TAG}" .
docker push "${SOURCE_IMAGE}:${SURE_IMAGE_TAG}"

echo "==> Copying image to Artifact Registry (Cloud Run cannot pull from Docker Hub directly)"
gc artifacts repositories describe "$REPO" --location "$REGION" >/dev/null 2>&1 ||
  gc artifacts repositories create "$REPO" --repository-format docker --location "$REGION"
gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet
docker tag "${SOURCE_IMAGE}:${SURE_IMAGE_TAG}" "$IMAGE"
docker push "$IMAGE"

ENV_VARS="DB_HOST=${DB_HOST},POSTGRES_USER=${POSTGRES_USER},POSTGRES_DB=${POSTGRES_DB},PGSSLMODE=require"
ENV_VARS+=",ACTIVE_STORAGE_SERVICE=cloudflare,CLOUDFLARE_ACCOUNT_ID=${CLOUDFLARE_ACCOUNT_ID},CLOUDFLARE_BUCKET=${CLOUDFLARE_BUCKET}"
ENV_VARS+=",APP_DOMAIN=${DOMAIN},ALLOWED_HOSTS=${DOMAIN},ALLOWED_ORIGINS=https://${DOMAIN}"
SECRETS="SECRET_KEY_BASE=${S_KEY}:latest,POSTGRES_PASSWORD=${S_DB}:latest,REDIS_URL=${S_REDIS}:latest"
SECRETS+=",CLOUDFLARE_ACCESS_KEY_ID=${S_R2_ID}:latest,CLOUDFLARE_SECRET_ACCESS_KEY=${S_R2_SECRET}:latest"

echo "==> Deploying sure-web (runs db:prepare on boot)"
gc run deploy sure-web \
  --image "$IMAGE" --region "$REGION" --port 3000 \
  --allow-unauthenticated --cpu-boost \
  --memory 1Gi --cpu 1 --min-instances 0 --max-instances "${WEB_MAX_INSTANCES:-3}" \
  --service-account "$RUNTIME_SA" --set-env-vars "$ENV_VARS" --set-secrets "$SECRETS"

echo "==> Deploying sure-worker (Sidekiq)"
# Cloud Run services must listen on $PORT, Sidekiq does not, so a throwaway TCP
# listener runs beside it to pass the startup probe.
# ponytail: tiny listener hack, move to Cloud Run worker pools or a GCE VM if it misbehaves.
WORKER_CMD='ruby -rsocket -e "s=TCPServer.new(\"0.0.0.0\",ENV[\"PORT\"].to_i);loop{s.accept.close}" & exec bundle exec sidekiq'
gc run deploy sure-worker \
  --image "$IMAGE" --region "$REGION" --port 8080 \
  --no-allow-unauthenticated \
  --no-cpu-throttling --min-instances 1 --max-instances 1 \
  --memory 1Gi --cpu 1 \
  --args "^@^sh@-c@${WORKER_CMD}" \
  --service-account "$RUNTIME_SA" --set-env-vars "$ENV_VARS" --set-secrets "$SECRETS"

if [ "$MAP_DOMAIN" = "true" ]; then
  echo "==> Mapping ${DOMAIN} (needs domain verified: gcloud domains verify)"
  gc beta run domain-mappings create --service sure-web --domain "$DOMAIN" --region "$REGION"
  gc beta run domain-mappings describe --domain "$DOMAIN" --region "$REGION" \
    --format 'value(status.resourceRecords)'
  echo "Add those records in Cloudflare as DNS-only (grey cloud) until the certificate is issued."
fi

echo "==> Done"
gc run services describe sure-web --region "$REGION" --format 'value(status.url)'
