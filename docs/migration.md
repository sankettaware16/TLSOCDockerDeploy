# Migration and backup

How to move a running TLSOC stack to a new server, or take a configuration
backup before a destructive change. The backup contains everything needed to
rebuild the stack on fresh hardware — no index data, just configuration.

- [What is backed up](#what-is-backed-up)
- [Quick reference](#quick-reference)
- [Back up the old server](#back-up-the-old-server)
- [Restore on the new server](#restore-on-the-new-server)
- [Selective restore](#selective-restore)
- [Backup folder layout](#backup-folder-layout)
- [Automating the migration](#automating-the-migration)

## What is backed up

| Component | What | Script |
|---|---|---|
| `.env` | Passwords, retention, HOST_IP, all tunables | `backup-config.sh` |
| Docker Compose files | Service definitions, NAS cold tier override | `backup-config.sh` |
| Logstash pipeline | `logstash/pipeline/*.conf` | `backup-config.sh` |
| Kafka topic settings | `kafka/topics.conf` (partition counts, retention) | `backup-config.sh` |
| Kibana saved objects | Dashboards, visualizations, alerts, index patterns, saved searches | `backup-config.sh` |
| Elasticsearch config | Index templates, component templates, ILM policies, cluster settings | `backup-config.sh` |
| Monitoring scripts | Health collector, alerting scripts | `backup-config.sh` |
| Threat-intel collectors | `intel/` scripts (no API keys or cached data) | `backup-config.sh` |
| CA certificate | `certs/ca/ca.crt` (for reference; new certs are generated on install) | `backup-config.sh` |
| Engine config | `config.yaml` (Kafka, workers, paths, Redis, GeoIP settings) | Engine's `backup-config.sh` |
| Engine rules | All `rules/*.yaml` files | Engine's `backup-config.sh` |
| Internal IP map | `database/internal_ips.yaml` | Engine's `backup-config.sh` |

**Not backed up** (by design): Elasticsearch index data, Kafka messages,
container images, GeoIP databases (re-downloaded on install), Python
virtualenvs, parsed output files, logs.

## Quick reference

```bash
# On the old server:
cd /opt/TLSOCDockerDeploy
sudo ./backup-config.sh /tmp/migration

# Add engine config to the same backup:
cd /path/to/foss-soc-engine
./backup-config.sh /tmp/migration/tlsoc-backup-*

# Copy to the new server:
scp -r /tmp/migration/tlsoc-backup-* newserver:/opt/

# On the new server:
cd /opt
git clone https://github.com/sankettaware16/TLSOCDockerDeploy.git
cd TLSOCDockerDeploy
sudo ./install.sh --restore-from=/opt/tlsoc-backup-*

# Engine:
cd /opt
git clone https://github.com/sankettaware16/foss-soc-engine.git
cd foss-soc-engine
./install.sh --restore-from=/opt/tlsoc-backup-*
```

## Back up the old server

Run this while the stack is running (it exports live Kibana dashboards and
Elasticsearch configuration via their APIs):

```bash
cd /opt/TLSOCDockerDeploy
sudo ./backup-config.sh
```

By default the backup lands in `./backup/tlsoc-backup-<date>/`. Pass a
directory to put it somewhere else:

```bash
sudo ./backup-config.sh /mnt/usb
```

Preview what would be collected:

```bash
sudo ./backup-config.sh --dry-run
```

### Adding foss-soc-engine to the same backup

Point the engine's backup script at the same folder:

```bash
cd /path/to/foss-soc-engine
./backup-config.sh /path/to/tlsoc-backup-20261221-120000
```

The engine config goes into a `foss-soc-engine/` subdirectory inside the same
backup folder. One folder, both components.

## Restore on the new server

### Option 1: Fresh install with backup (recommended)

Clone the repo on the new server and pass the backup folder to the installer:

```bash
cd /opt
sudo git clone https://github.com/sankettaware16/TLSOCDockerDeploy.git
cd TLSOCDockerDeploy
sudo ./install.sh --restore-from=/opt/tlsoc-backup-20261221-120000
```

This:

1. Restores `.env`, compose files, Logstash pipeline, and Kafka config
   **before** starting anything.
2. Runs the normal installation (generates certs for the new IP, starts ES,
   applies retention, starts the stack).
3. After the stack is healthy, imports Kibana saved objects and Elasticsearch
   configuration from the backup.

`HOST_IP` in `.env` is automatically updated to the new server's IP.

### Option 2: Restore into an existing installation

```bash
cd /opt/TLSOCDockerDeploy
sudo ./restore-config.sh /opt/tlsoc-backup-20261221-120000
```

This imports everything into the running stack. The stack must be running for
Kibana and Elasticsearch imports to succeed.

### Restoring the engine

```bash
cd /path/to/foss-soc-engine
./install.sh --restore-from=/opt/tlsoc-backup-20261221-120000
```

Or restore separately:

```bash
./restore-config.sh /opt/tlsoc-backup-20261221-120000
./install.sh
```

## Selective restore

Restore only specific components with `--only`:

```bash
# Only dashboards and alerts:
sudo ./restore-config.sh /opt/tlsoc-backup-* --only=kibana

# Only .env and Logstash pipeline:
sudo ./restore-config.sh /opt/tlsoc-backup-* --only=env,logstash

# Only Elasticsearch templates and policies:
sudo ./restore-config.sh /opt/tlsoc-backup-* --only=elasticsearch
```

Available components for TLSOCDockerDeploy: `env`, `compose`, `logstash`,
`kafka`, `kibana`, `elasticsearch`, `monitoring`.

Available components for foss-soc-engine: `config`, `rules`, `internal-map`,
`webui-auth`, `systemd`.

## Backup folder layout

```
tlsoc-backup-20261221-120000/
├── metadata.json                              # timestamp, hostname, versions
├── docker-deploy/
│   ├── env-backup                             # .env
│   ├── docker-compose.yml
│   ├── docker-compose.cold.yml                # (if NAS tier was enabled)
│   ├── logstash-pipeline/
│   │   └── *.conf
│   ├── kafka/
│   │   └── topics.conf
│   ├── certs/
│   │   └── ca.crt
│   ├── monitoring/
│   ├── intel/
│   ├── kibana/
│   │   ├── saved-objects.ndjson               # dashboards, visualizations, etc.
│   │   ├── alerting-rules.json                # alerting rules
│   │   └── repo-saved-objects.ndjson          # from the repo (fallback)
│   └── elasticsearch/
│       ├── index-templates.json
│       ├── component-templates.json
│       ├── ilm-policies.json
│       ├── cluster-settings.json
│       └── ingest-pipelines.json
└── foss-soc-engine/                           # (if engine backup was added)
    ├── config.yaml
    ├── rules/
    │   └── *.yaml
    ├── database/
    │   └── internal_ips.yaml
    ├── .soc-ui-auth.json
    └── systemd/
        ├── foss-soc.service
        └── foss-soc-ui.service
```

## Automating the migration

For a fully scripted migration from old server to new:

```bash
#!/bin/bash
# Run on the old server
OLD_DIR=/opt/TLSOCDockerDeploy
ENGINE_DIR=/path/to/foss-soc-engine
NEW_HOST=newserver

cd "$OLD_DIR"
sudo ./backup-config.sh /tmp/migration

cd "$ENGINE_DIR"
./backup-config.sh /tmp/migration/tlsoc-backup-*

BACKUP=$(ls -d /tmp/migration/tlsoc-backup-* | head -1)
scp -r "$BACKUP" "$NEW_HOST:/opt/"
echo "Backup transferred. On the new server, run:"
echo "  cd /opt && sudo git clone <repo-url>"
echo "  cd TLSOCDockerDeploy && sudo ./install.sh --restore-from=/opt/$(basename $BACKUP)"
```

After the stack is up on the new server, [onboard log
sources](onboarding.md) pointing to the new server's IP, or update existing
sources — see [Static IP change](installation.md#static-ip-change).
