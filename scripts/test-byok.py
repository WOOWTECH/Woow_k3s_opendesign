"""Offline mirror checks. Render the chart with default and rollback settings."""

import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]
ROLLBACK = {
    "OD_BYOK_RUNTIME": "opencode",
    "OPENCODE_PURE": "1",
    "OPENCODE_DISABLE_AUTOUPDATE": "true",
    "OPENCODE_DISABLE_MODELS_FETCH": "true",
    "OPENCODE_DISABLE_DEFAULT_PLUGINS": "true",
}


def render(overrides, agent=None):
    cmd = ["helm", "template", "compat", str(ROOT / "chart"),
           "--show-only", "templates/configmap.yaml", "--show-only", "templates/statefulset.yaml"]
    for key, value in overrides.items():
        cmd.extend(["--set-string", f"config.extraConfig.{key}={value}"])
    if agent:
        cmd.extend(["--set-string", f"agentDefaults.defaultAgent={agent}"])
    manifest = subprocess.check_output(cmd)
    docs = json.loads(subprocess.check_output(["yq", "ea", "-o=json", "[.]", "-"], input=manifest))
    objects = {doc["kind"]: doc for doc in docs}
    config = objects["ConfigMap"]
    template = objects["StatefulSet"]["spec"]["template"]
    pod = template["spec"]
    daemon = next(c for c in pod["containers"] if c["name"] == "open-design")
    init = next(c for c in pod["initContainers"] if c["name"] == "agent-defaults")
    managed = next(e["value"] for e in init["env"] if e["name"] == "OD_DEFAULT_AGENT")
    if managed != (agent or "auto"):
        raise SystemExit("Managed agent selection changed unexpectedly")
    sources = [e.get("configMapRef", {}).get("name") for e in daemon["envFrom"]]
    if config["metadata"]["name"] not in sources:
        raise SystemExit("Daemon no longer consumes the runtime ConfigMap")
    if any(e["name"] in ROLLBACK for e in daemon.get("env", [])):
        raise SystemExit("Explicit daemon env masks the image default or ConfigMap")
    actual = {k: v for k, v in config["data"].items() if k in ROLLBACK}
    if actual != overrides:
        raise SystemExit("Unexpected runtime overrides in the ConfigMap")
    return template["metadata"]["annotations"]["checksum/config"]


def check_chart():
    default = render({})
    byok = render({"OD_BYOK_RUNTIME": "opencode"})
    offline = render(ROLLBACK)
    if len({default, byok, offline}) != 3:
        raise SystemExit("A BYOK change would not roll the daemon")
    render({}, agent="opencode")
    render(ROLLBACK, agent="opencode")
    print("Chart preserves the image default, independent overrides and offline rollback")


if __name__ == "__main__":
    check_chart()
