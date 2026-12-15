# Ansible role

The role lives in `ansible/roles/tp_otel_collector/`. The config/image pin live in `files/`; root paths link there. `install.sh` is kept in sync for standalone use.

## Install the role (pinned release)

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

The requirements entry above installs the role from a clean runner. The repo is public, so HTTPS `src` needs no token or SSH key.

Requires ansible-core >= 2.13. Tested on ansible-core 2.13.13 and current releases, so it fits Testpress's `ansible-core>=2.13,<2.14` pin.

## Minimal invocation

```yaml
- hosts: collectors
  become: true
  roles:
    - role: tp_otel_collector
      vars:
        otel_collector_tempo_endpoint: "tempo.internal:4317"
        otel_collector_prometheus_remote_write_endpoint: "http://prometheus.internal:9090/api/v1/write"
```

## Variables (inventory)

Required:
- `otel_collector_tempo_endpoint`
- `otel_collector_prometheus_remote_write_endpoint`
- `otel_collector_cluster_name` and `otel_collector_project_name` when `otel_collector_gunicorn_enabled: true`

Inputs (defaults in `defaults/main.yml`): exporters/queues (`otel_collector_tempo_*`, `otel_collector_prometheus_remote_write_*`), binds/ports (`otel_collector_otlp_*`, `otel_collector_internal_metrics_*`, `otel_collector_pprof_*`), limits/runtime (container, memory, batch, log), labels (`otel_collector_instance`, `otel_collector_alias`, `otel_collector_log_level`, `otel_collector_spanmetrics_namespace`), Gunicorn (`otel_collector_gunicorn_enabled` defaults to `false`, plus StatsD bind/port), paths (`otel_collector_config_dir`, `otel_collector_env_file`, container name/network), Docker access (`otel_collector_docker_users`, `otel_collector_file_owner/group`).

The role supports `otel_collector_network_mode: host` only; `install.sh` does not publish container ports. Post-install verification uses `otel_collector_internal_metrics_bind`: loopback and wildcard binds (`127.0.0.1`, `0.0.0.0`, `::1`, `::`, empty) probe `127.0.0.1`; other addresses are probed directly. Bridge networks fail role validation.

The role does not manage firewall rules or host groups; keep those in the consuming project.

## Check mode, validation, rollback

- The role stages its bundled files, renders the env file, then runs `install.sh`. The script validates config with the pinned image and handles container rollback.
- On failure the role restores the previous env file (or removes a first-time one); `install.sh` rolls back config/container.
- `--check` previews file/env changes. It does not validate with the pinned image or replace/verify the container. Use a canary host for full validation.

## Testpress migration note

Keep old pins working. Pin `v0.2.0` or newer to get this layout. Keep the requirements style and pinned `version`; the role name stays `tp_otel_collector`. Keep Testpress inventory, firewall, and `gunicorn_statsd_host` mapping in Testpress. Do not pass `--bundle-dir`; the role runs bundled `install.sh` directly.
