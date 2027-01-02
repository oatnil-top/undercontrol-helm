#!/usr/bin/env bash
# Installs the working-tree chart for real and fails unless it works. Release
# Charts runs this before a version is published: helm reports "deployed" even
# when no pod ever starts (0.65.2 did), so rendering and linting prove nothing.
#
# Usage: scripts/install-test.sh --context <kube context> --namespace <ns> [--port 3000] [--timeout 5m]
# The namespace must not exist or must hold no release named "undercontrol";
# everything happens inside it and it is left behind for inspection.
#
#   1. upgrade: last published chart -> this chart (--reuse-values), data kept
#   2. fresh install of this chart with the values of udctl.com/self-hosting
# After each: pods ready, version, health, admin login, Pro license, the link
# "ud login" opens, and plugin files reaching the backend.
#
# The trial license is read from the source of that page, so an expired trial
# there fails here too: the command on the page would not work either.
set -euo pipefail

CTX= NS= PORT=3000 TIMEOUT=5m
while [ $# -gt 0 ]; do
  case $1 in
    --context) CTX=$2 ;; --namespace) NS=$2 ;; --port) PORT=$2 ;; --timeout) TIMEOUT=$2 ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac; shift 2
done
[ -n "$CTX" ] && [ -n "$NS" ] || { echo "--context and --namespace are required" >&2; exit 2; }

CHART=$(cd "$(dirname "$0")/.." && pwd)/charts/undercontrol
INDEX=https://oatnil-top.github.io/undercontrol-helm
PAGE=https://raw.githubusercontent.com/oatnil-top/udctl/main/src/pages/self-hosting.tsx
WANT=$(sed -n 's/^appVersion: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$CHART/Chart.yaml")
URL=http://localhost:$PORT
TMP=$(mktemp -d); PF=
k() { kubectl --context "$CTX" -n "$NS" "$@"; }
h() { helm --kube-context "$CTX" -n "$NS" "$@"; }

exec 3>&1
finish() {
  rc=$?
  exec 1>&3 # a command that failed with its output redirected leaves stdout on that file
  [ -z "$PF" ] || kill "$PF" 2>/dev/null || true
  if [ $rc -ne 0 ]; then
    echo "=== INSTALL TEST FAILED for $WANT ==="
    k get pods -o wide || true
    k get events --sort-by=.lastTimestamp | tail -20 || true
    k logs deploy/undercontrol-backend --tail=60 || true
    k logs deploy/undercontrol-backend --previous --tail=60 2>/dev/null || true
  fi
  rm -rf "$TMP"
  exit $rc
}
trap finish EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
json() { python3 -c 'import sys,json; d=json.load(sys.stdin); d=d.get("data",d) if isinstance(d,dict) else d; print(eval(sys.argv[1]))' "$1"; }

curl -fsSL "$PAGE" > "$TMP/page"
python3 - "$TMP" "$URL" <<'PY'
import re, sys, json
tmp, url = sys.argv[1:]
page = open(tmp + "/page").read()
def const(name):
    m = re.search(r"const %s\b[^=]*=\s*(['\"`])(.*?)\1" % name, page, re.S)
    if not m: sys.exit("FAIL: %s not found in the self-hosting page source" % name)
    return m.group(2)
json.dump({"backend": {
    "jwt": {"secret": "install-test"}, "hostDomain": url,
    "admin": {"email": "admin@example.com", "password": "changeme"},
    "licenseToken": const("LICENSE_TOKEN"), "licenseHostSecret": const("LICENSE_SECRET"),
}}, open(tmp + "/values.json", "w"))
json.dump({"username": "admin@example.com", "password": "changeme"}, open(tmp + "/login.json", "w"))
json.dump({"title": "install-test"}, open(tmp + "/card.json", "w"))
PY

connect() {
  [ -z "$PF" ] || { kill "$PF" 2>/dev/null || true; wait "$PF" 2>/dev/null || true; }
  kubectl --context "$CTX" -n "$NS" port-forward svc/undercontrol-frontend "$PORT:80" > "$TMP/pf" 2>&1 & PF=$!
  for _ in $(seq 30); do curl -fs -o /dev/null "$URL/" && break; sleep 1; done
  kill -0 "$PF" 2>/dev/null || fail "port-forward: $(cat "$TMP/pf")"
  # Retried: a chart from before the probes existed is "ready" before it listens.
  TOKEN=$(curl -fsS --retry 30 --retry-delay 2 --retry-all-errors -H 'content-type: application/json' -d @"$TMP/login.json" "$URL/api/v1/auth/v2/login" | json 'd.get("accessToken") or d["access_token"]') || fail "admin login"
}

check() {
  k rollout status deploy/undercontrol-backend --timeout=60s
  k rollout status deploy/undercontrol-frontend --timeout=60s
  connect
  v=$(curl -fsS "$URL/api/v1/version" | json 'd["version"]'); [ "$v" = "$WANT" ] || fail "server version $v, want $WANT"
  s=$(curl -fsS "$URL/api/v1/health" | json 'd["status"]'); [ "$s" = healthy ] || fail "health: $s"
  t=$(curl -fsS "$URL/api/v1/auth/tier-info" | json 'd["tier"]'); [ "$t" = pro ] || fail "tier $t, want pro (trial license on the page expired?)"
  l=$(curl -fsS -X POST -H 'content-type: application/json' -d '{}' "$URL/api/v1/auth/cli-login/start" | json 'd["verification_url"]')
  case $l in "$URL/"*) ;; *) fail "ud login would open $l, want $URL/..." ;; esac
  # Unknown package: the backend answers 404; nginx without the route answers 200
  # with the web app. Must be a .html path: a .js one is 404 from nginx as well.
  p=$(curl -sS -o /dev/null -w '%{http_code}' "$URL/plugin-assets/0000/index.html"); [ "$p" = 404 ] || fail "plugin files do not reach the backend (got $p)"
  echo "OK: version $v, $s, login, tier $t, ud login link, plugin files"
}

echo "=== 1. upgrade from the last published chart"
h install undercontrol undercontrol --repo "$INDEX" --create-namespace -f "$TMP/values.json" --wait --timeout "$TIMEOUT" > "$TMP/out"
echo "installed published $(h list -o json | json 'd[0]["chart"]')"
k rollout status deploy/undercontrol-backend --timeout=180s
connect
curl -fsS -o /dev/null -H "authorization: Bearer $TOKEN" -H 'content-type: application/json' -d @"$TMP/card.json" "$URL/api/v1/todolist"
h upgrade undercontrol "$CHART" --reuse-values --wait --timeout "$TIMEOUT" > "$TMP/out"
check
curl -fsS -H "authorization: Bearer $TOKEN" "$URL/api/v1/todolist?limit=50" | grep -q '"title":"install-test"' || fail "the card created before the upgrade is gone"
echo "OK: data kept"

echo "=== 2. fresh install"
h uninstall undercontrol --wait > /dev/null
h install undercontrol "$CHART" -f "$TMP/values.json" --wait --timeout "$TIMEOUT" > "$TMP/out"
check
echo "=== INSTALL TEST PASSED for $WANT"
