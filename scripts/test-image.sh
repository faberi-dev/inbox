#!/usr/bin/env bash

set -Eeuo pipefail

if [[ $# -ne 1 ]]; then
  echo "Uso: $0 <imagem>" >&2
  exit 2
fi

image_ref=$1
test_id="faberi-inbox-test-$$"
network_name="$test_id"
postgres_name="$test_id-postgres"
redis_name="$test_id-redis"
rails_name="$test_id-rails"
test_password=$(openssl rand -hex 16)
test_key=$(openssl rand -hex 32)
login_html=$(mktemp)

cleanup() {
  status=$?
  trap - EXIT INT TERM
  if [[ $status -ne 0 ]] && docker inspect "$rails_name" >/dev/null 2>&1; then
    docker logs --tail 200 "$rails_name" >&2 || true
  fi
  docker rm -f "$rails_name" "$postgres_name" "$redis_name" >/dev/null 2>&1 || true
  docker network rm "$network_name" >/dev/null 2>&1 || true
  rm -f "$login_html"
  exit "$status"
}
trap cleanup EXIT INT TERM

docker image inspect "$image_ref" >/dev/null
docker network create "$network_name" >/dev/null

docker run -d --name "$postgres_name" --network "$network_name" \
  --network-alias postgres \
  -e POSTGRES_DB=chatwoot \
  -e POSTGRES_USER=postgres \
  -e "POSTGRES_PASSWORD=$test_password" \
  pgvector/pgvector:pg16 >/dev/null

docker run -d --name "$redis_name" --network "$network_name" \
  --network-alias redis redis:7-alpine >/dev/null

for _ in $(seq 1 60); do
  if docker exec "$postgres_name" pg_isready -U postgres -d chatwoot >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "$postgres_name" pg_isready -U postgres -d chatwoot >/dev/null

common_env=(
  -e RAILS_ENV=production
  -e NODE_ENV=production
  -e "SECRET_KEY_BASE=$test_key"
  -e FRONTEND_URL=http://127.0.0.1:3000
  -e POSTGRES_HOST=postgres
  -e POSTGRES_DATABASE=chatwoot
  -e POSTGRES_USERNAME=postgres
  -e "POSTGRES_PASSWORD=$test_password"
  -e REDIS_URL=redis://redis:6379
  -e ACTIVE_STORAGE_SERVICE=local
  -e RAILS_LOG_TO_STDOUT=true
  -e RAILS_SERVE_STATIC_FILES=true
)

docker run --rm --network "$network_name" "${common_env[@]}" \
  "$image_ref" bundle exec rails db:chatwoot_prepare

docker run --rm --network "$network_name" "${common_env[@]}" \
  "$image_ref" bundle exec rails runner \
  'Redis::Alfred.delete(Redis::Alfred::CHATWOOT_INSTALLATION_ONBOARDING)'

docker run -d --name "$rails_name" --network "$network_name" \
  -p 127.0.0.1::3000 "${common_env[@]}" \
  "$image_ref" bundle exec rails server -p 3000 -b 0.0.0.0 >/dev/null

host_port=$(docker port "$rails_name" 3000/tcp | head -n 1 | awk -F: '{print $NF}')
base_url="http://127.0.0.1:$host_port"

for _ in $(seq 1 90); do
  if curl -fsS --max-time 5 "$base_url/app/login" -o "$login_html"; then
    break
  fi
  sleep 2
done

root_status=$(curl -sS -L --max-time 10 -o /dev/null -w '%{http_code}' "$base_url/")
login_status=$(curl -sS --max-time 10 -o "$login_html" -w '%{http_code}' "$base_url/app/login")
favicon_status=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "$base_url/favicon.ico")
logo_status=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "$base_url/brand-assets/logo.svg")

if [[ "$root_status" != 200 || "$login_status" != 200 || "$favicon_status" != 200 || "$logo_status" != 200 ]]; then
  echo "Status inesperado: /=$root_status login=$login_status favicon=$favicon_status logo=$logo_status" >&2
  exit 1
fi

page_title=$(tr '\n' ' ' < "$login_html" | sed -n 's#.*<title>[[:space:]]*\([^<]*\)[[:space:]]*</title>.*#\1#p')
page_title=$(echo "$page_title" | xargs)

if [[ -z "$page_title" ]] || [[ "$page_title" != *Faberi* ]]; then
  echo "Título inesperado: $page_title" >&2
  exit 1
fi

if [[ "$page_title" == *Chatwoot* ]]; then
  echo "O título ainda contém Chatwoot: $page_title" >&2
  exit 1
fi

echo "Imagem validada: $image_ref"
echo "Título validado: $page_title"
