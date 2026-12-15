# AGENTS.md

## Project

`tp_otel_collector` owns the versioned OpenTelemetry Collector configuration bundle, pinned `otel/opentelemetry-collector-contrib` image manifest (`release.yaml`), optional integrations (`integrations/`), and standalone installer (`install.sh`).

## Boundaries

- Keep this repository independent of `tp_trace` (never pin a `tp_trace` Git revision) and independent of backend service Compose definitions (Tempo, Prometheus, Grafana live in `testpress/observability-infra`).
- Preserve existing metric names, labels, units, histogram buckets, SQL redaction fail-closed probes, `filter/drop_unsampled` sampling rules, and pipeline ordering unless explicitly changing a compatibility contract.
- Keep `integrations/gunicorn.yaml` opt-in (`--enable-gunicorn` in `install.sh`, or second `--config` flag) and never bake host secrets into repository files.
- Always update `release.yaml` and Collector YAML configs together when upgrading `otel/opentelemetry-collector-contrib`.

## Validation before handoff

```bash
bash -n install.sh
python3 -m pytest -q -p no:libtmux -p no:libtmux.pytest_plugin tests/
diff -q install.sh ansible/roles/tp_otel_collector/files/install.sh
IMAGE="$(sed -n 's/^[[:space:]]*image:[[:space:]]*//p' release.yaml | head -n 1)"
docker run --rm -v "$PWD/base.yaml:/etc/otel-collector/base.yaml:ro" "$IMAGE" validate --config=/etc/otel-collector/base.yaml
docker run --rm -e OTEL_COLLECTOR_CLUSTER_NAME=validate -e OTEL_COLLECTOR_PROJECT_NAME=validate \
  -v "$PWD/base.yaml:/etc/otel-collector/base.yaml:ro" \
  -v "$PWD/integrations/gunicorn.yaml:/etc/otel-collector/integrations/gunicorn.yaml:ro" \
  "$IMAGE" validate --config=/etc/otel-collector/base.yaml --config=/etc/otel-collector/integrations/gunicorn.yaml
```

`install.sh` installs from a release checkout or fetches a tagged release with `--release` (including stdin). Do not reintroduce `--bundle-dir`. Root config paths link to `ansible/roles/tp_otel_collector/files/`; keep both installer copies in sync.
