#!/usr/bin/env bash
#
# Out-of-the-box agent (#1437 / #1438): files/agent-defaults.py against throw-away
# data/home dirs, plus the render contract of the agent-defaults initContainer.
#   - fresh instance with only an OpenRouter key → default agent pi (opencode up to
#     0.5.10), onboarding done, the default model of OpenCode and of Pi pinned
#   - Anthropic key or a `claude login` → claude; a Pi login → pi; nothing at all →
#     nothing changed
#   - upgrade from 0.5.10: a default the chart had set to opencode follows to pi, an
#     opencode the tenant picked is kept, defaultAgent=opencode keeps the old choice
#   - an unusable "amr" / unsigned "claude" is replaced; a tenant's own pick is kept;
#     the chart's previous default follows the keys (Anthropic key added later → claude)
#   - a tenant's agent or model matching today's default stays theirs on later starts
#   - opencode.jsonc: OpenCode's trivial {"$schema"} file is taken over, a tenant-edited
#     file never touched, a model in opencode.json wins, the managed file follows model /
#     key changes
#   - ~/.pi/agent/settings.json: only the defaultProvider + defaultModel pair is managed
#     and only while nobody else set it; every other key and the file mode are kept
#   - broken JSON is left alone and the script still exits 0; key values never printed
#   - render: initContainer (daemon image, hardened, od-data + od-home + script), env,
#     agentDefaults.enabled=false, validation of defaultAgent / opencodeModel / piModel
#
# Usage:    bash charts/open-design/tests/test-agent-defaults.sh
# Requires: python3; helm + yq (mikefarah) for the render part; the NOTES part also needs an
#           API server that helm can reach (skipped without one).
set -uo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELM="${HELM_BINARY:-helm}"
SCRIPT="$CHART_DIR/files/agent-defaults.py"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
rc=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; rc=1; }
t() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', expected '$3'"; fi; }

MODEL=openrouter/openai/gpt-5-mini
KEY_OR="sk-or-v1-NEVER-PRINT-THIS-0123456789"
KEY_AN="sk-ant-NEVER-PRINT-THIS-0123456789"

new_case() { D="$TMP/$1"; mkdir -p "$D/data" "$D/home"; }
run() { # run [VAR=value ...] — inside the current case
  env -i PATH="$PATH" OD_DATA_PATH="$D/data" OD_HOME_PATH="$D/home" OD_DEFAULT_AGENT=auto \
    OD_OPENCODE_MODEL="$MODEL" OD_PI_MODEL="$MODEL" "$@" python3 "$SCRIPT" > "$D/out.log" 2>&1
  echo $?
}
agent() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("agentId"))' "$D/data/app-config.json" 2>/dev/null || echo "<none>"; }
onboard() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("onboardingCompleted"))' "$D/data/app-config.json"; }
ocmodel() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("model", "<none>"))' "$D/home/.config/opencode/opencode.jsonc" 2>/dev/null || echo "<nofile>"; }
setagent() { python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["agentId"]=sys.argv[2]; json.dump(d, open(p, "w"))' "$D/data/app-config.json" "$1"; }
PI_SET() { echo "$D/home/.pi/agent/settings.json"; }
# pimodel → "<defaultProvider>/<defaultModel>", "<none>" when the pair is absent, "<nofile>"
pimodel() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("%s/%s" % (d["defaultProvider"], d["defaultModel"]) if "defaultProvider" in d or "defaultModel" in d else "<none>")' "$(PI_SET)" 2>/dev/null || echo "<nofile>"; }
pikey() { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get(sys.argv[2])))' "$(PI_SET)" "$1" 2>/dev/null || echo "<nofile>"; }
pifile() { mkdir -p "$D/home/.pi/agent"; printf '%s\n' "$1" > "$(PI_SET)"; }
loglines() { wc -l < "$D/out.log" | tr -d ' '; }

command -v python3 >/dev/null || { echo "SKIP (agent-defaults): python3 required"; exit 0; }

