#!/bin/sh
# Instalar como root en /etc/letsencrypt/renewal-hooks/deploy/indupedidos-apache
# para recargar Apache únicamente después de una renovación exitosa.
set -eu
/usr/sbin/apache2ctl configtest
/usr/bin/systemctl reload apache2
