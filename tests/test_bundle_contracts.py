"""Contract tests for the tp_otel_collector bundle."""

import os
from pathlib import Path
import re
import subprocess

import yaml

ROOT = Path(__file__).resolve().parents[1]


def _load_yaml_with_env_defaults(path: Path) -> dict:
    text = path.read_text()
    expanded = re.sub(
        r"\$\{env:([A-Z0-9_]+)(?::-([^}]*))?\}",
        lambda m: m.group(2) if m.group(2) is not None else "test-required",
        text,
    )
    return yaml.safe_load(expanded)


def test_release_manifest_pins_contrib_image_and_base_mount():
    release = yaml.safe_load((ROOT / "release.yaml").read_text())
    svc = release["services"]["otel-collector"]
    image = svc["image"]
    assert image.startswith("otel/opentelemetry-collector-contrib:")
    assert not image.endswith(":latest")
    assert svc["command"] == ["--config=/etc/otel-collector/base.yaml"]
    assert "./base.yaml:/etc/otel-collector/base.yaml:ro" in svc["volumes"]


def test_base_spanmetrics_pipeline_filters_and_redaction():
    cfg = _load_yaml_with_env_defaults(ROOT / "base.yaml")
    pipelines = cfg["service"]["pipelines"]

    metrics = pipelines["traces/spanmetrics"]
    assert metrics["receivers"] == ["otlp"]
    assert metrics["exporters"] == ["routing/spanmetrics"]
    assert metrics["processors"] == [
        "memory_limiter",
        "resource/drop_metric_institute",
        "filter/spanmetrics_drop_internal",
    ]

    assert pipelines["traces/spanmetrics_sql"]["receivers"] == ["routing/spanmetrics"]
    assert pipelines["traces/spanmetrics_sql"]["exporters"] == ["spanmetrics"]
    assert pipelines["traces/spanmetrics_sql"]["processors"] == [
        "transform/sql_add_probe",
        "redaction/sql",
        "transform/sql_check_probe",
        "resource/drop_ephemeral",
        "transform/spanmetrics_route",
        "transform/spanmetrics_sanitize",
        "batch",
    ]

    assert pipelines["traces/spanmetrics_non_sql"]["receivers"] == ["routing/spanmetrics"]
    assert pipelines["traces/spanmetrics_non_sql"]["exporters"] == ["spanmetrics"]
    assert pipelines["traces/spanmetrics_non_sql"]["processors"] == [
        "resource/drop_ephemeral",
        "transform/spanmetrics_route",
        "transform/spanmetrics_sanitize",
        "batch",
    ]

    routing = cfg["connectors"]["routing/spanmetrics"]
    assert routing["default_pipelines"] == ["traces/spanmetrics_non_sql"]
    assert routing["table"][0]["pipelines"] == ["traces/spanmetrics_sql"]
    route_condition = routing["table"][0]["condition"]
    for key in ("db.query.text", "db.query", "db.statement", "db.statement.full", "db.statement.fingerprint"):
        assert f'span.attributes["{key}"] != nil' in route_condition
    assert '(scope.name == "tp_trace.postgres" and span.name == "db.query")' in route_condition

    assert pipelines["traces"]["processors"] == [
        "memory_limiter",
        "filter/drop_unsampled",
        "transform/sql_add_probe",
        "redaction/sql",
        "transform/sql_check_probe",
        "resource/drop_ephemeral",
        "groupbyattrs/service",
        "transform/tempo_service_name",
        "batch",
    ]
    assert cfg["processors"]["groupbyattrs/service"]["keys"] == ["normalized.service"]
    assert pipelines["traces"]["exporters"] == ["otlp/tempo"]

    assert cfg["processors"]["transform/sql_add_probe"]["error_mode"] == "propagate"
    assert cfg["processors"]["transform/sql_check_probe"]["error_mode"] == "propagate"
    assert cfg["processors"]["redaction/sql"]["db_sanitizer"]["sql"]["enabled"] is True
    assert "db.query.text" in cfg["processors"]["redaction/sql"]["db_sanitizer"]["sql"]["attributes"]
    assert "tail_sampling" not in cfg["processors"]

    assert cfg["processors"]["filter/drop_unsampled"]["trace_conditions"] == [
        'span.attributes["tp_trace.sampled"] == nil or not IsBool(span.attributes["tp_trace.sampled"]) or span.attributes["tp_trace.sampled"] != true',
    ]
    assert cfg["processors"]["filter/spanmetrics_drop_internal"]["trace_conditions"] == [
        "span.kind == SPAN_KIND_INTERNAL",
    ]

    connector = cfg["connectors"]["spanmetrics"]
    assert connector["namespace"] == "apm"
    assert connector["aggregation_temporality"] == "AGGREGATION_TEMPORALITY_CUMULATIVE"
    assert connector["histogram"]["unit"] == "ms"
    assert connector["histogram"]["explicit"]["buckets"] == [
        "5ms", "25ms", "100ms", "250ms", "500ms", "1s", "2.5s", "5s",
    ]
    assert connector["metrics_expiration"] == connector["series_expiration"] == "5m"
    assert connector["aggregation_cardinality_limit"] == 5000
    assert "span.name" in connector["exclude_dimensions"]
    dim_names = [d["name"] for d in connector["dimensions"]]
    assert dim_names == [
        "http.method",
        "http.status_code",
        "http.route",
        "db.system",
        "db.operation",
        "db.instance",
        "db.connection.pool",
        "error",
        "normalized.service",
        "normalized.operation",
    ]
    assert "institute" not in dim_names


