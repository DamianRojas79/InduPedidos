#!/usr/bin/env bash
# Uso: bash /ruta/releases/COMMIT/deploy/deploy.sh /ruta IMAGE@sha256:DIGEST
set -Eeuo pipefail
umask 077

deploy_root="${1:?Falta la carpeta de despliegue}"
image_ref="${2:?Falta la imagen por digest}"
release_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
[[ "$deploy_root" =~ ^/[a-zA-Z0-9_./-]+$ && "$deploy_root" != / ]]
[[ ! "$deploy_root" =~ (^|/)\.\.?(/|$) ]]
[[ "$image_ref" =~ ^ghcr\.io/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$ ]]
[[ "$release_dir" == "$deploy_root"/releases/* ]]
test -s "$deploy_root/.env.production" || {
  echo "Falta $deploy_root/.env.production. Ver docs/DEPLOYMENT.md." >&2
  exit 1
}
command -v flock >/dev/null
command -v curl >/dev/null
exec 9>"$deploy_root/.deploy.lock"
flock -w 600 9

trap 'echo "Despliegue incompleto. Revisar logs y backups; no se deshacen migraciones automáticamente." >&2' ERR
if [[ -e "$deploy_root/current" && ! -L "$deploy_root/current" ]]; then
  echo "current debe ser un enlace simbólico administrado por este despliegue" >&2
  exit 1
fi

printf 'IMAGE_REF=%s\n' "$image_ref" > "$release_dir/.image.env"
compose=(docker compose -p indupedidos-production
  --env-file "$deploy_root/.env.production" --env-file "$release_dir/.image.env"
  -f "$release_dir/compose.production.yml")
"${compose[@]}" config --quiet
"${compose[@]}" pull db web
"${compose[@]}" up -d --wait --wait-timeout 120 db
"${compose[@]}" run --rm --no-deps web python manage.py check --deploy --fail-level ERROR
# Las carpetas se preparan una vez en la VPS, con acceso de escritura para UID 1000.
"${compose[@]}" run --rm --no-deps web python -c 'import os; from pathlib import Path; paths = (Path("/app/media"), Path("/app/staticfiles")); assert all(p.is_dir() and os.access(p, os.W_OK | os.X_OK) for p in paths), "Preparar MEDIA_PATH y STATIC_PATH con permisos para UID 1000; ver docs/DEPLOYMENT.md"'

# Respaldo antes de migrar; si falla, el despliegue se detiene.
install -d -m 700 "$deploy_root/backups"
backup="$deploy_root/backups/$(date -u +%Y%m%dT%H%M%SZ)-$(basename "$release_dir").dump"
# Expandir estas variables dentro del contenedor, no en la shell de la VPS.
# shellcheck disable=SC2016
"${compose[@]}" exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$backup.partial"
mv -- "$backup.partial" "$backup"

"${compose[@]}" run --rm --no-deps web python manage.py migrate --noinput
"${compose[@]}" run --rm --no-deps web python manage.py collectstatic --noinput
"${compose[@]}" up -d --no-deps --wait --wait-timeout 120 web

domain="$("${compose[@]}" exec -T web python -c 'import os; print(os.environ["DJANGO_ALLOWED_HOSTS"])')"
[[ "$domain" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]]
# Apache y sus certificados los administra el host. Este despliegue solo
# actualiza Django; confirma que el VirtualHost instalado siga respondiendo.
for endpoint in healthz/ login/ static/admin/css/base.css; do
  curl --fail --silent --show-error --retry 12 --retry-all-errors --retry-delay 5 \
    --connect-timeout 5 --max-time 15 "https://$domain/$endpoint" > /dev/null
done

if [[ -L "$deploy_root/current" ]]; then
  readlink "$deploy_root/current" > "$deploy_root/previous-release"
fi
ln -sfn -- "$release_dir" "$deploy_root/current"
echo "Desplegado y verificado: $image_ref"
