#!/usr/bin/env bash
# Back up all TLSOC stack configuration (no data) into a portable folder.
#
# What it backs up:
#   - Kibana saved objects (dashboards, visualizations, alerts, index patterns)
#   - Elasticsearch index templates, component templates, ILM policies
#   - Elasticsearch cluster settings
#   - Stack .env (passwords, retention, HOST_IP, all tunables)
#   - Logstash pipeline configs
#   - Kafka topic configuration
#   - Docker Compose files
#   - TLS certificate CA (so the new server can trust old certs if needed)
#
# What it does NOT back up:
#   - Elasticsearch data (indices, documents)
#   - Kafka messages
#   - Container images
#
# Usage:
#   sudo ./backup-config.sh                     # -> ./backup/tlsoc-backup-<date>/
#   sudo ./backup-config.sh /mnt/usb/backup     # -> /mnt/usb/backup/tlsoc-backup-<date>/
#   sudo ./backup-config.sh --dry-run            # show what would be collected
#
# The output folder is self-contained and portable: scp, rsync, or copy it to
# the new server and run ./restore-config.sh to import everything.
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# ---- Flags ----
DRY_RUN=false
BACKUP_ROOT=""

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --help|-h)
      echo "Usage: sudo ./backup-config.sh [BACKUP_DIR] [--dry-run]"
      echo ""
      echo "Back up all TLSOC stack configuration into a portable folder."
      echo "Default output: ./backup/tlsoc-backup-<date>/"
      echo ""
      echo "Options:"
      echo "  BACKUP_DIR  Parent directory for the backup folder"
      echo "  --dry-run   Show what would be backed up without doing it"
      echo "  --help      Show this help"
      exit 0
      ;;
    *) BACKUP_ROOT="$arg" ;;
  esac
done

# ---- Prereqs ----
if [ ! -f .env ]; then
  echo "[!] .env not found — is this a TLSOCDockerDeploy installation?"
  exit 1
fi

get_env() { grep "^$1=" .env 2>/dev/null | head -1 | cut -d= -f2- || true; }

DATESTAMP=$(date +%Y%m%d-%H%M%S)
[ -z "$BACKUP_ROOT" ] && BACKUP_ROOT="$SCRIPT_DIR/backup"
BACKUP_DIR="$BACKUP_ROOT/tlsoc-backup-$DATESTAMP"

echo "[+] TLSOC Configuration Backup"
echo "    Source:  $SCRIPT_DIR"
echo "    Output:  $BACKUP_DIR"
echo ""

# ---- Dry run ----
if [ "$DRY_RUN" = true ]; then
  echo "[dry-run] Would collect:"
  echo "  - .env (stack passwords, retention, HOST_IP)"
  echo "  - docker-compose*.yml"
  echo "  - logstash/pipeline/ configs"
  echo "  - kafka/topics.conf"
  echo "  - certs/ca/ca.crt (CA certificate)"
  [ -d monitoring ] && echo "  - monitoring/ scripts"
  [ -d intel ] && echo "  - intel/ collector scripts"
  echo "  - Kibana saved objects (dashboards, alerts, visualizations)"
  echo "  - Elasticsearch index templates, component templates"
  echo "  - Elasticsearch ILM policies"
  echo "  - Elasticsearch cluster settings"
  echo ""
  echo "[dry-run] No files created."
  exit 0
fi

# ---- Create backup structure ----
mkdir -p "$BACKUP_DIR/docker-deploy"
mkdir -p "$BACKUP_DIR/docker-deploy/logstash-pipeline"
mkdir -p "$BACKUP_DIR/docker-deploy/kafka"
mkdir -p "$BACKUP_DIR/docker-deploy/elasticsearch"
mkdir -p "$BACKUP_DIR/docker-deploy/kibana"

# ---- 1. Stack configuration files ----
echo "[+] Backing up stack configuration files"

