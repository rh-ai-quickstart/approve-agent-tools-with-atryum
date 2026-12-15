"""Offline checks for the gateway defaults. Run with python3 tests/test_gateway.py."""

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


CHART = Path(__file__).resolve().parents[1] / "chart"


def gateway_class(name, accepted="True", controller="openshift.io/gateway-controller/v1"):
    return {
        "metadata": {"name": name},
        "spec": {"controllerName": controller},
        "status": {"conditions": [{"type": "Accepted", "status": accepted}]},
    }


class GatewayTests(unittest.TestCase):
    def render(self, *flags, chart=CHART, error=None):
        result = subprocess.run(
            [
                "helm", "template", "test", str(chart), "-n", "demo",
                "--set", "model.api_key=test", *flags,
            ],
            capture_output=True,
            text=True,
        )
        if error:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(error, result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_default_and_override(self):
        for name, flags in [
            ("openshift-default", []),
            ("data-science-gateway-class", ["--set", "mcpGateway.gatewayClassName=data-science-gateway-class"]),
        ]:
            manifest = self.render(*flags)
            self.assertIn(
                'image: "validmind/atryum-finance-demo:0.2.0"\n          imagePullPolicy: IfNotPresent',
                manifest,
            )
            self.assertNotIn("kind: Route\n", manifest)
            self.assertIn(f'gatewayClassName: "{name}"', manifest)
            host = f"http://test-mcp-{name}.demo.svc.cluster.local"
            self.assertEqual(manifest.count(f"{host}:8081/mcp"), 2)
            self.assertIn(f"{host}:8080/mcp", manifest)

    def test_explicit_tag_and_digest(self):
        tag = self.render("--set", "demo.image.tag=latest")
        self.assertIn('image: "validmind/atryum-finance-demo:latest"', tag)
        digest = "sha256:" + "a" * 64
        pinned = self.render("--set", "demo.image.tag=", "--set", f"demo.image.digest={digest}")
        self.assertIn(f'image: "validmind/atryum-finance-demo@{digest}"', pinned)
        self.render("--set", "demo.image.tag=", error="Set demo.image.tag or demo.image.digest")

    def test_missing_gateway_apis_and_direct_mode(self):
        # Mimic a live cluster with core APIs but no Gateway API.
        flags = ["--api-versions", "v1/Service"]
        self.render(*flags, error="mcpGateway.enabled=false")
        direct = self.render(*flags, "--set", "mcpGateway.enabled=false")
        self.assertIn('image: "validmind/atryum-finance-demo:0.2.0"', direct)
        self.assertIn("name: ATRYUM_BASE", direct)
        self.assertIn("name: DEMO_MCP_BASE", direct)
        self.assertNotIn("name: MCP_GATEWAY_URL", direct)
        self.assertNotIn("kind: Gateway", direct)
        self.assertNotIn("kind: Route\n", direct)

    def test_route_opt_ins(self):
        flags = ["--set", "demo.route.enabled=true,atryum.route.enabled=true"]
        gateway = self.render(*flags)
        self.assertEqual(gateway.count("kind: Route\n"), 1)
        self.assertIn("kind: Route\nmetadata:\n  name: test-demos\n", gateway)

        direct = self.render(*flags, "--set", "mcpGateway.enabled=false")
        self.assertEqual(direct.count("kind: Route\n"), 2)
        self.assertIn("kind: Route\nmetadata:\n  name: test-demos\n", direct)
        self.assertIn("kind: Route\nmetadata:\n  name: test-atryum\n", direct)

    def test_class_selection(self):
        # Supply the list returned by lookup without requiring a live cluster.
        with tempfile.TemporaryDirectory() as tmp:
            templates = Path(tmp) / "templates"
            templates.mkdir()
            shutil.copy(CHART / "Chart.yaml", tmp)
            shutil.copy(CHART / "templates/_helpers.tpl", templates)
            (templates / "selection.yaml").write_text(
                'apiVersion: v1\nkind: ConfigMap\nmetadata:\n'
                '  name: {{ include "quickstart.selectGatewayClass" .Values.classes }}\n'
            )

            def select(*classes, error=None):
                return self.render(
                    "--set-json", "classes=" + json.dumps(classes), chart=tmp, error=error
                )

            default = gateway_class("openshift-default")
            lab = gateway_class("data-science-gateway-class")
            self.assertIn("name: openshift-default", select(lab, default))
            only_lab = select(
                gateway_class("openshift-default", "False"),
                lab,
                gateway_class("other", controller="example.com/other"),
            )
            self.assertIn("name: data-science-gateway-class", only_lab)
            select(error="oc get gatewayclass")
            select(lab, gateway_class("second"), error="mcpGateway.gatewayClassName")


if __name__ == "__main__":
    unittest.main()
