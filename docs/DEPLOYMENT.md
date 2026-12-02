# InduPedidos: Docker local y CI/CD a una VPS

El desarrollo usa Django con recarga automática y PostgreSQL en Docker. GitHub
Actions construye la imagen, prueba migraciones y funcionalidades en PostgreSQL
vacío y publica la misma imagen en GHCR. La VPS descarga esa imagen por su digest
inmutable y ejecuta **solo Django con Gunicorn y PostgreSQL en contenedores**.
Apache y Certbot se instalan directamente en la VPS. Apache atiende los puertos
80/443 y envía las solicitudes a `127.0.0.1:8000`, publicado por el contenedor web.
Los estáticos y archivos subidos se comparten mediante carpetas del host.

Los settings originales y el entorno virtual siguen disponibles. El código de
negocio no se reescribió. Se fijaron las versiones de las dependencias existentes
y se agregó Gunicorn a las dependencias de la imagen.

## Archivos y respaldo temporal

| Archivo | Uso |
| --- | --- |
| `Dockerfile`, `.dockerignore` | Construcción de la imagen sin `.env`, base local, imágenes subidas ni entorno virtual. |
| `docker-compose.yml` | Desarrollo; conserva el nombre del contenedor PostgreSQL y `POSTGRES_DATA_PATH`. |
| `compose.production.yml` | VPS: web en loopback, PostgreSQL sin puertos publicados y archivos en carpetas del host. |
| `compose.ci.yml`, `deploy/test-image.sh` | Pruebas con PostgreSQL efímero, independientes del `.env` local. |
| `myapp/myapp/docker_settings.py` | Desarrollo en contenedores. |
| `myapp/myapp/production_settings.py` | Secretos externos, HTTPS, cookies seguras y `DEBUG=False`. |
| `deploy/apache/indupedidos.conf` | VirtualHost HTTPS para Apache instalado en la VPS. |
| `deploy/apache/indupedidos-http.conf` | VirtualHost HTTP temporal para obtener el primer certificado. |
| `deploy/apache/reload-after-renewal.sh` | Hook de Certbot del host para recargar Apache después de renovar. |
| `deploy/deploy.sh` | Backup de PostgreSQL, migraciones, actualización y comprobación de HTTPS. |
| `.github/workflows/deploy.yml` | CI para pull requests y CI/CD para `main`. |

La configuración previa quedó en `.backups/pre-docker-web-20261202T142138Z/`:
Compose, workflow anterior, documentación, requirements y gitignore. Esa carpeta
está excluida de Git y del contexto Docker. También se guardaron `postgres.dump`
(respaldo lógico de la base local) y `media.tar.gz` (archivos subidos), antes de
activar la web. Son copias de ese momento, no backups automáticos posteriores.
El `.env` original y el entorno virtual se conservaron en su ubicación.

La configuración anterior con Caddy también quedó respaldada en
`.backups/pre-apache-20261202T150708Z/`. La variante con Apache y Certbot en
contenedores quedó en `.backups/pre-apache-host-20261202T151704Z/`. La variante
actual usa Apache del host; el Compose de desarrollo mantiene el mismo uso.

## Desarrollo local

Ejecutar desde la raíz del repositorio con Docker Engine y Compose v2.20 o
posterior. Conservar el `.env` existente. Solo en una instalación nueva, copiar
`.env.example` a `.env` y cambiar las contraseñas.

```bash
docker compose config --quiet
docker compose build web
docker compose up -d db
docker compose run --rm web python manage.py migrate --noinput
docker compose up -d web pgadmin
```

Abrir <http://localhost:8000> y pgAdmin en <http://localhost:8080>. PostgreSQL
queda accesible en `127.0.0.1:5432` para seguir usando herramientas locales.
Si otro `runserver` ocupa el puerto 8000, detenerlo o agregar `WEB_PORT=8001` a
`.env`. En pgAdmin, la dirección del servidor dentro de Docker sigue siendo `db`.

El contenedor monta `./myapp` en `/app`. Al guardar código Python, `runserver` lo
recarga; los archivos siguen perteneciendo al usuario local. Para UID/GID distintos
de 1000, configurar `LOCAL_UID` y `LOCAL_GID` según `id -u` e `id -g`.

```bash
# Logs y comandos habituales
docker compose logs -f web
docker compose exec web python manage.py createsuperuser
docker compose exec web python manage.py makemigrations
docker compose exec web python manage.py migrate

# Después de cambiar requirements o Dockerfile
docker compose up -d --build web

# Detener sin borrar datos
docker compose stop
```

