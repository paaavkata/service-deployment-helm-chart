# service-deployment-helm-chart

Parent Helm chart for every service that runs in Kubernetes. A service chart depends on it under the
alias `parent` and sets values under `parent:` in its `helm/values.yaml`; the Argo CD Application in
`infra/infra-gitops/bootstrap/applications/services/` overrides per environment in `valuesObject`.
Published by `infra/infra-gitops/argo-workflows/ci/chart-ci.yaml` from `main`; do not push by hand.

**Current chart version: 1.9.0** (`chart/Chart.yaml`). Service charts pin the parent in their
`helm/Chart.yaml`; the move from 1.8.0 to 1.9.0 is task 7.2 of OpenSpec change
`chart-ingress-standard`.

## Environment variables

Set them with the `parent.env` and `parent.secretEnv` maps:

```yaml
parent:
  env:
    LOG_LEVEL: info                                     # NAME: value
  secretEnv:
    DB_URI: {secretName: usage-service-db, secretKey: uri}
    OPTIONAL_KEY: {secretName: my-secret, secretKey: key, optional: true}   # Secret key may be absent
```

Helm merges maps key by key across the chart defaults, the service's `helm/values.yaml` and the
Application's `valuesObject`. An Application sets only the keys that differ; a key set to `null`
removes it.

**Trap: never write `env: []` or `secretEnv: []` in an Application.** An empty list replaces the
whole chart map, so the pod starts with only the chart-rendered variables (2026-11-09: five dev
services ran with 11-14 variables instead of 28-45). Use `{}` or omit the key. Check:
`grep -n "env: \[\]\|secretEnv: \[\]" infra/infra-gitops/bootstrap/applications/services/*.yaml`
must print nothing. See `.claude/COMMON_MISTAKES.md` and `infra/infra-gitops/README.md`
"Environment variables".

The `envVars` / `secretEnvVars` lists are legacy: they still render first, a list in a later layer
replaces the whole list, and an entry is skipped when `env` or `secretEnv` has the same name.
`service-ci` fails the dev bump when an Application list override drops a chart entry
(`infra/infra-gitops/scripts/check-envvars-override.sh`).

The chart always renders `APP_PORT`, `METRICS_PORT`, `HOST`, `ENV` and, with `ingress.enabled`,
`SWAGGER_BASE_PATH` and `SWAGGER_SCHEMES`.

## Values reference

Defaults are in `chart/values.yaml`. One line per key, from the template that reads it.

