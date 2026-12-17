# Woow OpenDesign (PaaS mirror)

[繁體中文](README_zh-TW.md) · [Provenance and sync](MIRROR.md)

A **read-only mirror** of the OpenDesign cloud service on the WOOW PaaS
platform. [`scripts/sync-from-gitea.sh`](scripts/sync-from-gitea.sh) copies
reviewed sources from the internal Gitea (`git-prod.woowtech.io`).

> Do not edit `image/`, `console/` or `chart/` in this repository — the next
> sync overwrites them.

| Directory | Contents |
|---|---|
| [`image/`](image/) | OpenDesign daemon image — the PaaS shell on `open-design-core` (built from the Woow fork `woow-od-v0.24.1-w2.13`, OpenDesign **0.24.1**) + Claude Code **2.1.296**, Codex **0.162.1**, Pi **1.1.0**, OpenCode **1.18.33**, Omnigent **0.16.0**, with build-time version contracts; Agent Connect **0.3.2** with the managed official Paseo **0.17.5** runtime built in |
| [`console/`](console/) | Console image — ttyd web terminal + Flask dashboard |
| [`chart/`](chart/) | Per-tenant Helm chart **0.5.14** installed by the PaaS operator |

Terminal, MCP Server, Agent Connect and Omnigent share a sidebar on desktop and a menu on mobile. Links from Terminal open in a new tab to keep the shell connected.

Terminal shows connection status and adds copy, clear and fullscreen controls. Agent Connect distinguishes account authorization from tool availability. Omnigent uses the same card and sidebar spacing as the other plugins.

Agent Connect 0.3.2 guides Claude Code authorization and Codex device login. Enter device codes on ChatGPT. Confirm before replacing an existing account. The mobile menu also works on landscape phones.

Source commits for each directory are recorded in [MIRROR.md](MIRROR.md).

## Access

The daemon binds to loopback and is reached only through an nginx auth-proxy
sidecar (HTTP basic auth). The **same credentials** protect the ttyd console
and dashboard. Tenants set or rotate the username and password from the
service page ("Admin Credentials"); saving restarts the daemon and console.

## CI

[`ci.yml`](.github/workflows/ci.yml) runs `helm lint`, chart tests and local
builds of both images. Three chart tests require the Gitea source layout or
history and run there. Mirror CI builds the daemon shell on the public core
pinned by digest in `OD_CORE` and runs the offline checks below. It publishes
nothing. Gitea promotes images after manual approval and publishes charts from main.

### Pi rollout and OpenCode compatibility

Pi handles web chats that use the user's own API key. The API agent ID remains
`byok-opencode`. When an agent record is missing on first send, the browser
checks once before submitting. Stopping the turn also stops this check.
[MIRROR.md](MIRROR.md) records the factory and chart revisions and the approved
digests for the shared core and PaaS shell.

- `python3 scripts/test-byok.py` checks the chart default and the rollout triggered by an override with Helm and yq.
- `python3 scripts/test-byok.py --image woow-open-design-daemon:ci` runs local chats in separate containers with the Pi default and the offline OpenCode fallback.

To restore OpenCode for BYOK, set `config.extraConfig.OD_BYOK_RUNTIME` to
`"opencode"` and redeploy. Leave `agentDefaults.defaultAgent` unchanged
(usually `auto`) to keep the managed agent. Offline recovery also disables
OpenCode plugins and tool events. See the [image guide](image/README.md).

## History

The previous single-instance k3s chart (OpenDesign 0.21.1 behind Nginx Proxy
Manager) lives on the
[`legacy/k3s-single-instance`](../../tree/legacy/k3s-single-instance) branch
and the `v2.0.1` tag. That deployment moved into the PaaS platform on
2026-09-29.

## License

[MIT](LICENSE)
