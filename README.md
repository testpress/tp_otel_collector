# tp_otel_collector

This repo ships the OpenTelemetry Collector config and pinned image for Testpress. Applications instrumented with `tp_trace` send OTLP telemetry to a running Collector.

## Install on a server

Requires Docker and Git. The repo is public: the raw URL needs no token and `--release` fetches the same tagged bundle over HTTPS. Keep settings in a host-owned env file.

```bash
TAG=<RELEASE_TAG>
BASE_URL="https://raw.githubusercontent.com/testpress/tp_otel_collector/${TAG}"

sudo install -d -m 0755 /etc/otel-collector
if [ ! -f /etc/otel-collector/collector.env ]; then
  curl -fsSL "${BASE_URL}/collector.env.example" | sudo tee /etc/otel-collector/collector.env >/dev/null
  sudo chmod 600 /etc/otel-collector/collector.env
  # Edit /etc/otel-collector/collector.env (Tempo/Prometheus endpoints etc.)
fi

curl -fsSL "${BASE_URL}/install.sh" | sudo bash -s -- \
  --release "$TAG" \
  --env-file /etc/otel-collector/collector.env
```

For an app on the same host:

```bash
export TP_TRACE_ENDPOINT=http://127.0.0.1:4318
```

Upgrade: rerun with a new `TAG` and the same env file. The installer validates config with the pinned image before replacing the Collector.

## Enable Gunicorn metrics

Add `--enable-gunicorn` to the install command:

```bash
curl -fsSL "${BASE_URL}/install.sh" | sudo bash -s -- \
  --release "$TAG" \
  --env-file /etc/otel-collector/collector.env \
  --enable-gunicorn
```

`--enable-gunicorn` enables the bundled StatsD receiver. Gunicorn must send metrics to it (default: `127.0.0.1:8125` on the same host). Set `OTEL_COLLECTOR_PROJECT_NAME` and `OTEL_COLLECTOR_CLUSTER_NAME` in `/etc/otel-collector/collector.env`.

## Use Ansible

For a project that already uses Ansible, add the role dependency:

```yaml
# requirements.yml
roles:
  - name: tp_otel_collector
    src: https://github.com/testpress/tp_otel_collector.git
    scm: git
    version: <RELEASE_TAG>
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