Las migraciones locales son explícitas; reiniciar web no modifica el esquema.
Versionar los archivos de migraciones junto con los modelos. No ejecutar dos
instancias de desarrollo que apliquen migraciones simultáneamente sobre la misma
base. El entorno virtual `env/` queda disponible, pero ya no es necesario activarlo
para trabajar con estos comandos.

Para reproducir el CI sin tocar la base local:

```bash
docker build -t indupedidos:ci .
bash deploy/test-image.sh
```

El script elimina únicamente sus recursos efímeros al finalizar. Ejecuta
`pip check`, comprobaciones de Django, detección de migraciones pendientes,
`migrate` desde cero, todos los tests, `collectstatic`, arranque real con Gunicorn,
comprobaciones de login/cookies/hosts, rutas de estáticos/media a través del proxy
y validación de Apache. CI genera un certificado efímero con OpenSSL y comprueba
HTTPS verificando ese certificado, login detrás del proxy, redirección HTTP,
sobrescritura de encabezados y el desafío ACME. No solicita certificados públicos.
Para ejecutar estas pruebas localmente hace falta el comando `openssl`.
Apache en contenedor se usa **solo en CI** para cargar los mismos VirtualHosts del
host y reproducir el acceso a Gunicorn por loopback, sin instalar Apache en tu PC.
CD comprueba el HTTPS del dominio real. La advertencia existente
de CKEditor 4 permanece visible; su sustitución es una tarea separada.

## Preparar la VPS una vez

El workflow actual construye para Linux **amd64/x86_64**. Verificar `uname -m` en
la VPS; para una VPS ARM hay que adaptar el runner/build y probar esa plataforma
antes de activar el despliegue.

