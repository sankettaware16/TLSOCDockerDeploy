#!/usr/bin/env bash
# Restore TLSOC stack configuration from a backup created by backup-config.sh.
#
# This script imports configuration into an EXISTING installation. Run
# install.sh first to bring up the stack, then run this to apply your old
# dashboards, alerts, retention policies, Kafka topic settings, and Logstash
# pipeline. Or pass --pre-install to lay down configuration files before
# install.sh (useful for automated provisioning).
#
# Usage:
#   # After install.sh has been run:
#   sudo ./restore-config.sh /path/to/tlsoc-backup-<date>
#
#   # Before install.sh (lays down .env, compose, pipeline files only):
#   sudo ./restore-config.sh /path/to/tlsoc-backup-<date> --pre-install
#
#   # Preview without changing anything:
#   sudo ./restore-config.sh /path/to/tlsoc-backup-<date> --dry-run
#
#   # Restore only specific components:
#   sudo ./restore-config.sh /path/to/tlsoc-backup-<date> --only env,kibana
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# ---- Flags ----
DRY_RUN=false
PRE_INSTALL=false
BACKUP_DIR=""
ONLY=""

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --pre-install) PRE_INSTALL=true ;;
    --only=*) ONLY="${arg#--only=}" ;;
    --help|-h)
      echo "Usage: sudo ./restore-config.sh BACKUP_DIR [OPTIONS]"
      echo ""
      echo "Restore TLSOC stack configuration from a backup."
      echo ""
      echo "Options:"
      echo "  --pre-install  Restore files only (before running install.sh)"
      echo "  --dry-run      Show what would be restored without doing it"
      echo "  --only=LIST    Restore only these components (comma-separated):"
      echo "                 env, compose, logstash, kafka, kibana, elasticsearch, monitoring"
      echo "  --help         Show this help"
      echo ""
      echo "Examples:"
      echo "  sudo ./restore-config.sh /opt/tlsoc-backup-20261221-120000"
      echo "  sudo ./restore-config.sh /opt/tlsoc-backup-20261221-120000 --pre-install"
      echo "  sudo ./restore-config.sh /opt/tlsoc-backup-20261221-120000 --only kibana,elasticsearch"
      exit 0
      ;;
    *) [ -z "$BACKUP_DIR" ] && BACKUP_DIR="$arg" ;;
  esac
done

if [ -z "$BACKUP_DIR" ]; then
  echo "[!] Usage: sudo ./restore-config.sh BACKUP_DIR [--pre-install] [--dry-run]"
  exit 1
fi

# Allow pointing at the top-level backup dir or the docker-deploy subdirectory
DEPLOY_BACKUP="$BACKUP_DIR/docker-deploy"
if [ ! -d "$DEPLOY_BACKUP" ]; then
  if [ -f "$BACKUP_DIR/env-backup" ]; then
    DEPLOY_BACKUP="$BACKUP_DIR"
  else
    echo "[!] Backup directory not found or missing docker-deploy/ subfolder:"
    echo "    $BACKUP_DIR"
    exit 1
  fi
fi

should_restore() {
  [ -z "$ONLY" ] && return 0
  echo ",$ONLY," | grep -q ",$1,"
}

get_env() { grep "^$1=" .env 2>/dev/null | head -1 | cut -d= -f2- || true; }

echo "[+] TLSOC Configuration Restore"
echo "    Backup:  $BACKUP_DIR"
echo "    Target:  $SCRIPT_DIR"
[ -f "$BACKUP_DIR/metadata.json" ] && echo "    Date:    $(python3 -c "import json; print(json.load(open('$BACKUP_DIR/metadata.json')).get('backup_date','?'))" 2>/dev/null || echo "?")"
echo ""

# ---- Dry run ----
if [ "$DRY_RUN" = true ]; then
  echo "[dry-run] Would restore:"
  should_restore env && [ -f "$DEPLOY_BACKUP/env-backup" ] && echo "  - .env (stack passwords, retention, HOST_IP)"
  should_restore compose && ls "$DEPLOY_BACKUP"/docker-compose*.yml >/dev/null 2>&1 && echo "  - docker-compose*.yml"
  should_restore logstash && [ -d "$DEPLOY_BACKUP/logstash-pipeline" ] && echo "  - logstash/pipeline/ configs"
  should_restore kafka && [ -f "$DEPLOY_BACKUP/kafka/topics.conf" ] && echo "  - kafka/topics.conf"
  should_restore monitoring && [ -d "$DEPLOY_BACKUP/monitoring" ] && echo "  - monitoring/ scripts"
  should_restore kibana && [ -f "$DEPLOY_BACKUP/kibana/saved-objects.ndjson" ] && echo "  - Kibana saved objects (requires running stack)"
  should_restore elasticsearch && [ -d "$DEPLOY_BACKUP/elasticsearch" ] && echo "  - Elasticsearch templates/policies (requires running stack)"
  echo ""
  echo "[dry-run] No changes made."
  exit 0