echo "== fresh instance, only an OpenRouter key (#1437 / #1438)"
new_case fresh-or
t "exit 0" "$(run OPENROUTER_API_KEY="$KEY_OR")" 0
t "default agent pi" "$(agent)" pi
t "onboarding marked done (no upstream cloud sign-up page)" "$(onboard)" True
t "OpenCode default model pinned" "$(ocmodel)" "$MODEL"
t "Pi default model pinned" "$(pimodel)" "$MODEL"
# The rwx bits only: a setgid parent (some CI runners, an fsGroup volume) adds a leading 2.
t "Pi directories are private, as Pi creates them" "$(stat -c %a "$D/home/.pi" "$D/home/.pi/agent" | sed 's/^.*\(...\)$/\1/' | tr '\n' ' ')" "700 700 "
if grep -rq "NEVER-PRINT" "$D/out.log" "$D/data" "$D/home"; then bad "a key value leaked into output or files"; else ok "key values never printed or stored"; fi
cp "$D/home/.config/opencode/opencode.jsonc" "$TMP/managed.jsonc"
cp "$(PI_SET)" "$TMP/managed-pi.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "second start: nothing to do" "$(loglines)" 0
t "second start: file unchanged" "$(cmp -s "$TMP/managed.jsonc" "$D/home/.config/opencode/opencode.jsonc" && echo same)" same
t "second start: Pi settings unchanged" "$(cmp -s "$TMP/managed-pi.json" "$(PI_SET)" && echo same)" same

echo "== the chart's default follows the keys, the tenant's pick is kept"
run OPENROUTER_API_KEY="$KEY_OR" ANTHROPIC_API_KEY="$KEY_AN" >/dev/null
t "Anthropic key added later → claude" "$(agent)" claude
setagent opencode
run OPENROUTER_API_KEY="$KEY_OR" ANTHROPIC_API_KEY="$KEY_AN" >/dev/null
t "tenant switched back to opencode → kept" "$(agent)" opencode
setagent codex
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "tenant's other agent kept" "$(agent)" codex
setagent amr
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "amr (OpenDesign Cloud, not installed) replaced" "$(agent)" pi

new_case tenant-pi
printf '%s' '{"agentId":"pi"}' > "$D/data/app-config.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
run OPENROUTER_API_KEY="$KEY_OR" ANTHROPIC_API_KEY="$KEY_AN" >/dev/null
t "tenant's pi matched auto → kept when Claude becomes available" "$(agent)" pi

echo "== OpenRouter key cleared again → upstream default back (AI-OD-004-1)"
new_case clear-or
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "only an OpenRouter key → pi" "$(agent)" pi
t "exit 0 with the key gone" "$(run)" 0
t "key cleared → claude (upstream default) is back" "$(agent)" claude
t "key cleared → the chart's Pi pin is removed" "$(pimodel)" "<none>"
run >/dev/null
t "next start without a key: claude stays, quiet" "$(agent)|$(loglines)" "claude|1"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "key set again → pi again" "$(agent)" pi
t "key set again → Pi pin back" "$(pimodel)" "$MODEL"
new_case clear-or-from-0510
printf '%s' '{"agentId":"opencode"}' > "$D/data/app-config.json"
printf '%s' '{"agentId":"opencode"}' > "$D/data/.woow-agent-defaults.json"
run >/dev/null
t "a 0.5.10 chart default of opencode with the key gone → claude" "$(agent)" claude
new_case clear-or-tenant
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
setagent codex
run >/dev/null
t "tenant's own pick survives the key removal" "$(agent)" codex
new_case clear-or-fresh-nokeys
run >/dev/null
t "never had a key: app-config still untouched" "$(agent)" "<none>"

echo "== upgrade from 0.5.10: the chart's opencode default follows to pi, the tenant's is kept"
new_case from-0510-chart
printf '%s' '{"agentId":"opencode","installationId":"abc"}' > "$D/data/app-config.json"
printf '%s' '{"agentId":"opencode"}' > "$D/data/.woow-agent-defaults.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "chart-set opencode → pi" "$(agent)" pi
t "the move is logged once" "$(grep -c 'default agent opencode → pi' "$D/out.log")" 1
new_case from-0510-tenant
printf '%s' '{"agentId":"opencode"}' > "$D/data/app-config.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "tenant-picked opencode (no chart record) → kept" "$(agent)" opencode
run OPENROUTER_API_KEY="$KEY_OR" OD_DEFAULT_AGENT=opencode >/dev/null
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "tenant's opencode survives an explicit rollback and return to auto" "$(agent)" opencode
new_case from-0510-tenant-pi
printf '%s' '{"agentId":"pi"}' > "$D/data/app-config.json"
printf '%s' '{"agentId":"opencode"}' > "$D/data/.woow-agent-defaults.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "tenant switched to pi before upgrade → old agent ownership cleared" \
  "$(python3 -c 'import json,sys; print("agentId" in json.load(open(sys.argv[1])))' "$D/data/.woow-agent-defaults.json")" False
