# Mirror provenance

This repository is a **read-only mirror** of the OpenDesign cloud service that
runs on the WOOW PaaS platform. The source of truth is the internal Gitea
(`git-prod.woowtech.io`). [`scripts/sync-from-gitea.sh`](scripts/sync-from-gitea.sh)
copies the reviewed source trees. Gitea publishes charts from main and promotes
images after manual approval. The sync time below records the source copy.

**Do not edit `image/`, `console/` or `chart/` here** — the next sync
overwrites them. Open the change against the Gitea repository instead.

## Current sync

<!-- BEGIN GENERATED: scripts/sync-from-gitea.sh -->
| Mirror path | Source repository | Source path | Commit |
|---|---|---|---|
| `image/` | `woow-paas/paas-odoo-ci` | `open-design/` | `2edce36f631ff5e1c27d39d8fd17819dddf45383` |
| `console/` | `woow-paas/paas-odoo-ci` | `open-design-console/` | `2edce36f631ff5e1c27d39d8fd17819dddf45383` |
| `chart/` | `woow-paas/woow-paas-charts` | `charts/open-design/` | `a67166a53aee07845d88ae02d25e417902dde197` |

Chart `0.5.14` / OpenDesign `0.24.1` — synced 2026-12-17 01:58 UTC.
<!-- END GENERATED -->

## Previous approved images for 20261215.0913

Factory build `60138` used [`woow-od-v0.24.1-w2.13`](image/od-source.env)
at `359b82a05fad7864c49f7ef8540919a2bf8a70da`. After approval on
`paas-odoo-ci` issue #989, run `60205` promoted both images and verified
the public GHCR copy of the core.

| Artifact | SHA-256 digest |
|---|---|
| [Mirror CI core](.github/workflows/ci.yml) · `ghcr.io/woowtech/open-design-core:20261215.0913` | `sha256:3c74066d3f2d33674a90447eff4a890b10d3b514d6b356b3b6426afe9eb88ee7` |
| PaaS shell · `open-design:20261215.0913` | `sha256:8d3a2b1eb4ff40cc0b62b61e7e7956129dfea1841f358a754abda2a07ce9e2ff` |

The [vendored manifest](image/paseo-runtime/SOURCE.json) and
[package](image/paseo-runtime/package.json) identify Agent Connect **0.3.2**.
Factory build `61324` used the same core digest as the previous release.
Its PaaS shell contains the new login flow. Production promotion is tracked
separately in the factory under issue #1014. A mirror sync does not deploy a tenant.

## What each directory is

| Directory | What it builds | Where it runs |
|---|---|---|
| `image/` | PaaS daemon shell on the Woow OpenDesign core with Pi for BYOK and an OpenCode fallback | `jcr-prod.woowtech.io/woow-paas-docker-local/open-design` (private) |
| `console/` | Console image: Flask dashboard + ttyd web terminal that `kubectl exec`s into the daemon pod | `jcr-prod.woowtech.io/woow-paas-docker-local/open-design-console` (private) |
| `chart/` | Helm chart installed per tenant by the PaaS operator | `oci://jcr-prod.woowtech.io/woow-paas-docker-local/open-design` |

`chart/Dockerfile.console` is a copy kept inside the chart source; the console
image that production actually runs is built from `console/Dockerfile`.

## How the PaaS platform uses it

- The platform (`odoo-addons/woow_paas_platform`, template `open-design`) pins
  the chart version and both images by `tag@sha256`.
- Each tenant instance gets its own namespace, two PVCs (`/app/.od` data,
  `/home/opendesign` home) and a Cloudflare-tunnel subdomain.
- Access is gated by an nginx auth-proxy sidecar in the daemon pod (HTTP
  basic auth). The **same username and password** also protect the console
  (ttyd + dashboard). The tenant sets or rotates both from the service page
  ("Admin Credentials"); saving restarts the daemon and console.

## Resyncing

```bash
scripts/sync-from-gitea.sh              # both repos at main
scripts/sync-from-gitea.sh <ci-ref> <charts-ref>
```

Needs read access to both Gitea repositories.

## History

The previous single-instance k3s chart (OpenDesign 0.21.1 behind Nginx Proxy
Manager in `pi-agent-woow`) is preserved on the
[`legacy/k3s-single-instance`](../../tree/legacy/k3s-single-instance) branch
and the `v2.0.1` tag. That deployment (`od-woow-k3s.woowtech.io`) was migrated
into the PaaS platform on 2026-09-29.