def test_base_metrics_pipeline_preserves_worker_streams_and_drops_institute():
    cfg = _load_yaml_with_env_defaults(ROOT / "base.yaml")
    pipelines = cfg["service"]["pipelines"]

    assert "resource/drop_metric_institute" not in pipelines["traces"]["processors"]
    assert "resource/drop_metric_institute" in pipelines["metrics"]["processors"]

    processors = pipelines["metrics"]["processors"]
    assert processors.index("memory_limiter") < processors.index("deltatocumulative") < processors.index("batch")
    assert cfg["processors"]["deltatocumulative"] == {"max_stale": "5m", "max_streams": 50000}
    assert not any(name.startswith("transform/") for name in processors)

    dropped_keys = [attr["key"] for attr in cfg["processors"]["resource/drop_ephemeral"]["attributes"]]
    for sdk_key in ("service.instance.id", "process.pid", "worker_id", "telemetry.sdk.version", "telemetry.sdk.language", "telemetry.sdk.name"):
        assert sdk_key in dropped_keys

    for name in ("prometheusremotewrite", "prometheusremotewrite/internal"):
        assert cfg["exporters"][name]["remote_write_queue"] == {
            "enabled": True,
            "queue_size": 1000,
            "num_consumers": 1,
        }


def test_gunicorn_fragment_preserves_statsd_mapping_and_labels():
    raw_text = (ROOT / "integrations/gunicorn.yaml").read_text()
    assert "${env:OTEL_COLLECTOR_CLUSTER_NAME}" in raw_text
    assert "${env:OTEL_COLLECTOR_PROJECT_NAME}" in raw_text

    cfg = _load_yaml_with_env_defaults(ROOT / "integrations/gunicorn.yaml")
    statsd = cfg["receivers"]["statsd/gunicorn"]
    assert statsd["aggregation_interval"] == "5s"
    assert statsd["is_monotonic_counter"] is True
    assert statsd["timer_histogram_mapping"] == [
        {
            "statsd_type": "timing",
            "observer_type": "histogram",
            "histogram": {"max_size": 50},
        }
    ]

    attrs = cfg["processors"]["resource/gunicorn_labels"]["attributes"]
    assert {a["key"] for a in attrs} == {"cluster_name", "project_name"}

    exporter = cfg["exporters"]["prometheusremotewrite/gunicorn"]
    assert exporter["resource_to_telemetry_conversion"] == {"enabled": True}
    assert exporter["external_labels"]["job"] == "gunicorn"

    pipeline = cfg["service"]["pipelines"]["metrics/gunicorn"]
    assert pipeline["receivers"] == ["statsd/gunicorn"]
    assert pipeline["processors"] == [
        "memory_limiter",
        "resource/drop_ephemeral",
        "resource/gunicorn_labels",
        "deltatocumulative/gunicorn",
        "batch",
    ]
    assert pipeline["exporters"] == ["prometheusremotewrite/gunicorn"]


