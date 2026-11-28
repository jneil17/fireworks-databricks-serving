#!/usr/bin/env bash
# Serve a serverless Fireworks model through Databricks Unity Gateway, with the governance layer:
# provider service, model service, inference table, rate limit, an EXECUTE grant, and an external
# metadata object in Unity Catalog. Safe to rerun: objects that already exist are left alone (so changed
# settings only apply after teardown.sh).
#
# No deployment and no GPU hours. Fireworks serves the model serverless, so the only spend is per-token
# inference when you send requests. Creating these objects is free, but it puts your Fireworks key behind a
# workspace object: anyone with EXECUTE on the model service can spend it.
#
# The Fireworks key is never read by this script: the provider service references a Unity Catalog secret
# (default <catalog>.<schema>.fireworks_api_key, created with scripts/store_fireworks_key.sh), which the gateway
# reads at request time under the service owner's access. Rotating the secret needs no change here.
#
# Required environment:
#   UC_SCHEMA           target schema as catalog.schema (must exist). You need USE CATALOG and USE SCHEMA, and
#                       permission to create services, connections and tables in it (or ownership of it).
#
# Optional:
#   DATABRICKS_CONFIG_PROFILE  Databricks CLI profile (CLI default: DEFAULT)
#   FW_SECRET           Unity Catalog secret holding the key (default <catalog>.<schema>.fireworks_api_key)
#   GRANT_PRINCIPAL     user, group or service principal to receive EXECUTE on the model service (skipped if unset)
#   FW_MODEL            Fireworks model (default accounts/fireworks/models/deepseek-v4p1-flash-1017)
#   PROVIDER_NAME       provider service name (default fireworks_serverless)
#   SERVICE_NAME        model service name (default fw_serverless_chat)
#   RATE_LIMIT_RPM      requests-per-minute limit for the whole service, shared by every caller (default 60)
#
# Usage: set -a; source .env; set +a; bash scripts/serverless_setup.sh
set -euo pipefail

