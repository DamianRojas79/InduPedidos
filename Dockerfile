FROM python:3.12-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    DJANGO_SETTINGS_MODULE=myapp.production_settings

WORKDIR /app
COPY requirements.txt requirements-docker.txt /tmp/requirements/
RUN pip install -r /tmp/requirements/requirements-docker.txt && pip check \
    && groupadd --gid 1000 app \
    && useradd --uid 1000 --gid app --create-home app

COPY --chown=app:app myapp/ /app/
COPY docker/ /opt/docker/
RUN mkdir -p /app/media /app/staticfiles \
    && chown app:app /app/media /app/staticfiles

USER app
EXPOSE 8000
HEALTHCHECK --interval=10s --timeout=5s --start-period=20s --retries=6 \
    CMD ["python", "/opt/docker/healthcheck.py"]
CMD ["gunicorn", "--config", "/opt/docker/gunicorn.conf.py", "myapp.wsgi:application"]
