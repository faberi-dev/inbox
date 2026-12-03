#!/usr/bin/env bash
set -Eeuo pipefail

readonly APP_DIR="${FABERI_INBOX_APP_DIR:-/opt/faberi-inbox}"
readonly BACKUP_DIR="${APP_DIR}/backups"
readonly COMPOSE_FILE="${APP_DIR}/docker-compose.yml"
readonly ROLLBACK_FILE="${APP_DIR}/docker-compose.rollback.yml"
readonly ROLLBACK_IMAGE="${FABERI_INBOX_ROLLBACK_IMAGE:-faberi-inbox-rollback:previous}"
readonly ROLLBACK_STATE="${APP_DIR}/.last-update-backup"
readonly FAILED_IMAGE_STATE="${APP_DIR}/.failed-update-image"
readonly HEALTH_URL="${FABERI_INBOX_HEALTH_URL:-https://inbox.faberi.dev/api}"
readonly LOG_FILE="${FABERI_INBOX_LOG_FILE:-/var/log/faberi-inbox-update.log}"
readonly LOCK_FILE="${FABERI_INBOX_LOCK_FILE:-/run/lock/faberi-inbox-update.lock}"

backup_file=""
previous_image_id=""
target_image_id=""

log() {
  printf '%s %s\n' "$(date --iso-8601=seconds)" "$*" >>"${LOG_FILE}"
}

compose() {
  docker compose --project-directory "${APP_DIR}" --file "${COMPOSE_FILE}" "$@"
}

acquire_lock() {
  umask 077
  mkdir -p "$(dirname "${LOG_FILE}")"
  touch "${LOG_FILE}"
  chmod 0640 "${LOG_FILE}"
  mkdir -p "$(dirname "${LOCK_FILE}")"
  exec 9>"${LOCK_FILE}"
  flock --nonblock 9
}

wait_for_api() {
  local deadline=$((SECONDS + 180))
  local remaining
  local request_timeout
  local status

  while (( (remaining = deadline - SECONDS) > 0 )); do
    request_timeout=$((remaining < 10 ? remaining : 10))
    status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
      --connect-timeout 5 --max-time "${request_timeout}" "${HEALTH_URL}" 2>/dev/null || true)"
    if [[ "${status}" == "200" ]]; then
      return 0
    fi
    remaining=$((deadline - SECONDS))
    if (( remaining > 0 )); then
      sleep "$((remaining < 5 ? remaining : 5))"
    fi
  done

  return 1
}

create_backup() {
  local backup_kind="$1"
  local temporary_file

  install -d -m 0700 "${BACKUP_DIR}"
  backup_file="${BACKUP_DIR}/chatwoot-${backup_kind}-$(date --utc +%Y%m%dT%H%M%SZ).dump"
  temporary_file="${backup_file}.partial"

  if ! compose exec -T postgres sh -ceu '
    database="${POSTGRES_DB:-postgres}"
    user="${POSTGRES_USER:-postgres}"
    pg_dump --format=custom --compress=9 --create --no-owner --no-privileges \
      --username="$user" --dbname="$database"
  ' \
    >"${temporary_file}"; then
    rm -f "${temporary_file}"
    log "ERRO backup do PostgreSQL falhou"
    return 1
  fi

  chmod 0600 "${temporary_file}"
  mv "${temporary_file}" "${backup_file}"
  find "${BACKUP_DIR}" -type f -name 'chatwoot-*.dump' -mmin +10080 -delete
}

restore_database() {
  compose stop rails sidekiq >/dev/null 2>&1 || true

  compose exec -T postgres sh -ceu '
    database="${POSTGRES_DB:-postgres}"
    user="${POSTGRES_USER:-postgres}"
    dropdb --force --if-exists --username="$user" "$database"
    pg_restore --clean --if-exists --create --no-owner --no-privileges \
      --username="$user" --dbname=postgres
  ' <"${backup_file}" >/dev/null
}

write_rollback_override() {
  local temporary_file="${ROLLBACK_FILE}.tmp"

  printf '%s\n' \
    'services:' \
    '  rails:' \
    "    image: ${ROLLBACK_IMAGE}" \
    '  sidekiq:' \
    "    image: ${ROLLBACK_IMAGE}" \
    >"${temporary_file}"
  chmod 0600 "${temporary_file}"
  mv "${temporary_file}" "${ROLLBACK_FILE}"
}

perform_rollback() {
  local reason="$1"

  log "AVISO ${reason}; reversão iniciada"

  if ! restore_database; then
    log "ERRO a restauração do PostgreSQL falhou"
    return 1
  fi

  write_rollback_override
  if ! docker compose --project-directory "${APP_DIR}" \
    --file "${COMPOSE_FILE}" --file "${ROLLBACK_FILE}" \
    up --detach rails sidekiq >/dev/null 2>&1; then
    log "ERRO a imagem anterior não iniciou"
    return 1
  fi

  if ! wait_for_api; then
    log "ERRO a API não respondeu após a reversão"
    return 1
  fi

  log "OK reversão concluída com ${previous_image_id}"
}

