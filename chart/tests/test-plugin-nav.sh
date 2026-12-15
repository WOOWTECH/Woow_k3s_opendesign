#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
rendered="$(helm template od . --set authProxy.basicAuth.password=testing-only --set paseo.enabled=true --set paseo.origin=https://od.example.org)"
for asset in od-plugins.css od-plugins.js; do
  grep -qF "location = /_woow/$asset {" <<< "$rendered"
  grep -qF "mountPath: /etc/nginx/$asset" <<< "$rendered"
  grep -qF "subPath: $asset" <<< "$rendered"
  grep -qF "  $asset: |" <<< "$rendered"
  test -s "files/$asset"
  block=$(awk -v key="location = /_woow/$asset {" 'index($0,key){p=1} p{print} p && /^ *}/ {exit}' <<< "$rendered")
  grep -qF 'auth_basic "Open Design";' <<< "$block"
  grep -qF 'auth_basic_user_file /etc/nginx/auth/.htpasswd;' <<< "$block"
  grep -qF "alias /etc/nginx/$asset;" <<< "$block"
  if grep -qF 'woow_auth_verified' <<< "$block"; then
    echo "static assets must not reset the login failure counter" >&2
    exit 1
  fi
done
grep -q 'src="/_woow/od-plugins.js"' <<< "$rendered"
grep -q 'href="/_woow/od-plugins.css"' <<< "$rendered"
grep -q 'map $uri $od_plugin_head' <<< "$rendered"
grep -qF 'sub_filter' <<< "$rendered"
echo '  ok  scoped plugin navigation assets'
