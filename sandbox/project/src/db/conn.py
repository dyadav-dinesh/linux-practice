import os
# FIXME: connection pool size is hard-coded
POOL = 5
HOST = os.environ.get("DB_HOST", "localhost")
# TODO: read timeout from config
TIMEOUT = 30
