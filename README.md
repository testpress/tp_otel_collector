# tp_otel_collector

This repo ships the OpenTelemetry Collector config and pinned image for Testpress. Applications instrumented with `tp_trace` send OTLP telemetry to a running Collector.

## Install on a server

Requires Docker and Git. The repo is public, so HTTPS needs no token. Use one tag for the installer and bundle.

Download the installer for the pinned release:

```bash
TAG="v0.2.0"
BASE_URL="https://raw.githubusercontent.com/testpress/tp_otel_collector/${TAG}"

sudo install -d -m 0755 /etc/otel-collector
curl -fsSL "${BASE_URL}/install.sh" -o /tmp/tp-otel-collector-install.sh
chmod +x /tmp/tp-otel-collector-install.sh
```

Create the host-owned env file once, then replace the example backend addresses before installing:

```bash
if [ ! -f /etc/otel-collector/collector.env ]; then
  sudo curl -fsSL "${BASE_URL}/collector.env.example" -o /etc/otel-collector/collector.env
  sudo chmod 600 /etc/otel-collector/collector.env
fi
# Edit /etc/otel-collector/collector.env now. Set:
#   OTEL_COLLECTOR_TEMPO_ENDPOINT
#   OTEL_COLLECTOR_PROMETHEUS_REMOTE_WRITE_ENDPOINT
# to real hosts before continuing.
```

Install or upgrade:

```bash
sudo /tmp/tp-otel-collector-install.sh \
  --release "$TAG" \
  --env-file /etc/otel-collector/collector.env
```

For an app on the same host:

```bash
export TP_TRACE_ENDPOINT=http://127.0.0.1:4318
```

To upgrade, change `TAG` and rerun download plus install with the same env file. The installer validates config with the pinned image before replacing the Collector.

## Enable Gunicorn metrics

Set `OTEL_COLLECTOR_PROJECT_NAME` and `OTEL_COLLECTOR_CLUSTER_NAME` in `/etc/otel-collector/collector.env`, then install with `--enable-gunicorn`:

```bash
sudo /tmp/tp-otel-collector-install.sh \
  --release "$TAG" \
  --env-file /etc/otel-collector/collector.env \
  --enable-gunicorn
```

The flag enables the bundled StatsD receiver. Gunicorn must send metrics to it (default: `127.0.0.1:8125` on the same host).

## Use Ansible

For a project that already uses Ansible, add the role dependency:

```yaml
# requirements.yml
roles:
  - name: tp_otel_collector
    src: https://github.com/testpress/tp_otel_collector.git
    scm: git
    version: v0.2.0
```

```bash
ansible-galaxy role install -r requirements.yml -p roles
```

Minimal role invocation:

```yaml
- hosts: collectors
  become: true
  roles:
    - role: tp_otel_collector
      vars:
        otel_collector_tempo_endpoint: "tempo.internal:4317"
        otel_collector_prometheus_remote_write_endpoint: "http://prometheus.internal:9090/api/v1/write"
```

See [docs/ansible.md](docs/ansible.md) for inventory variables, check mode, validation, and rollback. Config/image pin live in `ansible/roles/tp_otel_collector/files/`; root paths link there.
