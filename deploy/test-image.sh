#!/usr/bin/env bash
# Ejecutar desde la raíz después de: docker build -t indupedidos:ci .
set -Eeuo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

project="${CI_COMPOSE_PROJECT:-indupedidos-ci-$$}"
[[ "$project" =~ ^indupedidos-ci-[a-z0-9-]+$ ]] || {
  echo "El proyecto de pruebas debe empezar con indupedidos-ci-" >&2
  exit 1
}
command -v openssl >/dev/null
CI_TLS_DIR="$(mktemp -d "$PWD/.ci-tls.XXXXXX")"
export CI_TLS_DIR
compose=(docker compose --env-file /dev/null -p "$project" -f compose.ci.yml)
cleanup() {
  result=$?
  if (( result != 0 )); then
    "${compose[@]}" logs --tail 100 || true
  fi
  # Solo el proyecto efímero; nunca los volúmenes de desarrollo o producción.
  "${compose[@]}" down --volumes --remove-orphans || true
  rm -rf -- "$CI_TLS_DIR"
  exit "$result"
}
trap cleanup EXIT

# Certificado local de prueba, confiado explícitamente por el cliente de CI.
# No se solicitan certificados a Let's Encrypt durante las pruebas.
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -addext 'subjectAltName=DNS:localhost,DNS:proxy' \
  -keyout "$CI_TLS_DIR/privkey.pem" -out "$CI_TLS_DIR/fullchain.pem" 2>/dev/null
chmod 644 "$CI_TLS_DIR/fullchain.pem"
mkdir -p "$CI_TLS_DIR/acme/.well-known/acme-challenge"
printf 'acme-ci-ok' > "$CI_TLS_DIR/acme/.well-known/acme-challenge/ci-token"

"${compose[@]}" config --quiet
"${compose[@]}" run --rm --no-deps proxy-bootstrap httpd -t -D HTTP_ONLY
"${compose[@]}" up -d --wait --wait-timeout 120 db
"${compose[@]}" run --rm --no-deps web python -m pip check
"${compose[@]}" run --rm --no-deps web python manage.py check --deploy --fail-level ERROR
"${compose[@]}" run --rm --no-deps web python manage.py makemigrations --check --dry-run
"${compose[@]}" run --rm --no-deps web python manage.py migrate --noinput
# Los tests de negocio usan HTTP de desarrollo, pero aplican las migraciones
# reales de PostgreSQL (no myapp.test_settings, que omite esas migraciones).
"${compose[@]}" run --rm --no-deps -e DJANGO_SETTINGS_MODULE=myapp.docker_settings \
  web python manage.py test --noinput
"${compose[@]}" run --rm --no-deps web python manage.py collectstatic --noinput
"${compose[@]}" up -d --wait --wait-timeout 120 web
"${compose[@]}" run --rm --no-deps proxy httpd -t
"${compose[@]}" up -d proxy proxy-bootstrap
"${compose[@]}" exec -T web python /opt/docker/smoke_test.py
