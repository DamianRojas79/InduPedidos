"""Comprueba la imagen con Gunicorn y settings de producción en CI."""
import json
from pathlib import Path
import ssl
import time
import urllib.error
import urllib.request


def get(path, **headers):
    request = urllib.request.Request(
        f"http://127.0.0.1:8000{path}", headers={"Host": "localhost", **headers}
    )
    return urllib.request.urlopen(request, timeout=10)


with get("/healthz/") as response:
    assert response.status == 200
    assert json.load(response) == {"status": "ok"}

with get("/login/", **{"X-Forwarded-Proto": "https"}) as response:
    assert response.status == 200
    assert b"csrfmiddlewaretoken" in response.read()
    assert "Secure" in response.headers.get("Set-Cookie", "")

try:
    request = urllib.request.Request(
        "http://127.0.0.1:8000/healthz/", headers={"Host": "untrusted.example"}
    )
    urllib.request.urlopen(request, timeout=10)
except urllib.error.HTTPError as error:
    assert error.code == 400
else:
    raise AssertionError("Django aceptó un Host ajeno a ALLOWED_HOSTS")

assert Path("/app/staticfiles/admin/css/base.css").is_file()
assert not Path("/app/.env").exists()

# Probar Apache por HTTPS con confianza explícita en el certificado efímero.
tls_context = ssl.create_default_context(cafile="/ci/fullchain.pem")
media = Path("/app/media/ci-smoke.txt")
media.write_text("indupedidos-media-ok")
try:
    for attempt in range(30):
        try:
            request = urllib.request.Request("https://localhost/healthz/", headers={"Host": "localhost"})
            with urllib.request.urlopen(request, timeout=2, context=tls_context) as response:
                assert response.status == 200
            break
        except (urllib.error.URLError, TimeoutError):
            if attempt == 29:
                raise
            time.sleep(1)
    for path, expected in (
        ("/static/admin/css/base.css", b"body"),
        ("/media/ci-smoke.txt", b"indupedidos-media-ok"),
        ("/login/", b"csrfmiddlewaretoken"),
    ):
        request = urllib.request.Request(
            f"https://localhost{path}",
            # Apache debe reemplazar incluso un encabezado contradictorio del cliente.
            headers={"Host": "localhost", "X-Forwarded-Proto": "http"},
        )
        with urllib.request.urlopen(request, timeout=5, context=tls_context) as response:
            assert response.status == 200
            assert expected in response.read()

    # El desafío ACME funciona antes de tener certificados y durante renovaciones.
    for host in ("localhost", "proxy-bootstrap"):
        request = urllib.request.Request(
            f"http://{host}/.well-known/acme-challenge/ci-token", headers={"Host": "localhost"}
        )
        with urllib.request.urlopen(request, timeout=5) as response:
            assert response.read() == b"acme-ci-ok"

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, request, fp, code, msg, headers, newurl):
            return None

    try:
        request = urllib.request.Request("http://localhost/login/", headers={"Host": "localhost"})
        urllib.request.build_opener(NoRedirect).open(request, timeout=5)
    except urllib.error.HTTPError as error:
        assert error.code == 301
        assert error.headers["Location"] == "https://localhost/login/"
    else:
        raise AssertionError("Apache no redirigió HTTP a HTTPS")
finally:
    media.unlink(missing_ok=True)

print("OK: Gunicorn, PostgreSQL, Apache HTTPS, login, cookies, estáticos/media y desafío ACME")