def test_install_script_syntax_and_default_repo():
    script = ROOT / "install.sh"
    assert not (ROOT / "bootstrap.sh").exists()
    assert os.access(script, os.X_OK)
    res = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
    assert res.returncode == 0, res.stderr
    help_res = subprocess.run([str(script), "--help"], capture_output=True, text=True)
    assert help_res.returncode == 0, help_res.stderr
    assert "Usage:" in help_res.stdout and "install.sh" in help_res.stdout
    text = script.read_text()
    assert 'DEFAULT_REPO="https://github.com/testpress/tp_otel_collector.git"' in text
    assert "default: https://github.com/testpress/tp_otel_collector.git" in help_res.stdout


def test_ansible_role_uses_bundled_release_files():
    role = ROOT / "ansible" / "roles" / "tp_otel_collector"
    for rel in [
        "defaults/main.yml",
        "meta/main.yml",
        "tasks/main.yml",
        "tasks/validate.yml",
        "tasks/install.yml",
        "tasks/configure.yml",
        "tasks/verify.yml",
        "templates/collector.env.j2",
    ]:
        assert (role / rel).is_file(), rel

    # Config/image pin have one canonical copy; root paths link there.
    for name in ["base.yaml", "release.yaml", "integrations/gunicorn.yaml"]:
        canon = role / "files" / name
        assert canon.exists(), canon
    assert (ROOT / "base.yaml").resolve() == (role / "files" / "base.yaml").resolve()
    assert (ROOT / "release.yaml").resolve() == (role / "files" / "release.yaml").resolve()
    # The installer is copied so raw URLs work.
    assert (role / "files" / "install.sh").is_file()
    assert (ROOT / "install.sh").read_bytes() == (role / "files" / "install.sh").read_bytes()

    defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
    assert defaults["otel_collector_gunicorn_enabled"] is False
    assert defaults["otel_collector_config_dir"] == "/etc/otel-collector"
    assert defaults["otel_collector_env_file"] == "{{ otel_collector_config_dir }}/collector.env"
    # No fetch vars: the role uses its bundled files.
    assert "otel_collector_bundle_repo" not in defaults
    assert "otel_collector_bundle_ref" not in defaults

    configure = (role / "tasks/configure.yml").read_text()
    assert "role_path" in configure
    assert "git " not in configure
    assert "install.sh" in configure
    assert "--bundle-dir" not in configure
    assert "--enable-gunicorn" in configure
    assert "collector.env.bak" in configure  # env rollback on failed apply
    assert "otel_collector_file_owner" in configure

    template = (role / "templates/collector.env.j2").read_text()
    assert "OTEL_COLLECTOR_TEMPO_ENDPOINT" in template
    assert "OTEL_COLLECTOR_PROMETHEUS_REMOTE_WRITE_ENDPOINT" in template
    assert "OTEL_COLLECTOR_CLUSTER_NAME" in template
    assert "otel_collector_gunicorn_enabled" in template


def test_role_supports_testpress_ansible_and_probe_bindings():
    role = ROOT / "ansible" / "roles" / "tp_otel_collector"

    meta = yaml.safe_load((role / "meta/main.yml").read_text())
    assert meta["galaxy_info"]["min_ansible_version"] == "2.13"

    validate = (role / "tasks/validate.yml").read_text()
    assert "otel_collector_network_mode == 'host'" in validate
    assert "otel_collector_internal_metrics_bind" in validate

    verify = (role / "tasks/verify.yml").read_text()
    assert 'url: "{{ otel_collector_metrics_probe_url }}"' in verify
    assert "otel_collector_internal_metrics_bind" in verify
    assert "http://127.0.0.1:{{ otel_collector_internal_metrics_port }}/metrics" not in verify


def test_readme_uses_published_tag_and_separate_steps():
    role = ROOT / "ansible" / "roles" / "tp_otel_collector"
    requirements = yaml.safe_load((role / "requirements.yml").read_text())
    tag = requirements["roles"][0]["version"]

    readme = (ROOT / "README.md").read_text()
    assert f'TAG="{tag}"' in readme
    assert f"version: {tag}" in readme
    assert "<RELEASE_TAG>" not in readme
    assert "| sudo bash" not in readme

    ansible_doc = (ROOT / "docs" / "ansible.md").read_text()
    assert f"version: {tag}" in ansible_doc