1. Instalar Docker Engine y el plugin Compose siguiendo la
   [guía oficial para Ubuntu](https://docs.docker.com/engine/install/ubuntu/)
   o la correspondiente al sistema operativo real. Usar Docker Engine 28 o posterior
   para la publicación restringida a loopback. También hacen falta Bash, OpenSSH,
   `tar`, `curl` y `flock` (paquete `util-linux`).
2. Preparar un usuario dedicado, por ejemplo `deploy`, que pueda ejecutar Docker
   sin contraseña interactiva. Pertenecer al grupo Docker da control administrativo
   del host; usar una cuenta de despliegue protegida.
3. Crear `/opt/indupedidos`, propiedad de ese usuario. Será `VPS_PATH`.
4. Apuntar el registro DNS A del dominio a la VPS. Si existe un AAAA, también debe
   apuntar a una IPv6 funcional de esa VPS. Permitir 80/TCP, 443/TCP y el puerto SSH.
   Apache del host administra 80/443 y puede mantener otros sitios mediante
   VirtualHosts. Docker no ocupa esos puertos. No abrir 8000 ni PostgreSQL al
   exterior; el puerto de Gunicorn está publicado únicamente en `127.0.0.1`.
5. Crear `/opt/indupedidos/.env.production` con los campos de
   `deploy/.env.production.example` y permisos `600`.

Ejemplo de estructura (reemplazar los valores):

```dotenv
SITE_DOMAIN=pedidos.tudominio.com
POSTGRES_DB=indupedidos
POSTGRES_USER=indupedidos
POSTGRES_PASSWORD=UNA_CONTRASENA_ALEATORIA_DISTINTA_DE_LA_LOCAL
DJANGO_SECRET_KEY=UNA_CLAVE_ALEATORIA_DE_AL_MENOS_50_CARACTERES
WEB_CONCURRENCY=2
WEB_PORT=8000
MEDIA_PATH=/srv/indupedidos/media
STATIC_PATH=/srv/indupedidos/static
```

`SITE_DOMAIN` es un único dominio público, sin `https://`, puerto ni ruta.
`WEB_PORT` debe coincidir con el destino configurado en Apache. `MEDIA_PATH` y
`STATIC_PATH` deben ser rutas absolutas y coincidir con los Alias del VirtualHost.
`ACME_EMAIL` ya no se usa en Compose: el email se indica a Certbot en el host.
La clave debe
ser aleatoria, no el texto del ejemplo. Generar secretos en una terminal segura:

```bash
python3 -c 'import secrets; print(secrets.token_urlsafe(64))'
```

No subir ese archivo a GitHub. Las variables se leen con Compose; el script no
hace `source` de archivos de configuración. Si un valor contiene `$`, encerrarlo
entre comillas simples en el archivo para evitar interpolación de Compose.
No cambiar `POSTGRES_USER`, `POSTGRES_DB` o `POSTGRES_PASSWORD` después de iniciar
la base esperando que Docker cambie los usuarios existentes: esos valores
inicializan un volumen nuevo; una rotación posterior requiere actualizar PostgreSQL.

## Carpetas compartidas con Apache

Antes del primer despliegue, crear las carpetas de datos. El usuario de la imagen
Django tiene UID/GID 1000; Apache necesita permiso de lectura y recorrido:

```bash
sudo install -d -m 755 /srv/indupedidos
sudo install -d -o 1000 -g 1000 -m 755 /srv/indupedidos/media /srv/indupedidos/static
```

Compose no crea estas carpetas automáticamente para evitar que queden con dueño
root y Django no pueda escribir. Los archivos subidos se crean con permisos 644
y sus directorios con 755. No poner secretos dentro de estas carpetas públicas.
No necesitan estar dentro de `/opt/indupedidos`, donde el directorio de despliegue
puede tener permisos más restrictivos. Si se cambian las rutas, ajustar también
los Alias y bloques Directory de Apache.

## Apache y HTTPS en el host

Estos comandos suponen Ubuntu/Debian. Instalar Apache y Certbot en la VPS:

```bash
sudo apt-get update
sudo apt-get install apache2 certbot
sudo a2enmod proxy proxy_http headers ssl rewrite
sudo install -d -m 755 /var/www/letsencrypt
```

Copiar los archivos de `deploy/apache/` a una carpeta temporal de la VPS. Los
comandos siguientes se ejecutan desde la carpeta que contiene `deploy/apache/`.
No es necesario clonar ni instalar todo Django en el servidor.

Si todavía no existe un certificado para el dominio, instalar el VirtualHost de
bootstrap, editar `INDUPEDIDOS_DOMAIN` y activarlo:

```bash
sudo install -m 644 deploy/apache/indupedidos-http.conf /etc/apache2/sites-available/indupedidos-http.conf
sudoedit /etc/apache2/sites-available/indupedidos-http.conf
sudo a2ensite indupedidos-http
sudo apache2ctl configtest
sudo systemctl reload apache2
sudo certbot certonly --webroot -w /var/www/letsencrypt \
  --cert-name pedidos.tudominio.com -d pedidos.tudominio.com \
  --email administrador@tudominio.com --agree-tos
```

Reemplazar dominio y email. El DNS debe apuntar a la VPS y el puerto 80 debe estar
accesible. Si ya existe un certificado válido, omitir el bootstrap y usar sus rutas
en el VirtualHost HTTPS. No deshabilitar otros sitios del servidor.

Instalar la configuración definitiva y editar dominio, rutas y puerto:

```bash
sudo install -m 644 deploy/apache/indupedidos.conf /etc/apache2/sites-available/indupedidos.conf
sudoedit /etc/apache2/sites-available/indupedidos.conf
# Solo si se había habilitado el sitio de bootstrap:
sudo a2dissite indupedidos-http
sudo a2ensite indupedidos
sudo apache2ctl configtest
sudo systemctl reload apache2
```

Valores por defecto a ajustar en ese archivo:

| Define | Valor esperado |
| --- | --- |
| `INDUPEDIDOS_DOMAIN` | El mismo dominio de `SITE_DOMAIN`. |
| `INDUPEDIDOS_BACKEND` | `http://127.0.0.1:8000`, o el puerto elegido en `WEB_PORT`. |
| `INDUPEDIDOS_FILES` | `/srv/indupedidos`, con subcarpetas `static` y `media`. |

Si las carpetas no comparten ese padre, editar cada Alias y Directory explícitamente.
Antes de iniciar Django, la ruta dinámica puede devolver 503; la emisión del
certificado y las rutas estáticas no dependen de que Django esté funcionando.

Para renovar certificados, instalar el hook con dueño root y activar el timer del
paquete Certbot:

```bash
sudo install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
sudo install -o root -g root -m 755 deploy/apache/reload-after-renewal.sh \
  /etc/letsencrypt/renewal-hooks/deploy/indupedidos-apache
sudo systemctl enable --now certbot.timer
sudo certbot renew --cert-name pedidos.tudominio.com --dry-run --run-deploy-hooks
```

El hook comprueba la configuración y recarga Apache después de una renovación
exitosa. El puerto 80 y la ruta `/.well-known/acme-challenge/` deben seguir
accesibles. Si Certbot ya estaba administrado de otra manera, conservar un único
mecanismo de renovación y agregar la recarga de Apache allí.

El CI/CD **no modifica `/etc/apache2`, no emite certificados y no reinicia Apache**.
Actualiza Django detrás del mismo puerto y prepara los archivos compartidos.
Instalar o cambiar el VirtualHost es una tarea administrativa inicial del host.

## Si ya se desplegó la variante anterior con proxy en Docker

Planificar una ventana de mantenimiento. Respaldar PostgreSQL y media antes de
cambiar la configuración; detener los contenedores `proxy` y `proxy-bootstrap`
anteriores para liberar 80/443, y detener las escrituras de web antes de copiar
los archivos. Usar el Compose de ese release anterior para administrar esos servicios.

La base conserva el mismo volumen `indupedidos-production_postgres_data`. Los
archivos de media pasan del volumen `indupedidos-production_media` a `MEDIA_PATH`:
**hay que copiarlos antes de activar el nuevo Compose** si ese volumen tenía datos.
No se copian automáticamente. Los estáticos se regeneran con `collectstatic`.
Conservar los volúmenes anteriores hasta verificar la copia; no ejecutar `down -v`.

Los certificados anteriores también estaban dentro de un volumen. Importarlos al
Certbot del host con su configuración completa o emitir certificados administrados
por el host antes de activar el VirtualHost HTTPS. Retirar la tarea cron anterior
que llamaba a `current/deploy/renew-certificates.sh`; ahora se usa Certbot del host.
No se borran automáticamente contenedores ni volúmenes de la variante anterior.

## Registro de imágenes y SSH

La imagen se publica en `ghcr.io/damianrojas79/indupedidos:COMMIT`. El workflow
usa `GITHUB_TOKEN` con `packages: write` y etiqueta la imagen con el repositorio de
origen. Habilitar GitHub Actions y la publicación de paquetes en la organización
si hay políticas que la restringen. Si el paquete ya existe, conceder a este
repositorio acceso de escritura en la configuración de ese paquete.

La VPS necesita acceso de lectura al paquete. Si es privado, iniciar sesión **con
el mismo usuario que ejecutará Docker** usando un token clásico de GitHub con
`read:packages` y acceso al paquete (autorizar SSO si corresponde):

```bash
docker login ghcr.io -u TU_USUARIO_GITHUB
```

Introducir el token cuando Docker solicite la contraseña; no incluirlo en comandos
versionados. Si el paquete es público, no hace falta esa sesión. La primera
publicación puede completarse con CD desactivado para preparar este acceso.

Crear una clave SSH exclusiva para Actions, fuera del repositorio:

```bash
ssh-keygen -t ed25519 -C github-actions-indupedidos -f ~/.ssh/indupedidos_deploy -N ''
```

Agregar su clave pública a `~deploy/.ssh/authorized_keys` en la VPS sin reemplazar
otras claves. Mantener `.ssh` con permisos `700` y `authorized_keys` con `600`.
La clave privada se guarda en el secret `VPS_SSH_KEY`, nunca en el repositorio.

Obtener la clave de host mediante la consola confiable de la VPS o una sesión
SSH ya verificada, por ejemplo `/etc/ssh/ssh_host_ed25519_key.pub`. Configurar
`VPS_KNOWN_HOSTS` con una línea de este formato:

```text
TU_HOST ssh-ed25519 CLAVE_PUBLICA_REAL_DEL_SERVIDOR
```

Para otro puerto, usar `[TU_HOST]:2222` como primer campo. El host debe coincidir
con `VPS_HOST`. No aceptar una identidad SSH nueva sin verificarla.

## Configurar GitHub y activar CD

En **Settings → Secrets and variables → Actions**, configurar:

| Tipo | Nombre | Valor |
| --- | --- | --- |
| Secret | `VPS_HOST` | Dominio o IP de SSH, sin prefijo ni puerto. |
| Secret | `VPS_USER` | Usuario de despliegue. |
| Secret | `VPS_PATH` | Ruta absoluta, por ejemplo `/opt/indupedidos`, sin espacios ni barra final. |
| Secret | `VPS_SSH_KEY` | Clave privada SSH completa. |
| Secret | `VPS_KNOWN_HOSTS` | Identidad verificada del servidor. |
| Variable | `VPS_PORT` | Opcional, `22` por defecto. |
| Variable | `DEPLOY_ENABLED` | `true` cuando la VPS ya esté preparada. |

`DEPLOY_ENABLED` debe ser una variable del repositorio, porque se evalúa antes de
entrar al environment `production`. Los secrets pueden estar en el repositorio o
en ese environment. Si `production` exige aprobación, GitHub esperará esa aprobación
antes del despliegue. El antiguo `VPS_DEPLOY_COMMAND` ya no se utiliza.

Revisar y subir los archivos de infraestructura y settings nuevos junto con el
workflow a `main`. El backup temporal, `.env`, `env/`, datos e imágenes locales
están excluidos. Los archivos sin commit no viajan a GitHub.

- Un pull request ejecuta las pruebas; no publica ni despliega.
- Un push a `main` prueba y publica la imagen.
- Si `DEPLOY_ENABLED=true`, despliega tras la publicación.
- También se puede ejecutar **Actions → Docker CI y despliegue a VPS → Run workflow**
  seleccionando `main`.

La VPS recibe solo la configuración y el script de esa versión; el código y Python
llegan dentro de la imagen. Cada intento se guarda en `releases/COMMIT-RUN-ATTEMPT/`.
El despliegue usa el digest `sha256`, no una etiqueta mutable como `latest`.

## Primera ejecución y datos persistentes

La primera ejecución crea el volumen `indupedidos-production_postgres_data`,
usa las carpetas del host ya preparadas, construye las tablas mediante migraciones y no importa
productos, pedidos, usuarios ni imágenes de tu computadora. Django sí crea sus
registros internos de permisos y tipos de contenido.

Cada despliegue descarga las imágenes de web y PostgreSQL, espera a la base,
comprueba los settings y permisos de las carpetas, guarda un dump antes de migrar,
aplica migraciones, prepara estáticos y actualiza web. Finalmente comprueba por
HTTPS `/healthz/`, `/login/` y un CSS del administrador a través de Apache del host.
El enlace `current` se actualiza solo después de esas comprobaciones.

Después del primer despliegue exitoso, desde `/opt/indupedidos`:

```bash
docker compose --env-file .env.production --env-file current/.image.env \
  -f current/compose.production.yml exec web python manage.py createsuperuser

# Estado y logs
docker compose --env-file .env.production --env-file current/.image.env \
  -f current/compose.production.yml ps
docker compose --env-file .env.production --env-file current/.image.env \
  -f current/compose.production.yml logs --tail 100 web
```

El volumen conserva PostgreSQL y las carpetas del host conservan media/estáticos
cuando se reemplazan los contenedores. Los certificados viven en `/etc/letsencrypt`. No ejecutar `down -v` en producción. Los dumps se
guardan en `backups/` con permisos restringidos; copiarlos fuera de la VPS y definir
retención. Esos dumps no incluyen imágenes: respaldar también `MEDIA_PATH` y la configuración de Apache/Certbot del host.
Los volúmenes y los backups en el mismo disco no protegen contra pérdida de la VPS.

## Fallos y recuperación

El despliegue se serializa en Actions y con un bloqueo en la VPS. Puede haber una
breve interrupción al reemplazar web. Las migraciones deben ser compatibles con
la versión que todavía está sirviendo tráfico; planificar mantenimiento para
cambios de esquema incompatibles.

Si falla CI, la VPS no recibe cambios. Si falla CD, revisar el release indicado
en el log: `current` puede seguir apuntando a la versión anterior aunque algunos
servicios o migraciones ya se hayan actualizado. Usar la ruta del release fallido
con sus propios `compose.production.yml` y `.image.env` para ver esos logs.

`previous-release` registra la ruta de la última versión reemplazada con éxito.
Para volver a una imagen anterior, verificar primero que sea compatible con el
esquema actual y ejecutar el script de ese release con el digest guardado en su
`.image.env`. Esto vuelve a preparar sus estáticos y conserva los datos actuales;
**no revierte migraciones**. Si hay incompatibilidad de esquema, detener las
escrituras y preparar una restauración probada de base e imagen compatibles.
No hay rollback automático de datos.

Para volver temporalmente al Compose local anterior:

```bash
docker compose stop web
docker compose rm -f web
cp .backups/pre-docker-web-20261202T142138Z/docker-compose.yml docker-compose.yml
docker compose up -d
```

Restaurar el archivo en la raíz original, no ejecutar Compose dentro del backup:
las rutas relativas y el nombre del proyecto deben conservarse. El entorno virtual,
`.env`, ruta PostgreSQL y archivos de media siguen disponibles. Restaurar Compose
no deshace migraciones aplicadas después.

Referencias: [Compose en producción](https://docs.docker.com/compose/how-tos/production/),
[publicar imágenes desde Actions](https://docs.github.com/en/actions/tutorials/publish-packages/publish-docker-images)
[Apache como proxy](https://httpd.apache.org/docs/2.4/mod/mod_proxy.html),
[Certbot y renovaciones](https://eff-certbot.readthedocs.io/en/stable/using.html)
y [configuración de producción de Django](https://docs.djangoproject.com/en/6.0/howto/deployment/checklist/).
