"""Offline mirror checks. Render the chart, or test a locally built daemon image."""

import argparse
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


def check_image(image):
    smoke = ROOT / "image/tests/byok-pi-image-smoke.mjs"
    run = ["docker", "run", "--pull=never", "--network", "none", "--user", "1001:1001",
           "--cap-drop", "ALL", "--security-opt", "no-new-privileges"]
    core = (ROOT / "image/Dockerfile.core").read_text()
    if "OD_BYOK_RUNTIME=pi" not in core or not smoke.is_file() or not smoke.stat().st_size:
        raise SystemExit("Incomplete factory sync. Expected Pi default and BYOK image smoke")

    # Use the factory's own API/provider test in fresh containers. The first run
    # must inherit the image default, so an outdated CI core fails the test.
    for overrides, args in [({}, []), (ROLLBACK, ["--rollback"])]:
        cmd = [*run, "-d", "-e", "OD_DATA_DIR=/tmp/byok-smoke"]
        for key, value in overrides.items():
            cmd.extend(["-e", f"{key}={value}"])
        cid = subprocess.check_output([*cmd, image], text=True).strip()
        try:
            subprocess.run(["docker", "exec", cid, "curl", "-fsS", "--retry", "60",
                            "--retry-connrefused", "--retry-delay", "2", "--max-time", "5",
                            "http://127.0.0.1:7457/api/health"], stdout=subprocess.DEVNULL,
                           timeout=130, check=True)
            subprocess.run(["docker", "exec", "-i", cid, "node", "--input-type=module", "-", *args],
                           input=smoke.read_bytes(), timeout=360, check=True)
        finally:
            subprocess.run(["docker", "rm", "-fv", cid], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--image", help="check this local image instead of rendering the chart")
    options = parser.parse_args()
    if options.image:
        check_image(options.image)
    else:
        check_chart()