SCHEMA_FQN="${UC_SCHEMA:?set UC_SCHEMA to catalog.schema}"
MODEL="${FW_MODEL:-accounts/fireworks/models/deepseek-v4p1-flash-1017}"
PROVIDER="${PROVIDER_NAME:-fireworks_serverless}"
SERVICE="${SERVICE_NAME:-fw_serverless_chat}"
RPM="${RATE_LIMIT_RPM:-60}"
PRINCIPAL="${GRANT_PRINCIPAL:-}"
SECRET="${FW_SECRET:-${SCHEMA_FQN}.fireworks_api_key}"
command -v databricks >/dev/null || { echo "install the Databricks CLI first" >&2; exit 1; }
[[ "$SCHEMA_FQN" =~ ^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]] || { echo "UC_SCHEMA must be catalog.schema" >&2; exit 1; }
for v in "$PROVIDER" "$SERVICE"; do
  [[ "$v" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "invalid name: $v (letters, digits, _ and - only)" >&2; exit 1; }
done
[[ "$RPM" =~ ^[0-9]+$ ]] || { echo "RATE_LIMIT_RPM must be a number" >&2; exit 1; }
# accounts/<acct>/models/<id>[#<deployment>] -> metadata name and console URL (the model part only)
MODEL_ONLY="${MODEL%%#*}"
ACCT="$(echo "$MODEL_ONLY" | cut -d/ -f2)"; MODEL_ID="${MODEL_ONLY##*/}"
METADATA="fireworks_model_$(echo "$MODEL_ID" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_' '_' | sed 's/_*$//;s/^_*//')"

databricks current-user me >/dev/null 2>&1 \
  || { echo "Databricks CLI is not logged in: run databricks auth login (or set DATABRICKS_HOST and DATABRICKS_TOKEN)" >&2; exit 1; }
databricks schemas get "$SCHEMA_FQN" >/dev/null 2>&1 \
  || { echo "schema $SCHEMA_FQN not found, or you lack USE CATALOG / USE SCHEMA on it" >&2; exit 1; }
databricks secrets-uc get-secret "$SECRET" >/dev/null 2>&1 \
  || { echo "secret $SECRET not found: run  bash scripts/store_fireworks_key.sh ${SCHEMA_FQN}" >&2; exit 1; }

PARENT="schemas/${SCHEMA_FQN}"
payload="$(mktemp)"; trap 'rm -f "$payload"' EXIT
create() {  # create <kind> <name> : run the CLI create, print the new object's name, fail loudly
  local out
  if ! out="$(databricks ai-gateway "create-$1" "$PARENT" "$2" --json @"$payload" -o json 2>&1)"; then
    echo "create $1 $2 failed: ${out:0:400}" >&2; exit 1
  fi
  python3 -c 'import json,sys; print(" ->", json.loads(sys.argv[1]).get("name"))' "$out"
}

# 1. Provider service: holds the Fireworks key and endpoint.
# base_url must be the FULL endpoint including /chat/completions: for a custom provider the gateway
# forwards to base_url as given and appends nothing. With .../inference/v1 every call 404s upstream.
existing_targets() {  # existing_targets <get-command> <name> : print the configured target model(s)
  databricks ai-gateway "$1" "$2" -o json 2>/dev/null | python3 -c '
import json, sys
c = json.load(sys.stdin).get("config", {})
ts = [t["model"] for t in c.get("targets", [])] or [d["external_model_config"]["target"]["model"]
      for d in c.get("routing", {}).get("destinations", []) if "external_model_config" in d]
print(" ".join(ts))'
}
warn_if_other_model() {
  local have; have="$(existing_targets "$1" "$2")"
  [[ " $have " == *" $MODEL "* ]] || echo "  WARNING: it targets ${have:-nothing}, not ${MODEL}. To switch models see README, Choosing a model." >&2
}

if databricks ai-gateway get-model-provider-service "model-provider-services/${SCHEMA_FQN}.${PROVIDER}" >/dev/null 2>&1; then
  echo "provider service ${SCHEMA_FQN}.${PROVIDER} exists, leaving it as is"
  warn_if_other_model get-model-provider-service "model-provider-services/${SCHEMA_FQN}.${PROVIDER}"
else
  TARGET_MODEL="$MODEL" SECRET="$SECRET" python3 -I -c '
import json, os, sys
json.dump({
  "comment": "Serverless Fireworks models, OpenAI-compatible",
  "config": {
    "provider_type": "EXTERNAL_MODEL_PROVIDER_TYPE_CUSTOM",
    "custom": {"direct": {"base_url": "https://api.fireworks.ai/inference/v1/chat/completions",
                          "api_key": {"secret_reference": {"name": "secrets/" + os.environ["SECRET"]}}}},
    "allow_all_targets": False,
    "targets": [{"model": os.environ["TARGET_MODEL"], "native_api_types": ["openai/v1/chat/completions"]}],
    "forward_headers": False, "forward_query_parameters": False, "forward_unmanaged_paths": False
  }
}, open(sys.argv[1], "w"))
' "$payload"
  echo "creating provider service ${SCHEMA_FQN}.${PROVIDER} (target ${MODEL}, key from secret ${SECRET})"
  create model-provider-service "$PROVIDER"
fi

# 2. Model service: what callers address. Inference table + rate limit + routing to the provider.
if databricks ai-gateway get-model-service "model-services/${SCHEMA_FQN}.${SERVICE}" >/dev/null 2>&1; then
  echo "model service ${SCHEMA_FQN}.${SERVICE} exists, leaving it as is"
  warn_if_other_model get-model-service "model-services/${SCHEMA_FQN}.${SERVICE}"
else
  SCHEMA_FQN="$SCHEMA_FQN" PROVIDER="$PROVIDER" SERVICE="$SERVICE" MODEL="$MODEL" RPM="$RPM" python3 -I -c '
import json, os, sys
e = os.environ
json.dump({
  "comment": "Serverless Fireworks chat through Unity Gateway",
  "config": {
    "inference_table": {"parent": "schemas/" + e["SCHEMA_FQN"], "table_name_prefix": e["SERVICE"]},
    "rate_limits": [{"key": "RATE_LIMIT_KEY_SERVICE", "renewal_period": "RATE_LIMIT_RENEWAL_PERIOD_MINUTE",
                     "requests": int(e["RPM"])}],
    "routing": {"destinations": [{
      "name": "fireworks-serverless",
      "destination_type": "DESTINATION_TYPE_EXTERNAL_FOUNDATION_MODEL",
      "external_model_config": {
        "model_provider_service": "model-provider-services/" + e["SCHEMA_FQN"] + "." + e["PROVIDER"],
        "target": {"model": e["MODEL"], "native_api_types": ["openai/v1/chat/completions"]}}}]}}
}, open(sys.argv[1], "w"))
' "$payload"
  echo "creating model service ${SCHEMA_FQN}.${SERVICE} (inference table ${SERVICE}_payload, ${RPM} requests per minute, shared)"
  create model-service "$SERVICE"
fi

# 3. Access for callers: EXECUTE on the model service, plus USE CATALOG and USE SCHEMA on its parents (without
# them the service looks like it doesn't exist). Never EXECUTE on the provider service: callers could call it
# directly, skipping the model service's rate limit and inference table.
if [[ -n "$PRINCIPAL" ]]; then
  grant() { P="$PRINCIPAL" PRIV="$1" python3 -I -c 'import json,os; print(json.dumps({"changes":[{"principal":os.environ["P"],"add":[os.environ["PRIV"]]}]}))'; }
  databricks grants update catalog "${SCHEMA_FQN%%.*}" --json "$(grant USE_CATALOG)" >/dev/null
  databricks grants update schema "$SCHEMA_FQN" --json "$(grant USE_SCHEMA)" >/dev/null
  databricks grants update model_service "${SCHEMA_FQN}.${SERVICE}" --json "$(grant EXECUTE)" >/dev/null
  echo "granted USE CATALOG, USE SCHEMA and EXECUTE on ${SCHEMA_FQN}.${SERVICE} to ${PRINCIPAL}"
fi

# 4. Register the model as a Unity Catalog entity. Needs CREATE EXTERNAL METADATA on the metastore, which many
# users don't have, so a failure here is reported and skipped; the serving path works without it.
if databricks external-metadata get-external-metadata "$METADATA" >/dev/null 2>&1; then
  echo "external metadata ${METADATA} exists"
elif databricks external-metadata create-external-metadata "$METADATA" OTHER model \
       --url "https://app.fireworks.ai/models/${ACCT}/${MODEL_ID}" >/dev/null 2>&1; then
  echo "registered external metadata ${METADATA}"
else
  echo "skipped external metadata ${METADATA}: needs CREATE EXTERNAL METADATA on the metastore (optional)"
fi

echo "done. Try it:"
echo "  UC_SCHEMA=${SCHEMA_FQN} python3 scripts/query_gateway.py 'What is 42 - 20?'"
