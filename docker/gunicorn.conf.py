import os

bind = "0.0.0.0:8000"
workers = int(os.environ.get("WEB_CONCURRENCY", "2"))
timeout = 60
accesslog = "-"
errorlog = "-"
# web no publica puertos en producción; recibe tráfico del proxy interno.
forwarded_allow_ips = "*"