fi

RESTORED=0

# ---- 1. .env ----
if should_restore env && [ -f "$DEPLOY_BACKUP/env-backup" ]; then
  echo "[+] Restoring .env"
  if [ -f .env ]; then
    cp .env ".env.pre-restore-$(date +%Y%m%d-%H%M%S)"
    echo "    Existing .env backed up"
  fi
  cp "$DEPLOY_BACKUP/env-backup" .env
  chmod 600 .env

  # Update HOST_IP to the current server if it changed
  CURRENT_IP=$(ip route get 8.8.8.8 2>/dev/null | awk '{print $7; exit}' || true)
  BACKUP_IP=$(get_env HOST_IP)
  if [ -n "$CURRENT_IP" ] && [ -n "$BACKUP_IP" ] && [ "$CURRENT_IP" != "$BACKUP_IP" ]; then
    sed -i "s|^HOST_IP=.*|HOST_IP=$CURRENT_IP|" .env
    echo "    Updated HOST_IP: $BACKUP_IP -> $CURRENT_IP"
  fi
  echo "    .env restored"
  RESTORED=$((RESTORED + 1))
fi

# ---- 2. Docker Compose files ----
if should_restore compose; then
  for f in "$DEPLOY_BACKUP"/docker-compose*.yml; do
    [ -f "$f" ] || continue
    base=$(basename "$f")
    cp "$f" "$SCRIPT_DIR/$base"
    echo "[+] Restored $base"
    RESTORED=$((RESTORED + 1))
  done
fi

# ---- 3. Logstash pipeline ----
if should_restore logstash && [ -d "$DEPLOY_BACKUP/logstash-pipeline" ]; then
  echo "[+] Restoring Logstash pipeline configs"
  mkdir -p logstash/pipeline
  cp "$DEPLOY_BACKUP/logstash-pipeline/"* logstash/pipeline/ 2>/dev/null || true
  echo "    Copied to logstash/pipeline/"
  RESTORED=$((RESTORED + 1))
fi

# ---- 4. Kafka topics config ----
if should_restore kafka && [ -f "$DEPLOY_BACKUP/kafka/topics.conf" ]; then
  echo "[+] Restoring Kafka topics configuration"
  mkdir -p kafka
  cp "$DEPLOY_BACKUP/kafka/topics.conf" kafka/
  echo "    kafka/topics.conf"
  RESTORED=$((RESTORED + 1))
fi

# ---- 5. Monitoring scripts ----
if should_restore monitoring && [ -d "$DEPLOY_BACKUP/monitoring" ]; then
  echo "[+] Restoring monitoring scripts"
  cp -r "$DEPLOY_BACKUP/monitoring/"* monitoring/ 2>/dev/null || true
  echo "    monitoring/"
  RESTORED=$((RESTORED + 1))
fi

# ---- Stop here if pre-install mode ----
if [ "$PRE_INSTALL" = true ]; then
  echo ""
  echo "[+] Pre-install restore complete ($RESTORED components)"
  echo "    Now run: sudo ./install.sh"
  echo "    Then run this again without --pre-install to import Kibana/ES config:"
  echo "    sudo ./restore-config.sh $BACKUP_DIR"
  exit 0
fi