| Key | Default | Effect |
|---|---|---|
| `environment` | `dev` | `ENV` variable, `services-<environment>` PriorityClass, `SWAGGER_SCHEMES` (https for dev and staging) |
| `host` | `file-convert.online` | `HOST` variable and the primary IngressRoute host |
| `enableServiceLinks` | `false` | pod `enableServiceLinks` (no Docker-link env vars per Service) |
| `image.registry`, `.app`, `.service`, `.tag` | internal Zot, `platform`, `example-service`, `latest` | image reference |
| `image.digest` | `""` | when set, the image renders as `<tag>@<digest>` (service-ci records it) |
| `image.pullPolicy` | `Always` | container `imagePullPolicy` |
| `image.pullSecret` | `""` | name of an `imagePullSecrets` entry when set |
| `serviceAccount.create` | `false` | renders a ServiceAccount named after the release and uses it |
| `serviceAccount.namespace` | `""` | namespace of that ServiceAccount (release namespace when empty) |
| `serviceAccountName` | `""` | use an existing ServiceAccount; wins over `serviceAccount.create` |
| `container.port` | `8080` | `http` container port and `APP_PORT` |
| `container.metricsPort` | `9090` | `metrics` container and Service port, `METRICS_PORT`; never routed by the ingress |
| `container.host` | `127.0.0.1` | not read by any template |
| `service.port`, `service.type` | `80`, `ClusterIP` | Service port for `http` and Service type; the IngressRoute targets `service.port` |
| `deployment.replicas` | `2` | Deployment replicas (omitted when `autoscaling.enabled`) |
| `priorityClassName` | `auto` | see 1.5.0 below |
| `ingress.enabled` | `true` | renders the Traefik IngressRoute and the `SWAGGER_*` variables |
| `ingress.path` | `/api/example` | `PathPrefix` of the route and `SWAGGER_BASE_PATH` |
| `ingress.stripPrefix` | `true` | renders a StripPrefix Middleware for `ingress.path` and adds it to the route |
| `ingress.mainHostRecord` | `true` | renders the route on `host`; `false` leaves only `extraHosts` |
| `ingress.gatewayPluginEnabled` | `false` | adds the gateway plugin Middleware (authentication and authorization) to the routes of `host`, `extraHosts` and `routes` when `path` starts with `/api/`, and to every `extraRoutes` entry |
| `ingress.gatewayPluginName` | `traefik-gateway-plugin` | name of that Middleware; `routes` and `extraRoutes` entries may override it |
| `ingress.gatewayPluginNamespace` | `""` | namespace of that Middleware (`platform-<environment>` when empty) |
| `ingress.extraHosts` | `[]` | see 1.6.0 below |
| `ingress.entryPoints` | not set | entry points of the product-host routes (`host`, `extraHosts`); when unset `[web, websecure]` for `environment: dev`, `[web]` otherwise |
| `ingress.public` | `true` | `false`: product hosts drop `web` and get a `web` deny route (priority 2500, `infra/deny-all`, `noop@internal`) per host |
| `ingress.routes` | `[]` | `[{host, entryPoints, priority, middlewares: [{name, namespace}], gatewayPluginName}]`: `path` on one more host each, chain `middlewares`, plugin, strip; `host` and `entryPoints` required |
| `ingress.extraRoutes` | `[]` | `[{hosts, paths, prefix, entryPoints, priority, middlewares, gatewayPluginName}]`: `Path()` per path (`PathPrefix()` with `prefix: true`), never stripped, plugin when `gatewayPluginEnabled`; `hosts`, `paths`, `entryPoints` required |
| `probes.*` | enabled, port `metrics`, `/startupz` `/livez` `/readyz` | startup, liveness and readiness probes (see 1.3.0) |
| `terminationGracePeriodSeconds` | `30` | pod grace period |
| `lifecycle.preStopMode` | `none` | `nativeSleep` renders a binary-free `sleep` preStop (Kubernetes 1.30 or later) |
| `lifecycle.preStopSleepSeconds` | `5` | seconds of that sleep |
| `securityContext.*` | enabled, uid/gid 10001, read-only root, no privilege escalation, drop ALL, RuntimeDefault seccomp | pod and container security context (see 1.3.0) |
| `writableTmp` | `true` | emptyDir at `/tmp` when the security context and `readOnlyRootFilesystem` are on |
| `resources.requests`, `resources.limits.memory` | 25m / 64Mi, 128Mi | requests and a memory limit; no CPU limit on purpose |
| `podDisruptionBudget.*` | `auto`, `minAvailable: 1` | see 1.4.0 below |
| `autoscaling.*` | off, 2 to 5, CPU 75 %, memory 80 % | HorizontalPodAutoscaler |
| `tolerations` | 60 s unreachable/not-ready pair | see 1.4.0 below |
| `topologySpread.*` | `auto`, hostname, `maxSkew: 1`, `ScheduleAnyway` | see 1.4.0 below |
| `serviceMonitor.*` | off, 30s, `/metrics` | Prometheus Operator ServiceMonitor on the `metrics` port; `labels` must match the Prometheus selector |
| `env`, `secretEnv` | `{}` | environment maps (see above) |
| `envVars`, `secretEnvVars` | `[]` | legacy environment lists (see above) |
| `appId` | `""` | `app_id` label on the pod and Service for platform attribution; release name when empty |

Keys read by the templates but not declared in `values.yaml`: `volumes` and `volumeMounts`
(appended to the pod volumes and container mounts).

## Where a service's routes are set