cp .env "$BACKUP_DIR/docker-deploy/env-backup"
echo "    .env"

for f in docker-compose*.yml; do
  [ -f "$f" ] && cp "$f" "$BACKUP_DIR/docker-deploy/" && echo "    $f"
done

if [ -d logstash/pipeline ]; then
  cp -r logstash/pipeline/* "$BACKUP_DIR/docker-deploy/logstash-pipeline/" 2>/dev/null || true
  echo "    logstash/pipeline/"
fi

if [ -f kafka/topics.conf ]; then
  cp kafka/topics.conf "$BACKUP_DIR/docker-deploy/kafka/"
  echo "    kafka/topics.conf"
fi

if [ -f certs/ca/ca.crt ]; then
  mkdir -p "$BACKUP_DIR/docker-deploy/certs"
  cp certs/ca/ca.crt "$BACKUP_DIR/docker-deploy/certs/"
  echo "    certs/ca/ca.crt"
fi

if [ -d monitoring ]; then
  cp -r monitoring "$BACKUP_DIR/docker-deploy/monitoring/" 2>/dev/null || true
  echo "    monitoring/"
fi

if [ -d intel ]; then
  mkdir -p "$BACKUP_DIR/docker-deploy/intel"
  for f in intel/*.py intel/*.sh intel/*.conf; do
    [ -f "$f" ] && cp "$f" "$BACKUP_DIR/docker-deploy/intel/"
  done
  echo "    intel/ (scripts only, no API keys or cached data)"
fi

# ---- 2. Kibana saved objects (dashboards, alerts, visualizations) ----
echo "[+] Backing up Kibana saved objects"

ELASTIC_PASSWORD=$(get_env ELASTIC_PASSWORD)
KIBANA_PORT=$(get_env KIBANA_PORT)
[ -z "$KIBANA_PORT" ] && KIBANA_PORT=5601

KIBANA_TYPES='["dashboard","visualization","lens","index-pattern","search","map","tag","query","config","canvas-workpad","url"]'

kibana_ok=false
kibana_code=$(curl -sk -o /dev/null -w '%{http_code}' "https://localhost:$KIBANA_PORT/api/status" 2>/dev/null || true)
if [[ "$kibana_code" == "200" || "$kibana_code" == "401" ]]; then
  kibana_ok=true
fi

if [ "$kibana_ok" = true ]; then
  # Try with authentication
  export_code=$(curl -sk -u "elastic:${ELASTIC_PASSWORD}" \
    -X POST "https://localhost:$KIBANA_PORT/api/saved_objects/_export" \
    -H 'kbn-xsrf: true' \
    -H 'Content-Type: application/json' \
    -d "{\"type\": $KIBANA_TYPES, \"includeReferencesDeep\": true}" \
    -o "$BACKUP_DIR/docker-deploy/kibana/saved-objects.ndjson" \
    -w '%{http_code}' 2>/dev/null || true)

  if [[ "$export_code" == "200" ]]; then
    obj_count=$(wc -l < "$BACKUP_DIR/docker-deploy/kibana/saved-objects.ndjson" 2>/dev/null || echo 0)
    echo "    Exported $obj_count saved objects (dashboards, visualizations, etc.)"
  else
    echo "    [!] Kibana export returned HTTP $export_code (check ELASTIC_PASSWORD in .env)"
    rm -f "$BACKUP_DIR/docker-deploy/kibana/saved-objects.ndjson"
  fi

  # Export alerting rules separately (they use a different API)
  alert_code=$(curl -sk -u "elastic:${ELASTIC_PASSWORD}" \
    "https://localhost:$KIBANA_PORT/api/alerting/rules/_find?per_page=1000" \
    -H 'kbn-xsrf: true' \
    -o "$BACKUP_DIR/docker-deploy/kibana/alerting-rules.json" \
    -w '%{http_code}' 2>/dev/null || true)

  if [[ "$alert_code" == "200" ]]; then
    rule_count=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get('total',0))" \
      "$BACKUP_DIR/docker-deploy/kibana/alerting-rules.json" 2>/dev/null || echo "?")
    echo "    Exported $rule_count alerting rules"
  else
    rm -f "$BACKUP_DIR/docker-deploy/kibana/alerting-rules.json"
  fi
else
  echo "    [!] Kibana not reachable (HTTP $kibana_code) — skipping saved objects"
  echo "    Run this script while the stack is running to include dashboards"
fi

# Also back up the local saved objects file if it exists
if [ -f kibana/saved_objects/tlsoc_saved_objects.ndjson ]; then
  cp kibana/saved_objects/tlsoc_saved_objects.ndjson "$BACKUP_DIR/docker-deploy/kibana/repo-saved-objects.ndjson"
  echo "    Copied repo saved objects file"
fi

# ---- 3. Elasticsearch configuration (templates, policies, settings) ----
echo "[+] Backing up Elasticsearch configuration"

es_curl() { curl -sk -u "elastic:${ELASTIC_PASSWORD}" "$@"; }
ES_URL="https://localhost:9200"

es_code=$(es_curl -o /dev/null -w '%{http_code}' "$ES_URL" 2>/dev/null || true)
if [[ "$es_code" == "200" ]]; then
  # Index templates
  es_curl "$ES_URL/_index_template/tlsoc*,fosstlsoc*" \
    -o "$BACKUP_DIR/docker-deploy/elasticsearch/index-templates.json" 2>/dev/null
  echo "    Index templates"

  # Component templates
  es_curl "$ES_URL/_component_template/tlsoc*" \
    -o "$BACKUP_DIR/docker-deploy/elasticsearch/component-templates.json" 2>/dev/null
  echo "    Component templates"

  # ILM policies
  es_curl "$ES_URL/_ilm/policy/tlsoc*" \
    -o "$BACKUP_DIR/docker-deploy/elasticsearch/ilm-policies.json" 2>/dev/null
  echo "    ILM policies"

  # Persistent cluster settings
  es_curl "$ES_URL/_cluster/settings?flat_settings=true" \
    -o "$BACKUP_DIR/docker-deploy/elasticsearch/cluster-settings.json" 2>/dev/null
  echo "    Cluster settings"

  # Ingest pipelines (if any)
  es_curl "$ES_URL/_ingest/pipeline/tlsoc*" \
    -o "$BACKUP_DIR/docker-deploy/elasticsearch/ingest-pipelines.json" 2>/dev/null
  echo "    Ingest pipelines"
else
  echo "    [!] Elasticsearch not reachable (HTTP $es_code) — skipping live config"
  echo "    Run this script while the stack is running to include ES configuration"
fi

# ---- 4. Write metadata ----
cat > "$BACKUP_DIR/metadata.json" <<METADATA
{
  "backup_date": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "hostname": "$(hostname)",
  "host_ip": "$(get_env HOST_IP)",
  "elastic_version": "$(get_env ELASTIC_VERSION)",
  "backup_type": "config-only",
  "components": {
    "docker_deploy": true,
    "foss_soc_engine": false
  },
  "notes": "Configuration-only backup. No index data or Kafka messages included."
}
METADATA

echo ""
echo "======================================"
echo " Backup complete"
echo " Location: $BACKUP_DIR"
echo ""
du -sh "$BACKUP_DIR" 2>/dev/null | awk '{print " Size:     "$1}'
echo ""
echo " To add foss-soc-engine config to the same backup:"
echo "   cd /path/to/foss-soc-engine"
echo "   ./backup-config.sh $BACKUP_DIR"
echo ""
echo " To restore on a new server:"
echo "   scp -r $BACKUP_DIR newserver:/opt/"
echo "   cd /opt/TLSOCDockerDeploy"
echo "   sudo ./restore-config.sh /opt/$(basename "$BACKUP_DIR")"
echo "======================================"