run >/dev/null
t "tenant's pi survives key removal after upgrade" "$(agent)" pi
new_case from-0510-rollback
printf '%s' '{"agentId":"opencode"}' > "$D/data/app-config.json"
printf '%s' '{"agentId":"opencode"}' > "$D/data/.woow-agent-defaults.json"
run OPENROUTER_API_KEY="$KEY_OR" OD_DEFAULT_AGENT=opencode >/dev/null
t "defaultAgent=opencode keeps opencode (per-service rollback)" "$(agent)" opencode
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "back to auto → pi" "$(agent)" pi
run OPENROUTER_API_KEY="$KEY_OR" OD_DEFAULT_AGENT=opencode >/dev/null
t "defaultAgent=opencode after pi → opencode again" "$(agent)" opencode

echo "== existing instance (upgrade from 0.3.0): unsigned claude replaced, data kept"
new_case upgrade
printf '%s' '{"agentId":"claude","designSystemId":"default","installationId":"abc"}' > "$D/data/app-config.json"
mkdir -p "$D/home/.config/opencode"
printf '%s\n' '{' '  "$schema": "https://opencode.ai/config.json"' '}' > "$D/home/.config/opencode/opencode.jsonc"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "claude without key / login → pi" "$(agent)" pi
t "other app-config keys kept" "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["installationId"], d["designSystemId"], d.get("onboardingCompleted"))' "$D/data/app-config.json")" "abc default None"
t "OpenCode's trivial opencode.jsonc taken over" "$(ocmodel)" "$MODEL"

echo "== claude when it can run, nothing without keys"
new_case login
mkdir -p "$D/home/.claude"; echo '{}' > "$D/home/.claude/.credentials.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "claude login on od-home → claude" "$(agent)" claude
new_case anthropic
run ANTHROPIC_API_KEY="$KEY_AN" >/dev/null
t "only an Anthropic key → claude" "$(agent)" claude
t "no OpenRouter key → no openrouter model pinned" "$(ocmodel)" "<none>"
t "no OpenRouter key → no Pi settings file written" "$(pimodel)" "<nofile>"
new_case nokeys
run >/dev/null
t "no key, no login → app-config untouched" "$(agent)" "<none>"
new_case keep
run OPENROUTER_API_KEY="$KEY_OR" OD_DEFAULT_AGENT=keep >/dev/null
t "defaultAgent=keep → app-config untouched" "$(agent)" "<none>"
new_case forced
run OD_DEFAULT_AGENT=opencode >/dev/null
t "defaultAgent=opencode forced" "$(agent)" opencode
new_case forced-pi
run OD_DEFAULT_AGENT=pi >/dev/null
t "defaultAgent=pi forced" "$(agent)" pi

echo "== a Pi login counts as \"Pi can run\""
new_case pi-login
mkdir -p "$D/home/.pi/agent"; echo '{"openai-codex":{"type":"oauth"}}' > "$D/home/.pi/agent/auth.json"
run >/dev/null
t "Pi login, no key → pi" "$(agent)" pi
t "Pi login, no key → no openrouter pin" "$(pimodel)" "<nofile>"
new_case pi-login-empty
mkdir -p "$D/home/.pi/agent"; echo '{}' > "$D/home/.pi/agent/auth.json"
run >/dev/null
t "the empty auth.json Pi creates itself is not a login" "$(agent)" "<none>"
new_case pi-login-broken
mkdir -p "$D/home/.pi/agent"; echo '{broken' > "$D/home/.pi/agent/auth.json"
t "unreadable auth.json → exit 0" "$(run)" 0
t "unreadable auth.json is not a login" "$(agent)" "<none>"
new_case pi-login-and-claude
mkdir -p "$D/home/.pi/agent" "$D/home/.claude"; echo '{"x":{"type":"oauth"}}' > "$D/home/.pi/agent/auth.json"; echo '{}' > "$D/home/.claude/.credentials.json"
run >/dev/null
t "claude login wins over a Pi login" "$(agent)" claude

echo "== tenant model pins identical to the chart's, without chart state"
new_case matching-models
mkdir -p "$D/home/.config/opencode" "$D/home/.pi/agent"
cp "$TMP/managed.jsonc" "$D/home/.config/opencode/opencode.jsonc"
cp "$TMP/managed-pi.json" "$(PI_SET)"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
run OPENROUTER_API_KEY="$KEY_OR" OD_OPENCODE_MODEL=openrouter/google/gemini-2.5-flash \
  OD_PI_MODEL=openrouter/google/gemini-2.5-flash >/dev/null
