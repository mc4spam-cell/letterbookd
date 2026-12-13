#!/bin/sh
# Gate before every push: lint, tests, deploy checks, and a DEBUG=0 container
# hit with Cloudflare-style headers. SKIP_SMOKE=1 skips the Docker part.
set -eu
cd "$(dirname "$0")/.."

HOST=letterbookd.lab4mc.com
IMAGE=letterbookd-preflight
PORT=18001
LOGIN=/comptes/login/
USER_FIELD=login
PAGES="/ $LOGIN /comptes/signup/"
PROD_ENV="-e DJANGO_DEBUG=0 -e DJANGO_SECRET_KEY=preflight-$(openssl rand -hex 32)
  -e DJANGO_ALLOWED_HOSTS=$HOST,localhost -e DJANGO_CSRF_TRUSTED_ORIGINS=https://$HOST
  -e DATABASE_URL=sqlite:////tmp/preflight.sqlite3"

PY=.venv/bin/python
if [ ! -x "$PY" ]; then
  /usr/local/bin/python3 -m venv .venv
  "$PY" -m pip install -q -r requirements-dev.txt
fi
step() { printf '\n== %s\n' "$1"; }

step "ruff"
"$PY" -m ruff check .

step "tests"
DJANGO_DEBUG=1 DJANGO_SECRET_KEY=test "$PY" -m pytest -q

step "manage.py check --deploy (DEBUG=0)"
DJANGO_DEBUG=0 DJANGO_SECRET_KEY="preflight-$(openssl rand -hex 32)" DJANGO_ALLOWED_HOSTS=$HOST \
  "$PY" manage.py check --deploy --fail-level ERROR

step "migrations: none missing"
DJANGO_DEBUG=1 DJANGO_SECRET_KEY=test "$PY" manage.py makemigrations --check --dry-run

[ "${SKIP_SMOKE:-0}" = 1 ] && { echo "\nSKIP_SMOKE=1: Docker smoke skipped"; exit 0; }

step "docker build"
docker build -q -t $IMAGE . >/dev/null

step "guard: DEBUG=0 without SECRET_KEY must refuse to start"
if docker run --rm -e DJANGO_DEBUG=0 $IMAGE python manage.py check >/dev/null 2>&1; then
  echo "FAIL: app started in prod mode without DJANGO_SECRET_KEY"; exit 1
fi
echo "ok, refused"

step "smoke: DEBUG=0 container behind proxy headers"
docker rm -f $IMAGE >/dev/null 2>&1 || true
# shellcheck disable=SC2086
docker run -d --name $IMAGE -p 127.0.0.1:$PORT:8000 $PROD_ENV $IMAGE >/dev/null
trap 'docker rm -f $IMAGE >/dev/null 2>&1' EXIT
for _ in $(seq 60); do
  curl -s -o /dev/null -H "Host: $HOST" http://127.0.0.1:$PORT/ && break
  docker ps -q -f name=$IMAGE | grep -q . || { docker logs $IMAGE; echo "FAIL: container exited"; exit 1; }
  sleep 1
done
# shellcheck disable=SC2086
python3 scripts/smoke.py http://127.0.0.1:$PORT $HOST $LOGIN $USER_FIELD $PAGES \
  || { docker logs --tail 40 $IMAGE; exit 1; }
printf '\nPREFLIGHT GREEN\n'
