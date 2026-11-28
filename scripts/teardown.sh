#!/usr/bin/env bash
# Delete the services serverless_setup.sh creates: the model service and the provider service.
# Lists what exists and asks before deleting (pass --yes to skip the prompt). Deletes by name, so make sure
# these are yours: a service with the same name created another way would be deleted too.
# The external metadata object is metastore-wide and may predate your setup or be shared, so it is only
# deleted with DELETE_METADATA=1. Deleting it also deletes every lineage edge attached to it.
# The inference table is kept; set DROP_TABLES=1 and WAREHOUSE_ID to drop it too.
#
# Usage: set -a; source .env; set +a; bash scripts/teardown.sh [--yes]
set -euo pipefail
SCHEMA_FQN="${UC_SCHEMA:?set UC_SCHEMA to catalog.schema}"
PROVIDER="${PROVIDER_NAME:-fireworks_serverless}"
SERVICE="${SERVICE_NAME:-fw_serverless_chat}"
MODEL="${FW_MODEL:-accounts/fireworks/models/deepseek-v4p1-flash-1017}"
for v in "$SCHEMA_FQN" "$PROVIDER" "$SERVICE"; do
  [[ "$v" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "invalid name: $v" >&2; exit 1; }
done
METADATA="fireworks_model_$(echo "${MODEL##*/}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_' '_' | sed 's/_*$//;s/^_*//')"

found=()
databricks ai-gateway get-model-service "model-services/${SCHEMA_FQN}.${SERVICE}" >/dev/null 2>&1 && found+=("model service ${SCHEMA_FQN}.${SERVICE}")
databricks ai-gateway get-model-provider-service "model-provider-services/${SCHEMA_FQN}.${PROVIDER}" >/dev/null 2>&1 && found+=("provider service ${SCHEMA_FQN}.${PROVIDER}")
[[ "${DELETE_METADATA:-0}" == "1" ]] && databricks external-metadata get-external-metadata "$METADATA" >/dev/null 2>&1 && found+=("external metadata ${METADATA} (and its lineage edges)")
[[ "${DROP_TABLES:-0}" == "1" ]] && found+=("table ${SCHEMA_FQN}.${SERVICE}_payload")
if [[ ${#found[@]} -eq 0 ]]; then echo "nothing to delete"; exit 0; fi

echo "will delete:"; printf '  %s\n' "${found[@]}"
if [[ "${1:-}" != "--yes" ]]; then
  read -r -p "type yes to continue: " answer
  [[ "$answer" == "yes" ]] || { echo "nothing deleted"; exit 1; }
fi

# Order matters: the model service references the provider service.
for item in "${found[@]}"; do
  case "$item" in
    "model service"*)    databricks ai-gateway delete-model-service "model-services/${SCHEMA_FQN}.${SERVICE}" ;;
    "provider service"*) databricks ai-gateway delete-model-provider-service "model-provider-services/${SCHEMA_FQN}.${PROVIDER}" ;;
    "external metadata"*) databricks external-metadata delete-external-metadata "$METADATA" ;;
    "table"*)
      body="$(WH="${WAREHOUSE_ID:?set WAREHOUSE_ID to drop tables}" T="$SCHEMA_FQN.${SERVICE}_payload" python3 -I -c '
import json, os
t = ".".join(f"`{p}`" for p in os.environ["T"].split("."))
print(json.dumps({"warehouse_id": os.environ["WH"], "statement": f"DROP TABLE IF EXISTS {t}", "wait_timeout": "30s"}))')"
      databricks api post /api/2.0/sql/statements --json "$body" >/dev/null ;;
  esac
  echo "deleted $item"
done
[[ "${DROP_TABLES:-0}" == "1" ]] || echo "kept inference table ${SCHEMA_FQN}.${SERVICE}_payload (DROP_TABLES=1 WAREHOUSE_ID=... to drop)"
