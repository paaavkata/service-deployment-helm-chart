#!/usr/bin/env bash
# Ingress checks (spec service-ingress-routing):
#   1. golden: five representative renders (tests/golden, regenerated for 1.9.0) are unchanged;
#      default entry points: [web, websecure] in dev, [web] otherwise
#   2. entry points per host, chain order, public:false deny route, plugin off for `/`,
#      strip Middleware with only `routes`, extraRoutes without strip, Path and PathPrefix forms
#   3. schema rejects unknown ingress keys
# Usage: chart/tests/ingress-cases.sh   (needs helm and yq on PATH)
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
is()  { # name want got
  if [[ "$3" == "$2" ]]; then ok "$1"; else bad "$1: want [$2] got [$3]"; fi
}
render() { helm template t . -s templates/ingress.yaml "$@"; }

for c in gatewayed extrahosts private next backoffice; do
  if diff "tests/golden/$c.yaml" <(render -f "tests/golden/$c.values.yaml") >/dev/null; then
    ok "golden $c"; else bad "golden $c differs"; fi
done

# default entry points follow environment; an explicit value wins
eps() { yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.entryPoints | join(" ")'; }
is "default entry points dev"           "web websecure" "$(render | eps)"
is "default entry points prod"          web "$(render --set environment=prod | eps)"
is "explicit entry points win"          web "$(render --set 'ingress.entryPoints={web}' | eps)"

# entry points: product hosts follow ingress.entryPoints; routes carry their own
cat > "$tmp/v.yaml" <<'Y'
host: dev.file-convert.online
ingress:
  path: /api/usage
  gatewayPluginEnabled: true
  entryPoints: [web, websecure]
  extraHosts: [dev.scantinel.ai]
  routes:
    - host: admin.dev.scantinel.ai
      entryPoints: [websecure]
      priority: 101
      middlewares:
        - {name: admin-api-auth, namespace: infra}
      gatewayPluginName: traefik-gateway-plugin-admin
Y
out=$(render -f "$tmp/v.yaml")
is "product IngressRoute entry points"  "web websecure" "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.entryPoints | join(" ")' <<<"$out")"
is "product hosts both routed"          2 "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes | length' <<<"$out")"
is "admin IngressRoute entry points"    websecure "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-websecure") | .spec.entryPoints | join(" ")' <<<"$out")"
is "route priority"                     101 "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-websecure") | .spec.routes[0].priority' <<<"$out")"
is "chain order: extra, plugin, strip"  "admin-api-auth traefik-gateway-plugin-admin t" \
  "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-websecure") | .spec.routes[0].middlewares | map(.name) | join(" ")' <<<"$out")"
is "extra middleware namespace"         infra "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-websecure") | .spec.routes[0].middlewares[0].namespace' <<<"$out")"
is "plugin namespace default"           platform-dev "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[0].middlewares[0].namespace' <<<"$out")"
is "plugin namespace follows environment" platform-prod \
  "$(render -f "$tmp/v.yaml" --set environment=prod | yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[0].middlewares[0].namespace')"
is "plugin namespace override"          custom \
  "$(render -f "$tmp/v.yaml" --set ingress.gatewayPluginNamespace=custom | yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[0].middlewares[0].namespace')"

# public: false
cat > "$tmp/priv.yaml" <<'Y'
host: dev.file-convert.online
ingress:
  path: /api/cms
  public: false
  entryPoints: [web, websecure]
Y
out=$(render -f "$tmp/priv.yaml")
is "private: forwarding route on websecure only" websecure "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.entryPoints | join(" ")' <<<"$out")"
is "private: deny route on web"         "web 2500 infra/deny-all noop@internal" \
  "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-web") | (.spec.entryPoints | join(" ")) + " " + (.spec.routes[0].priority | tostring) + " " + .spec.routes[0].middlewares[0].namespace + "/" + .spec.routes[0].middlewares[0].name + " " + .spec.routes[0].services[0].name' <<<"$out")"
