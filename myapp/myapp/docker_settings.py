"""Desarrollo en Docker; los settings del entorno virtual siguen disponibles."""
import os

from .settings import *  # noqa: F403

ALLOWED_HOSTS = [
    host.strip()
    for host in os.environ.get("DJANGO_ALLOWED_HOSTS", "localhost,127.0.0.1,[::1]").split(",")
    if host.strip()
]
ROOT_URLCONF = "myapp.docker_urls"
STATIC_ROOT = BASE_DIR / "staticfiles"  # noqa: F405
