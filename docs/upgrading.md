# Upgrading the Elastic Stack

How to move between Elastic Stack versions on a running TLSOCDockerDeploy
installation. The stack version is controlled by `ELASTIC_VERSION` in `.env`;
all four services (Elasticsearch, Kibana, Logstash, Kafka) pull from the same
variable except Kafka, which has its own image tag in `docker-compose.yml`.

## Minor upgrades (e.g. 9.6.0 to 9.7.x)

Minor upgrades within the same major version are straightforward:

```bash
# 1. Edit .env
sed -i 's/ELASTIC_VERSION=.*/ELASTIC_VERSION=9.7.0/' .env

# 2. Pull new images and recreate
docker compose pull
docker compose up -d
```

Elasticsearch reads the existing data directory without migration. Kibana runs
its own saved-object migrations on first start (may take a minute on large
installations).

## Major upgrade: 8.x to 9.x

Elastic Stack 9.x is a major version change. The upgrade was tested on a
production server with 51 indices and two Kibana dashboards — all data survived
without loss. Key changes:

### What changed

**Logstash output-elasticsearch plugin** removed three deprecated SSL settings.
The pipeline configs (`logstash/pipeline/*.conf`) already use the new syntax in
this branch:

| Removed in 9.x | Replacement |
|---|---|
| `cacert => "..."` | `ssl_certificate_authorities => ["..."]` (array) |
| `ssl_certificate_verification => true/false` | `ssl_verification_mode => "full"` or `"none"` |
| _(implicit)_ | `ssl_enabled => true` (now required when using HTTPS) |

**Elasticsearch** — no breaking config changes for the settings this stack uses.
`xpack.security.*`, `discovery.type`, TLS certificate paths all work as before.

**Kibana** — refreshed navigation UI. Saved objects, dashboards and detection
rules migrate automatically on first start.

**Kafka** — not affected (Apache Kafka, separate from Elastic).

### Upgrade steps

```bash
# 1. Back up (the data lives in Docker named volumes)
docker compose exec elasticsearch \
  curl -sk -u elastic:$ELASTIC_PASSWORD \
  -X PUT "https://localhost:9200/_snapshot/backup" \
  -H 'Content-Type: application/json' \
  -d '{"type":"fs","settings":{"location":"/tmp/backup"}}'

# 2. Update .env
sed -i 's/ELASTIC_VERSION=.*/ELASTIC_VERSION=9.6.0/' .env

# 3. Pull new images
docker compose pull

# 4. Recreate containers
docker compose up -d

# 5. Verify
docker compose ps
curl -sk -u elastic:$ELASTIC_PASSWORD https://localhost:9200 | grep number
```

Elasticsearch starts, reads the 8.x data directory, and upgrades the internal
index metadata. Kibana migrates saved objects. Logstash reads pipeline configs
that already have the 9.x SSL syntax.

### Rollback

If the upgrade fails:

```bash
# Stop the 9.x stack
docker compose down

# Revert .env
sed -i 's/ELASTIC_VERSION=.*/ELASTIC_VERSION=8.19.12/' .env

# Start with old images (the data volumes are intact)
docker compose up -d
```

> **Note:** once Elasticsearch 9.x has written to the data directory, rolling
> back to 8.x may not be possible without restoring from a snapshot. Always
> back up before upgrading.

### Volume ownership

After `docker compose up -d`, if Kafka fails with `AccessDeniedException` on
`/tmp/kafka-logs`, the new container may have created a fresh named volume with
wrong ownership. Fix it:

```bash
sudo chown -R 1000:1000 /var/lib/docker/volumes/<project>_kafkadata/_data
docker compose restart kafka
```

## Licensing

Elastic Stack 9.x ships under Elastic License 2.0 (ELv2), the same license as
8.x. The "Free and open - Basic" tier includes everything this stack uses:

- Elasticsearch (indexing, search, aggregations, ILM, data tiers, snapshots)
- Kibana (dashboards, Discover, Lens, alerting, case management, Spaces)
- Logstash
- SIEM (detection engine, prebuilt rules, timeline, case management)
- TLS encryption, RBAC, native authentication
- ECS schema

No features were moved from the free tier to a paid tier in 9.x. Self-managed
deployments (like TLSOC) can use the free tier with no restrictions.

Features that remain paid (Platinum or Enterprise): ML anomaly detection,
SSO (SAML/OIDC), LDAP/AD authentication, field/document-level security,
AI Assistant, Attack Discovery.