Routes exist only as chart values; there is no hand-written IngressRoute or strip Middleware per
service in `infra/infra-gitops` (its `infra/traefik/` holds only global guards and redirects).
Service repo `helm/values.yaml`: `ingress.{enabled,path,stripPrefix,mainHostRecord,public,gatewayPluginEnabled}`.
Application `valuesObject.parent` (`infra/infra-gitops/bootstrap/applications/services/<svc>-<env>.yaml`):
`ingress.extraHosts` (more application hosts), `ingress.routes` (the same `path` on another host,
for example an admin host) and `ingress.extraRoutes` (extra paths such as SEO documents). On chart
1.8.0 a dev Application also sets `ingress.entryPoints: [web, websecure]`; on 1.9.0 that is the dev
default and the key is dropped from the Applications. Layering table and conformance check:
`infra/infra-gitops/README.md` "Chart values". Since 2026-12-08 the conformance check fails the CI
run on a finding; an env key equal in dev and prod belongs in the service repo `helm/values.yaml`.

## Version 1.9.0 - entry point default by environment

`ingress.entryPoints` has no value in `values.yaml`. When a values layer does not set it, the
product-host routes use `[web, websecure]` for `environment: dev` and `[web]` for any other
environment; an explicit list still wins. `ingress.subdomains` is removed from values, schema and
template; the schema now rejects it, so a service still setting it fails to render (move such a
host to `ingress.routes`).

Compatibility: a dev release that set `ingress.entryPoints: [web, websecure]` on 1.8.0 renders the
same objects on 1.9.0 with or without the key, and a prod release with the 1.8.0 default `[web]`
renders the same objects. The golden files in `chart/tests/golden/` are 1.9.0 renders; the
backoffice case serves its admin host through `routes` instead of `subdomains`.
`chart/tests/ingress-cases.sh` checks the default per environment and the schema rejection.

## Version 1.8.0 - ingress standard

New `ingress` keys: `entryPoints`, `public`, `routes`, `extraRoutes`, `gatewayPluginName`,
`subdomains` (declared). Routes are grouped per entry point set: the group of the product-host
entry points keeps the IngressRoute name `<release>`, any other group is named
`<release>-<entryPoints joined by "-">`. Chain order on every route: extra middlewares, gateway
plugin, strip prefix. The strip Middleware renders whenever `ingress.enabled` and `stripPrefix`,
and no IngressRoute renders when it would hold no route.

`values.schema.json` rejects unknown `ingress` keys and route fields (for example `ingress.host`);
helm validates a dependency's values against it, so a service setting `parent.ingress.host`
fails to render. Keys outside `ingress` are not checked.

Compatibility: with unchanged values the rendered IngressRoute and Middleware objects equal 1.7.2
(`chart/tests/golden/`, checked by `chart/tests/ingress-cases.sh`), with two differences: the
gateway plugin reference carries an explicit `namespace: platform-<environment>` when
`gatewayPluginNamespace` is empty (the Middleware the route already resolved), and the plugin is no
longer applied to `host`, `extraHosts` and `routes` entries when `path` does not start with `/api/`.
Chart 1.9.0 removes `subdomains` and defaults `entryPoints` to `[web, websecure]` in dev.

## Version 1.7.2 — env list entry superseded by `secretEnv`

An `envVars` list entry is also skipped when `secretEnv` has the same name, so a `valueFrom`
secret ref that moved from the list to `secretEnv` never renders twice.

## Version 1.7.1 — `secretEnv` optional

A `secretEnv` entry may set `optional: true` (renders `secretKeyRef.optional`), so the optional
per-service credentials (`NATS_PASSWORD`, `GATEWAY_IDENTITY_KEYS*`) move to the
map too and no Application needs a list override for them.

## Version 1.7.0 — `env` / `secretEnv` maps, `image.digest`

Environment variables are now MAPS that Helm merges key by key across values layers (parent
defaults, the service chart's `helm/values.yaml`, the Argo CD Application's `valuesObject`):

```yaml
parent:
  env:
    NATS_URL: nats://nats.data-dev:4222
    LOG_LEVEL: info
  secretEnv:
    DB_URI: {secretName: usage-service-db, secretKey: uri}
```

