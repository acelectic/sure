#!/usr/bin/env bash
# Create the Secret Manager secrets that bin/deploy-cloudrun.sh mounts, and let the
# Cloud Run runtime service account read them. Values are prompted for (hidden) or
# taken from the environment, and are never echoed or written to disk.
#
# Usage: bin/setup-cloudrun-secrets.sh        # then bin/deploy-cloudrun.sh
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
RUNTIME_SA="${RUNTIME_SA:-sure-run@${PROJECT}.iam.gserviceaccount.com}" # dedicated runtime service account
gc() { gcloud --project "$PROJECT" "$@"; }

gc services enable secretmanager.googleapis.com iam.googleapis.com
gc iam service-accounts describe "$RUNTIME_SA" >/dev/null 2>&1 ||
  gc iam service-accounts create "${RUNTIME_SA%%@*}" --display-name "Sure Cloud Run runtime"

# put NAME ENV_VAR PROMPT [generate]
#   - existing secret + no value given -> left untouched
#   - "generate" -> random 64-byte hex when missing (SECRET_KEY_BASE)
put() {
  local name="$1" var="$2" prompt="$3" gen="${4:-}" value="${!2:-}"
  if gc secrets describe "$name" >/dev/null 2>&1; then
    if [ "$gen" = generate ]; then
      echo "skip   $name (exists; never rotate SECRET_KEY_BASE, it makes encrypted data unreadable)"
      return
    fi
    if [ -z "$value" ]; then
      read -r -s -p "$prompt (blank = keep existing): " value; echo
      [ -z "$value" ] && { echo "keep   $name"; return; }
    fi
    printf %s "$value" | gc secrets versions add "$name" --data-file=-
    echo "update $name"
    return
  fi
  if [ -z "$value" ] && [ "$gen" = generate ]; then
    value=$(openssl rand -hex 64)
  fi
  if [ -z "$value" ]; then
    read -r -s -p "$prompt: " value; echo
  fi
  [ -n "$value" ] || { echo "No value for $name" >&2; exit 1; }
  printf %s "$value" | gc secrets create "$name" --replication-policy automatic --data-file=-
  echo "create $name"
}

put "${S_KEY:-sure-secret-key-base}"          SECRET_KEY_BASE              "SECRET_KEY_BASE"                      generate
put "${S_DB:-sure-db-password}"               POSTGRES_PASSWORD            "Neon database password"
put "${S_REDIS:-sure-redis-url}"              REDIS_URL                    "Upstash URL (rediss://default:...@host:6379)"
put "${S_R2_ID:-sure-r2-access-key-id}"       CLOUDFLARE_ACCESS_KEY_ID     "R2 access key id"
put "${S_R2_SECRET:-sure-r2-secret-access-key}" CLOUDFLARE_SECRET_ACCESS_KEY "R2 secret access key"

for s in "${S_KEY:-sure-secret-key-base}" "${S_DB:-sure-db-password}" "${S_REDIS:-sure-redis-url}" \
         "${S_R2_ID:-sure-r2-access-key-id}" "${S_R2_SECRET:-sure-r2-secret-access-key}"; do
  gc secrets add-iam-policy-binding "$s" \
    --member "serviceAccount:${RUNTIME_SA}" --role roles/secretmanager.secretAccessor >/dev/null
done
echo "Granted secretAccessor to ${RUNTIME_SA}. Next: bin/deploy-cloudrun.sh"