save_rollback_state() {
  local temporary_file="${ROLLBACK_STATE}.tmp"

  printf '%s\n' "${backup_file}" >"${temporary_file}"
  chmod 0600 "${temporary_file}"
  mv "${temporary_file}" "${ROLLBACK_STATE}"
}

mark_failed_image() {
  local temporary_file="${FAILED_IMAGE_STATE}.tmp"

  printf '%s\n' "${target_image_id}" >"${temporary_file}"
  chmod 0600 "${temporary_file}"
  mv "${temporary_file}" "${FAILED_IMAGE_STATE}"
}

handle_update_failure() {
  local reason="$1"

  mark_failed_image
  log "ERRO ${reason}"
  perform_rollback "${reason}"
}

manual_rollback() {
  local app_image

  if ! acquire_lock; then
    log "OK outra atualização está em execução"
    return 0
  fi

  if ! docker image inspect "${ROLLBACK_IMAGE}" >/dev/null 2>&1; then
    log "ERRO não existe uma imagem anterior para reversão"
    return 1
  fi

  if [[ ! -f "${ROLLBACK_STATE}" ]]; then
    log "ERRO não existe um backup associado à imagem anterior"
    return 1
  fi

  backup_file="$(<"${ROLLBACK_STATE}")"
  if [[ "${backup_file}" != "${BACKUP_DIR}"/chatwoot-*.dump || ! -f "${backup_file}" ]]; then
    log "ERRO o backup associado à imagem anterior não está disponível"
    return 1
  fi

  previous_image_id="$(docker image inspect --format '{{.Id}}' "${ROLLBACK_IMAGE}")"
  app_image="$(compose config --no-env-resolution --format json | python3 -c \
    'import json,sys; print(json.load(sys.stdin)["services"]["rails"]["image"])')"
  target_image_id="$(docker image inspect --format '{{.Id}}' "${app_image}")"
  mark_failed_image
  perform_rollback "reversão manual solicitada"
}

main() {
  local app_image
  local failed_image_id=""
  local rails_container

  if ! acquire_lock; then
    log "OK outra atualização está em execução"
    return 0
  fi

  cd "${APP_DIR}"
  rails_container="$(compose ps --quiet rails)"
  if [[ -z "${rails_container}" ]]; then
    log "ERRO o container rails não está em execução"
    return 1
  fi

  previous_image_id="$(docker inspect --format '{{.Image}}' "${rails_container}")"
  app_image="$(compose config --no-env-resolution --format json | python3 -c \
    'import json,sys; print(json.load(sys.stdin)["services"]["rails"]["image"])')"

  create_backup "daily"
  log "OK backup criado em ${backup_file}"

  if ! compose pull --quiet rails sidekiq >/dev/null 2>&1; then
    log "ERRO download da imagem falhou"
    return 1
  fi

  target_image_id="$(docker image inspect --format '{{.Id}}' "${app_image}")"
  if [[ "${target_image_id}" == "${previous_image_id}" ]]; then
    log "OK sem atualização de imagem"
    return 0
  fi

  if [[ -f "${FAILED_IMAGE_STATE}" ]]; then
    failed_image_id="$(<"${FAILED_IMAGE_STATE}")"
  fi
  if [[ "${target_image_id}" == "${failed_image_id}" ]]; then
    log "AVISO imagem ignorada após uma falha anterior: ${target_image_id}"
    return 0
  fi

  docker image tag "${previous_image_id}" "${ROLLBACK_IMAGE}"

  if ! compose stop rails sidekiq >/dev/null 2>&1; then
    log "ERRO não foi possível pausar os serviços"
    compose start rails sidekiq >/dev/null 2>&1 || true
    return 1
  fi
  if ! create_backup "pre-update"; then
    compose start rails sidekiq >/dev/null 2>&1 || true
    return 1
  fi
  log "OK backup de atualização criado em ${backup_file}"
  if ! save_rollback_state; then
    log "ERRO não foi possível salvar o estado de reversão"
    compose start rails sidekiq >/dev/null 2>&1 || true
    return 1
  fi

  if ! compose run --rm rails bundle exec rails db:chatwoot_prepare >/dev/null 2>&1; then
    handle_update_failure "falha na preparação do banco de dados"
    return 1
  fi

  if ! compose up --detach >/dev/null 2>&1; then
    handle_update_failure "falha na inicialização dos serviços"
    return 1
  fi

  if ! wait_for_api; then
    handle_update_failure "falha na verificação da API"
    return 1
  fi

  rm -f "${ROLLBACK_FILE}"
  rm -f "${FAILED_IMAGE_STATE}"
  log "OK atualização concluída de ${previous_image_id} para ${target_image_id}"
}

case "${1:-}" in
  "")
    main
    ;;
  --rollback)
    manual_rollback
    ;;
  *)
    printf 'Uso: %s [--rollback]\n' "$0" >&2
    exit 2
    ;;
esac