An Application sets only the keys that differ for its environment; every other key from the
service chart stays in effect. A key set to `null` in a later layer removes it. Map entries render
sorted by name, after the legacy lists.

Legacy lists (`envVars`, `secretEnvVars`) still render, first, for one minor (removal in 1.8.0 at
the earliest, after `infra/infra-gitops/scripts/check-envvars-override.sh` reports zero list
overrides). A list REPLACES the whole list of a lower layer, which is how chart entries were
silently dropped in prod; keep in the list only entries that must render before the maps,
i.e. `valueFrom` field refs such as `POD_NAME` that a map value expands with `$(POD_NAME)`.
A list entry whose name is also a key of the corresponding map is skipped (the map wins, the
name renders once). The parent's default `envVars` list is now empty: `ENV` and `HOST` were
already rendered from `environment` and `host`, and the stale `EMAIL_SERVICE_URL` default is gone
(no service relied on it; every service overrode the list).

Migration of an Application from lists to maps: `infra/infra-gitops/scripts/migrate-env-to-map.sh`
(refuses unless the Application's chart depends on parent >= 1.7.0).

`image.digest` (default empty): when set, the image renders as `<tag>@<digest>`. service-ci and
promote-to-prod record the pushed manifest digest in the Application.

Checks: `chart/tests/env-merge.sh` (merge, list+map, secret merge, ordering, null removal,
digest) and `chart/tests/render-cases.sh`.

## Version 1.6.0 — `ingress.extraHosts`

`ingress.extraHosts: []` lists additional application hosts a service answers on. Each
entry renders one more `Host(<host>) && PathPrefix(<ingress.path>)` route on the same
entrypoints with the same middleware chain (gateway plugin + strip-prefix) as the primary
host. This is how a shared platform service serves several applications
(e.g. `usage-service` on `file-convert.online` and `scantinel.ai`): the gateway plugin
resolves `X-App-Id` from the host, nothing else changes. Empty list renders exactly the
1.5.0 output.

## Version 1.5.0 — priorityClassName from environment

`priorityClassName` defaults to `auto`: the Deployment renders `services-prod` for
`environment: prod` and `services-dev` for `dev` (PriorityClasses from infra-gitops
`infra/priority-classes/services.yaml`; prod preempts dev on the shared services pool,
dev never preempts). Any other environment renders nothing. A literal value is rendered
as given; `""` disables it.

| Value | Default | Effect |
|---|---|---|
| `priorityClassName` | `auto` | `services-<environment>` for prod/dev, literal otherwise, `""` = none |

## Version 1.4.0 — availability on by default

`podDisruptionBudget.enabled` and `topologySpread.enabled` are now tri-state
`auto | true | false`, default **`auto`**: rendered whenever the workload has
>= 2 replicas (`deployment.replicas`, or `autoscaling.minReplicas` with HPA on),
never for a singleton (a `minAvailable: 1` PDB on one replica blocks drains and
the descheduler). `tolerations` now defaults to the 60s fast-failover pair
(`node.kubernetes.io/unreachable` + `not-ready`, NoExecute); a service-supplied
list replaces it, an explicit `[]` restores the k8s 300s defaults.

| Flag | Default | Effect |
|---|---|---|
| `podDisruptionBudget.enabled` | `auto` | PDB `minAvailable: 1` when replicas >= 2 |
| `topologySpread.enabled` | `auto` | hostname spread, `maxSkew: 1`, `ScheduleAnyway`, when replicas >= 2 |
| `tolerations` | 60s unreachable/not-ready pair | fast eviction off dead nodes |

Render matrix: `chart/tests/render-cases.sh` (run before bumping the chart).
Existing explicit `true`/`false` values keep their meaning.

## Version 1.3.0 — hardening on by default

`probes.enabled` and `securityContext.enabled` now default **true** (all
services serve the go-server health endpoints on `metrics`; the cluster
enforces PodSecurity). Opt out per-service only if genuinely incompatible.
Also: default `image.registry` is the internal zot registry (ECR retired).
Published by chart-ci from this repo's main branch — do not push manually.