is "private: deny matches host and path" 'Host(`dev.file-convert.online`) && PathPrefix(`/api/cms`)' \
  "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-web") | .spec.routes[0].match' <<<"$out")"
out=$(render -f "$tmp/priv.yaml" --set 'ingress.entryPoints={web}')
is "private in prod mode: no forwarding IngressRoute" 0 "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .metadata.name' <<<"$out" | grep -c . || true)"
is "private in prod mode: deny route kept" 1 "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t-web") | .spec.routes | length' <<<"$out")"

# plugin off for /
out=$(render --set ingress.path=/ --set ingress.stripPrefix=false --set ingress.gatewayPluginEnabled=true)
is "plugin off for path /"              null "$(yq -N -r '.spec.routes[0].middlewares' <<<"$out")"

# strip Middleware with only routes
cat > "$tmp/adm.yaml" <<'Y'
host: dev.file-convert.online
ingress:
  path: /api/email
  mainHostRecord: false
  routes:
    - host: admin.dev.file-convert.online
      entryPoints: [websecure]
Y
out=$(render -f "$tmp/adm.yaml")
is "admin-only: strip Middleware rendered" /api/email "$(yq -N -r 'select(.kind=="Middleware") | .spec.stripPrefix.prefixes[0]' <<<"$out")"
is "admin-only: no product IngressRoute" 1 "$(yq -N -r 'select(.kind=="IngressRoute") | .metadata.name' <<<"$out" | grep -c .)"
out=$(render --set ingress.mainHostRecord=false)
is "no routes: no IngressRoute"         0 "$(yq -N -r 'select(.kind=="IngressRoute") | .metadata.name' <<<"$out" | grep -c . || true)"
is "no routes: strip Middleware kept"   1 "$(yq -N -r 'select(.kind=="Middleware") | .metadata.name' <<<"$out" | grep -c .)"

# extraRoutes: Path and PathPrefix, no strip, plugin whatever the path
cat > "$tmp/x.yaml" <<'Y'
host: dev.file-convert.online
ingress:
  path: /api/cms
  gatewayPluginEnabled: true
  entryPoints: [web]
  extraRoutes:
    - hosts: [file-convert.online]
      paths: [/llms.txt, /feed.xml]
      entryPoints: [web]
      priority: 100
    - hosts: [dev.file-convert.online]
      paths: [/api/_iam]
      prefix: true
      entryPoints: [web]
Y
out=$(render -f "$tmp/x.yaml")
is "extraRoutes Path form"              'Host(`file-convert.online`) && Path(`/llms.txt`)' "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[1].match' <<<"$out")"
is "extraRoutes PathPrefix form"        'Host(`dev.file-convert.online`) && PathPrefix(`/api/_iam`)' "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[3].match' <<<"$out")"
is "extraRoutes no strip, plugin only"  "traefik-gateway-plugin" "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[1].middlewares | map(.name) | join(" ")' <<<"$out")"
is "extraRoutes priority"               100 "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[1].priority' <<<"$out")"
out=$(render -f "$tmp/x.yaml" --set ingress.path=/ --set ingress.stripPrefix=false)
is "extraRoutes plugin on for path /"   "traefik-gateway-plugin" "$(yq -N -r 'select(.kind=="IngressRoute" and .metadata.name=="t") | .spec.routes[1].middlewares | map(.name) | join(" ")' <<<"$out")"

# schema
err=$(render --set ingress.host=x 2>&1 || true)
if grep -q 'Additional property host is not allowed' <<<"$err"; then ok "schema rejects ingress.host"; else bad "schema accepts ingress.host"; fi
err=$(render --set 'ingress.subdomains={admin}' 2>&1 || true)
if grep -q 'Additional property subdomains is not allowed' <<<"$err"; then ok "schema rejects ingress.subdomains"; else bad "schema accepts ingress.subdomains"; fi
err=$(render --set 'ingress.routes[0].host=h' 2>&1 || true)
if grep -q 'entryPoints' <<<"$err"; then ok "schema requires route entryPoints"; else bad "schema: route without entryPoints accepted"; fi
exit $fail