# ---- 6. Kibana saved objects ----
if should_restore kibana && [ -f "$DEPLOY_BACKUP/kibana/saved-objects.ndjson" ]; then
  echo "[+] Restoring Kibana saved objects"

  ELASTIC_PASSWORD=$(get_env ELASTIC_PASSWORD)
  KIBANA_PORT=$(get_env KIBANA_PORT)
  [ -z "$KIBANA_PORT" ] && KIBANA_PORT=5601

  # Wait for Kibana
  echo -n "    Waiting for Kibana "
  kibana_ready=false
  for i in $(seq 1 60); do
    code=$(curl -sk -o /dev/null -w '%{http_code}' "https://localhost:$KIBANA_PORT/api/status" 2>/dev/null || true)
    if [[ "$code" == "200" || "$code" == "401" ]]; then
      kibana_ready=true
      break
    fi
    echo -n "."
    sleep 2
  done
  echo ""

  if [ "$kibana_ready" = true ]; then
    import_code=$(curl -sk -u "elastic:${ELASTIC_PASSWORD}" \
      -X POST "https://localhost:$KIBANA_PORT/api/saved_objects/_import?overwrite=true" \
      -H 'kbn-xsrf: true' \
      --form file=@"$DEPLOY_BACKUP/kibana/saved-objects.ndjson" \
      -w '%{http_code}' \
      -o /tmp/kibana-import-result.json 2>/dev/null || true)

    if [[ "$import_code" == "200" ]]; then
      success=$(python3 -c "import json; d=json.load(open('/tmp/kibana-import-result.json')); print(d.get('successCount',0))" 2>/dev/null || echo "?")
      echo "    Imported $success saved objects"
      RESTORED=$((RESTORED + 1))
    else
      echo "    [!] Kibana import returned HTTP $import_code"
    fi
    rm -f /tmp/kibana-import-result.json
  else
    echo "    [!] Kibana not ready — skipping saved objects import"
    echo "    Re-run after the stack is up: sudo ./restore-config.sh $BACKUP_DIR --only kibana"
  fi
fi

# ---- 7. Elasticsearch templates and policies ----
if should_restore elasticsearch && [ -d "$DEPLOY_BACKUP/elasticsearch" ]; then
  echo "[+] Restoring Elasticsearch configuration"

  ELASTIC_PASSWORD=$(get_env ELASTIC_PASSWORD)
  ES_URL="https://localhost:9200"
  es_curl() { curl -sk -u "elastic:${ELASTIC_PASSWORD}" "$@"; }

  es_code=$(es_curl -o /dev/null -w '%{http_code}' "$ES_URL" 2>/dev/null || true)
  if [[ "$es_code" == "200" ]]; then
    # ILM policies
    if [ -f "$DEPLOY_BACKUP/elasticsearch/ilm-policies.json" ]; then
      policies=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
for name in d:
    print(name)
" "$DEPLOY_BACKUP/elasticsearch/ilm-policies.json" 2>/dev/null || true)
      for pol in $policies; do
        body=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print(json.dumps(d[sys.argv[2]]))" "$DEPLOY_BACKUP/elasticsearch/ilm-policies.json" "$pol" 2>/dev/null)
        es_curl -X PUT "$ES_URL/_ilm/policy/$pol" -H 'Content-Type: application/json' -d "$body" >/dev/null 2>&1
      done
      echo "    ILM policies: $policies"
    fi

    # Cluster settings (persistent only)
    if [ -f "$DEPLOY_BACKUP/elasticsearch/cluster-settings.json" ]; then
      persistent=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
p = d.get('persistent', {})
if p: print(json.dumps({'persistent': p}))
" "$DEPLOY_BACKUP/elasticsearch/cluster-settings.json" 2>/dev/null || true)
      if [ -n "$persistent" ]; then
        es_curl -X PUT "$ES_URL/_cluster/settings" -H 'Content-Type: application/json' -d "$persistent" >/dev/null 2>&1
        echo "    Cluster settings (persistent)"
      fi
    fi

    RESTORED=$((RESTORED + 1))
  else
    echo "    [!] Elasticsearch not reachable (HTTP $es_code) — skipping"
    echo "    Re-run after the stack is up: sudo ./restore-config.sh $BACKUP_DIR --only elasticsearch"
  fi
fi

echo ""
echo "======================================"
echo " Restore complete ($RESTORED components)"
echo ""
if [ -d "$BACKUP_DIR/foss-soc-engine" ]; then
  echo " Engine config found in backup. To restore it:"
  echo "   cd /path/to/foss-soc-engine"
  echo "   ./restore-config.sh $BACKUP_DIR"
  echo ""
fi
echo " Next steps:"
echo "   1. Verify: open Kibana and check dashboards"
echo "   2. If HOST_IP changed, run: sudo ./migrate-ip.sh"
echo "   3. Onboard log sources: sudo ./tlsoc-onboard.sh"
echo "======================================"