t "tenant's OpenCode model survives a chart model change" "$(ocmodel)" "$MODEL"
t "tenant's Pi model survives a chart model change" "$(pimodel)" "$MODEL"
run >/dev/null
t "tenant's OpenCode model survives key removal" "$(ocmodel)" "$MODEL"
t "tenant's Pi model survives key removal" "$(pimodel)" "$MODEL"

echo "== opencode.jsonc ownership"
new_case tenant-oc
mkdir -p "$D/home/.config/opencode"
printf '%s\n' '{' '  // my model' '  "$schema": "https://opencode.ai/config.json",' '  "model": "openrouter/x/y",' '}' > "$D/home/.config/opencode/opencode.jsonc"
cp "$D/home/.config/opencode/opencode.jsonc" "$TMP/tenant.jsonc"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "tenant-edited opencode.jsonc untouched" "$(cmp -s "$TMP/tenant.jsonc" "$D/home/.config/opencode/opencode.jsonc" && echo same)" same
new_case other-file
mkdir -p "$D/home/.config/opencode"; echo '{"model":"openrouter/a/b"}' > "$D/home/.config/opencode/opencode.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "model in opencode.json wins (managed file has none)" "$(ocmodel)" "<none>"
new_case follow
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
run OPENROUTER_API_KEY="$KEY_OR" OD_OPENCODE_MODEL=openrouter/google/gemini-2.5-flash >/dev/null
t "managed file follows a model change" "$(ocmodel)" openrouter/google/gemini-2.5-flash
run >/dev/null
t "OpenRouter key removed → managed model dropped" "$(ocmodel)" "<none>"

echo "== Pi settings.json ownership (per key)"
new_case pi-tenant
pifile '{"defaultProvider":"anthropic","defaultModel":"claude-sonnet-4-5","theme":"dark"}'
cp "$(PI_SET)" "$TMP/pi-tenant.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "a pair set by the tenant is untouched" "$(cmp -s "$TMP/pi-tenant.json" "$(PI_SET)" && echo same)" same
new_case pi-half
pifile '{"defaultModel":"my-model"}'
cp "$(PI_SET)" "$TMP/pi-half.json"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "half a pair counts as the tenant's" "$(cmp -s "$TMP/pi-half.json" "$(PI_SET)" && echo same)" same
new_case pi-other-keys
pifile '{"theme":"dark","packages":["npm:x"],"compaction":{"enabled":true}}'
chmod 0600 "$(PI_SET)"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "pin added next to Pi's own keys" "$(pimodel)" "$MODEL"
t "Pi's own keys kept" "$(pikey theme)|$(pikey packages)|$(pikey compaction)" '"dark"|["npm:x"]|{"enabled": true}'
t "file mode kept" "$(stat -c %a "$(PI_SET)")" 600
run OPENROUTER_API_KEY="$KEY_OR" OD_PI_MODEL=openrouter/google/gemini-2.5-flash >/dev/null
t "managed pair follows a model change" "$(pimodel)" openrouter/google/gemini-2.5-flash
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["defaultModel"]="picked/in-pi"; json.dump(d, open(p,"w"))' "$(PI_SET)"
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "a model picked inside Pi afterwards is kept" "$(pimodel)" openrouter/picked/in-pi
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "…and stays the tenant's on later starts" "$(pimodel)|$(loglines)" "openrouter/picked/in-pi|1"
new_case pi-unpin
pifile '{"theme":"dark"}'
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
run >/dev/null
t "key removed → pair removed, other keys kept" "$(pimodel)|$(pikey theme)" '<none>|"dark"'
new_case pi-empty-value
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
run OPENROUTER_API_KEY="$KEY_OR" OD_PI_MODEL= >/dev/null
t "piModel emptied → the chart's pin is removed" "$(pimodel)" "<none>"
new_case pi-anthropic
run ANTHROPIC_API_KEY="$KEY_AN" OD_PI_MODEL=anthropic/claude-sonnet-4-5 >/dev/null
t "an anthropic/… pin needs the Anthropic key (set)" "$(pimodel)" anthropic/claude-sonnet-4-5
new_case pi-anthropic-nokey
run OPENROUTER_API_KEY="$KEY_OR" OD_PI_MODEL=anthropic/claude-sonnet-4-5 >/dev/null
t "an anthropic/… pin needs the Anthropic key (unset)" "$(pimodel)" "<nofile>"
new_case pi-other-provider
run OD_PI_MODEL=litellm/gpt-5-mini >/dev/null
t "another provider is written as the operator typed it" "$(pimodel)" litellm/gpt-5-mini
new_case pi-broken
pifile '{broken'
t "invalid Pi settings.json → exit 0" "$(run OPENROUTER_API_KEY="$KEY_OR")" 0
t "invalid Pi settings.json left alone" "$(cat "$(PI_SET)")" '{broken'
t "…and the default agent is still set" "$(agent)" pi
new_case pi-array
pifile '[1,2]'
run OPENROUTER_API_KEY="$KEY_OR" >/dev/null
t "a settings.json that is not an object is left alone" "$(cat "$(PI_SET)")" '[1,2]'

