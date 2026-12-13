"""Prod-parity smoke test: hits a DEBUG=0 container the way Cloudflare Tunnel (+ Caddy) does.

Usage: smoke.py BASE_URL HOST LOGIN_PATH USER_FIELD PAGE [PAGE ...]
Stdlib only, so it runs with any python3.
"""

import re
import sys
import urllib.error
import urllib.parse
import urllib.request

base, host, login_path, user_field, *pages = sys.argv[1:]
PROXY = {"Host": host, "X-Forwarded-Proto": "https", "CF-Connecting-IP": "203.0.113.7"}
failures = []


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


opener = urllib.request.build_opener(NoRedirect)


def fetch(path, data=None, headers=None):
    req = urllib.request.Request(base + path, data=data, headers={**PROXY, **(headers or {})})
    try:
        r = opener.open(req, timeout=15)
    except urllib.error.HTTPError as e:
        r = e
    return r.status, r.headers, r.read().decode("utf-8", "replace")


def check_page(path):
    seen = []
    for _ in range(5):
        status, headers, _ = fetch(path)
        seen.append(f"{status} {path}")
        if status >= 500:
            return failures.append(f"{path}: {status}")
        if status not in (301, 302, 303, 307, 308):
            return print(f"  ok  {' -> '.join(seen)}")
        loc = urllib.parse.urlsplit(headers["Location"])
        if loc.scheme == "http":
            return failures.append(f"{path}: redirects to http:// despite X-Forwarded-Proto")
        path = loc.path + (f"?{loc.query}" if loc.query else "")
        if path in [s.split(" ", 1)[1] for s in seen]:
            return failures.append(f"redirect loop: {' -> '.join(seen)}")
    failures.append(f"too many redirects: {' -> '.join(seen)}")


print("pages:")
for p in pages:
    check_page(p)

status, _, _ = fetch("/preflight-does-not-exist/")
print(f"  404 page -> {status}")
if status != 404:
    failures.append(f"unknown URL returned {status}, expected 404")

# CSRF: a real login POST through the proxy headers must not be rejected with 403.
status, headers, html = fetch(login_path)
cookie = "; ".join(c.split(";", 1)[0] for c in headers.get_all("Set-Cookie") or [])
token = re.search(r'name="csrfmiddlewaretoken" value="([^"]+)"', html)
if not token:
    failures.append(f"{login_path}: no CSRF token in form ({status})")
else:
    body = urllib.parse.urlencode({
        "csrfmiddlewaretoken": token.group(1),
        user_field: "preflight@example.test",
        "password": "wrong-password",
    }).encode()
    status, _, _ = fetch(login_path, body, {
        "Cookie": cookie,
        "Origin": f"https://{host}",
        "Referer": f"https://{host}{login_path}",
        "Content-Type": "application/x-www-form-urlencoded",
    })
    print(f"  login POST -> {status}")
    if status == 403 or status >= 500:
        failures.append(f"login POST returned {status} (CSRF/proxy setup broken)")

if failures:
    print("SMOKE FAILED:\n  " + "\n  ".join(failures))
    sys.exit(1)
print("smoke ok")
