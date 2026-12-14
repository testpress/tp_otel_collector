# Testpress OpenTelemetry Collector

`tp_otel_collector` packages the OpenTelemetry Collector configuration used by Testpress. Each release includes the upstream Collector image pin, the base configuration for traces and metrics, and optional integrations such as Gunicorn.

Applications instrumented with `tp_trace` send telemetry to the Collector over OTLP. The SDK and Collector have independent releases.

## Install on a Docker host

Download or check out the Collector release you want to install. From that release checkout:

```bash
cp collector/collector.env.example collector.env
# Edit collector.env with the Tempo and Prometheus endpoints for this host.
./collector/bootstrap.sh --bundle-dir ./collector --env-file ./collector.env
```

The installer validates the selected config with the pinned image before replacing a running Collector. Keep credentials in the host-owned settings file.

Point the application at the Collector’s OTLP endpoint. For an application running on the same host with the default listener:

```bash
export TP_TRACE_ENDPOINT=http://127.0.0.1:4318
```

## Enable Gunicorn metrics

Add `--enable-gunicorn` to the install command to load the optional StatsD pipeline:

```bash
./collector/bootstrap.sh \
  --bundle-dir ./collector \
  --env-file ./collector.env \
  --enable-gunicorn
```

Set `OTEL_COLLECTOR_PROJECT_NAME` and `OTEL_COLLECTOR_CLUSTER_NAME` in `collector.env`. Configure Gunicorn to send StatsD to the Collector’s listener, typically `127.0.0.1:8125` when both run on the same host.

## Install with Ansible

In your existing Ansible role, pin a `tp_otel_collector` release and fetch it on the Ansible runner. Copy `collector/base.yaml` to the host, pass host settings from inventory, and run the image from `collector/release.yaml`.

For Gunicorn hosts, also load `collector/integrations/gunicorn.yaml`. Validate the selected config before replacing the running Collector.

In Testpress, use the existing `otel-collector` role and keep `gunicorn_statsd_host` as the opt-in. To roll back, restore the previous release pin and redeploy.

## Use the Collector with Testpress

| Environment | Where the release is selected |
| --- | --- |
| Local development | The local Compose stack in [testpress/observability](https://github.com/testpress/observability) selects the Collector release. |
| Testpress servers | Testpress Ansible selects the release and supplies endpoints, host settings, and optional integrations from inventory. |
| Standalone Docker host | The operator selects a release and runs `bootstrap.sh`. |

Tempo, Prometheus, Grafana, and their deployment configuration live in [testpress/observability](https://github.com/testpress/observability).

## Maintain SDK compatibility

[`tp_trace`](https://github.com/testpress/tp_trace) owns the telemetry it emits. This repo owns how the Collector processes it, including SQL redaction, trace filtering, and span-derived metrics. Use representative SDK payloads to verify what reaches Tempo and Prometheus.

If an SDK change affects a field used by the Collector, release Collector support for both forms first. Then roll out the SDK change. Keep the old form supported while older SDKs are deployed.

## Release a Collector update

Update the image pin in `collector/release.yaml` alongside any config changes it requires. Validate the base config with the pinned image, repeat with Gunicorn enabled, and verify traces and metrics reach storage before tagging a release.