echo "== broken input"
new_case broken
echo '{not json' > "$D/data/app-config.json"
t "invalid app-config.json → exit 0" "$(run OPENROUTER_API_KEY="$KEY_OR")" 0
t "invalid app-config.json left alone" "$(cat "$D/data/app-config.json")" '{not json'
new_case readonly
chmod 0555 "$D/data"
t "unwritable data dir → still exit 0" "$(run OPENROUTER_API_KEY="$KEY_OR")" 0
chmod 0755 "$D/data"

# ── render contract ─────────────────────────────────────────────────────────────
if ! command -v yq >/dev/null 2>&1; then echo "SKIP (agent-defaults render): yq (mikefarah) required"; exit $rc; fi
echo "== render"
R="$TMP/r.yaml"
$HELM template t "$CHART_DIR" > "$R" 2>"$R.err" || { cat "$R.err"; exit 1; }
IC='select(.kind == "StatefulSet") | .spec.template.spec.initContainers[] | select(.name == "agent-defaults")'
ic() { yq "$IC" "$1" > "$TMP/ic.yaml"; }
envv() { ic "$2"; yq ".env[] | select(.name == \"$1\") | (.value // .valueFrom.secretKeyRef.key)" "$TMP/ic.yaml"; }
icq() { ic "$2"; yq "$1" "$TMP/ic.yaml"; }
t "initContainer uses the daemon image" "$(icq .image "$R")" "jcr-prod.woowtech.io/woow-paas-docker-local/open-design:$(yq '.appVersion' "$CHART_DIR/Chart.yaml")"
t "runs the chart's script" "$(icq '.command | join(" ")' "$R")" "python3 /etc/od-agent-defaults/agent-defaults.py"
t "hardened: runAsNonRoot uid 1001" "$(icq '[.securityContext.runAsNonRoot, .securityContext.runAsUser, .securityContext.allowPrivilegeEscalation] | join(",")' "$R")" "true,1001,false"
t "mounts od-data, od-home and the script" "$(icq '[.volumeMounts[].mountPath] | join(",")' "$R")" "/app/.od,/home/opendesign,/etc/od-agent-defaults"
t "env OD_OPENCODE_MODEL default" "$(envv OD_OPENCODE_MODEL "$R")" "$MODEL"
t "env OD_PI_MODEL default" "$(envv OD_PI_MODEL "$R")" "$MODEL"
t "env OD_DEFAULT_AGENT default" "$(envv OD_DEFAULT_AGENT "$R")" auto
t "keys from the Secret (optional)" "$(icq '[.env[] | select(.valueFrom) | .valueFrom.secretKeyRef.optional] | join(",")' "$R")" "true,true"
t "requests+limits incl. ephemeral-storage" "$(icq '[(.resources.requests | has("ephemeral-storage")), (.resources.limits | has("ephemeral-storage")), (.resources.limits | has("cpu"))] | join(",")' "$R")" "true,true,true"
t "script ConfigMap = files/agent-defaults.py" "$(yq 'select(.kind == "ConfigMap" and .metadata.name == "t-open-design-agent-defaults") | .data."agent-defaults.py"' "$R" | python3 -c 'import sys; print("same" if sys.stdin.read().rstrip() == open(sys.argv[1]).read().rstrip() else "differs")' "$SCRIPT")" same
t "pod rolls when the script changes" "$(yq 'select(.kind == "StatefulSet") | .spec.template.metadata.annotations | has("checksum/agent-defaults")' "$R")" true
$HELM template t "$CHART_DIR" --set agentDefaults.opencodeModel=openrouter/google/gemini-2.5-flash --set agentDefaults.defaultAgent=claude > "$R" 2>/dev/null
t "opencodeModel override" "$(envv OD_OPENCODE_MODEL "$R")" openrouter/google/gemini-2.5-flash
t "defaultAgent override" "$(envv OD_DEFAULT_AGENT "$R")" claude
$HELM template t "$CHART_DIR" --set agentDefaults.piModel=openrouter/google/gemini-2.5-flash --set agentDefaults.defaultAgent=pi > "$R" 2>/dev/null
t "piModel override" "$(envv OD_PI_MODEL "$R")" openrouter/google/gemini-2.5-flash
t "defaultAgent=pi accepted" "$(envv OD_DEFAULT_AGENT "$R")" pi
$HELM template t "$CHART_DIR" --set-string agentDefaults.piModel= > "$R" 2>/dev/null
t "piModel empty → no pin" "$(envv OD_PI_MODEL "$R")" ""
# Pi's own catalogue has ids that start with "~" (OpenRouter aliases) or "@" (Cloudflare).
for good_v in 'openrouter/~anthropic/claude-sonnet-latest' 'cloudflare-workers-ai/@cf/meta/llama-3.3-70b-instruct-fp8-fast'; do
  $HELM template t "$CHART_DIR" --set-string "agentDefaults.piModel=$good_v" > "$R" 2>/dev/null
  t "piModel accepts $good_v" "$(envv OD_PI_MODEL "$R")" "$good_v"
done
$HELM template t "$CHART_DIR" --set agentDefaults.enabled=false > "$R" 2>/dev/null
t "enabled=false: no initContainer" "$(yq "$IC | .name" "$R" | grep -c agent-defaults)" 0
# the ConfigMap is shared with the prune-runs initContainer (0.5.1): it stays while that one is on
t "enabled=false, prune-runs on: ConfigMap stays (shared)" "$(yq '[select(.kind == "ConfigMap" and .metadata.name == "t-open-design-agent-defaults")] | length' "$R" | grep -c '^1$')" 1
$HELM template t "$CHART_DIR" --set agentDefaults.enabled=false --set runsPrune.enabled=false > "$R" 2>/dev/null
t "both off: no ConfigMap" "$(yq '[select(.kind == "ConfigMap" and .metadata.name == "t-open-design-agent-defaults")] | length' "$R" | grep -c '^1$')" 0
t "both off: no script volume" "$(yq 'select(.kind == "StatefulSet") | [.spec.template.spec.volumes[].name] | contains(["agent-defaults"])' "$R" | grep -c '^true$')" 0
for bad_v in "agentDefaults.opencodeModel=gpt 5" "agentDefaults.defaultAgent=Claude!" "agentDefaults.piModel=gpt-5-mini" "agentDefaults.piModel=openrouter/gpt 5" "agentDefaults.piModel=~openrouter/gpt-5" "agentDefaults.piModel=openrouter/-gpt-5"; do
  if $HELM template t "$CHART_DIR" --set-string "$bad_v" >/dev/null 2>&1; then bad "render must fail: $bad_v"; else ok "rejects $bad_v"; fi
done

# NOTES name the agent a new instance starts with. helm prints NOTES only for an install,
# and an install — even --dry-run=client — first asks an API server for its version and
# API groups. Without one there is nothing to check here.
echo "== NOTES"
N="$TMP/notes.txt"
notes() { "$HELM" install t "$CHART_DIR" --dry-run=client --disable-openapi-validation --namespace paas-ws-test --set auth.openrouterApiKey=notes-test "$@" > "$N" 2>&1; }
if notes && grep -q '^NOTES:' "$N"; then
  t "NOTES: Pi with the pinned model" "$(grep -c 'Default agent: Pi with openrouter/openai/gpt-5-mini ' "$N")" 1
  notes --set-string agentDefaults.piModel=
  t "NOTES: no pin → Pi's own default model" "$(grep -c "Default agent: Pi with Pi's own default model " "$N")" 1
  notes --set agentDefaults.defaultAgent=opencode
  t "NOTES: defaultAgent=opencode → OpenCode and its model" "$(grep -c 'Default agent: OpenCode with openrouter/openai/gpt-5-mini ' "$N")" 1
  notes --set agentDefaults.defaultAgent=claude
  t "NOTES: any other agent → no default-agent line" "$(grep -c 'Default agent:' "$N")" 0
else
  echo "  SKIP NOTES (helm install --dry-run found no API server)"
fi

[ $rc -eq 0 ] && echo "PASS (agent-defaults)" || echo "FAIL (agent-defaults)"
exit $rc
