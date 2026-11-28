# Fireworks models on Databricks Unity Catalog: serving and governance

[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Serve a [Fireworks](https://fireworks.ai) model to your Databricks users through
[Unity Gateway](https://docs.databricks.com/aws/en/ai-gateway/) (Databricks' governed front door for model APIs),
with Unity Catalog deciding who can call it. Your users call the model with their Databricks identity. The Fireworks key
stays inside the gateway. Every request, including blocked ones, lands in an inference table, and a rate limit
caps traffic.

It uses a Fireworks serverless model, so you have no deployment to manage and no GPU hours: requests bill
per token. We estimate our full test run cost about $0.05.

| You want to | Use |
| --- | --- |
| Serve an off-the-shelf Fireworks model (serverless, per token) to your Databricks users | this repo |
| Fine-tune a model on a Unity Catalog table, then serve it | [fireworks-databricks-finetuning](https://github.com/jneil17/fireworks-databricks-finetuning) |
| Serve a model you already fine-tuned on Fireworks | the fine-tuning repo's `scripts/gateway_setup.sh` (see Choosing a model) |

![Request path: client with a Databricks token, Unity Gateway model service with EXECUTE check and rate limit, provider service holding the Fireworks key, Fireworks serverless model; inference table and audit log written by the gateway](docs/architecture.png)

## What you get

| Control | How | Result |
| --- | --- | --- |
| Register | External metadata object, so the model is a named entity in Unity Catalog | [REG1](docs/findings/REG1_register.md) |
| Serve | Custom provider service (holds the key) plus a model service (what callers address) | [SRV1](docs/findings/SRV1_serve.md) |
| Permissions | `EXECUTE` on the model service, plus `USE CATALOG` / `USE SCHEMA` | [PERM1](docs/findings/PERM1_permissions.md) |
| Rate limit | 60 requests per minute for the whole service, shared by every caller, enforced in the gateway before Fireworks is called (approximate over short bursts) | [RATE1](docs/findings/RATE1_rate_limit.md) |
| Observe | Inference table with requester, status, latency, prompt and response | [OBS1](docs/findings/OBS1_observe.md) |
| Audit | Config changes in `system.access.audit` | [AUD1](docs/findings/AUD1_audit.md) |

Everything was tested against a live AWS workspace on 2026-11-24; the scripts and the notebook were re-run end
to end on 2026-11-27. [docs/findings/](docs/findings/README.md) has the evidence, numbers and exact error texts
for each control.

## Prerequisites

- A Databricks workspace with Unity Catalog, in a region where
  [Unity Gateway](https://docs.databricks.com/aws/en/ai-gateway/) is available. Check with
  `databricks ai-gateway list-model-services --page-size 1`; an error there means it isn't enabled.
- A schema you own, or `USE CATALOG`, `USE SCHEMA`, `CREATE SERVICE` and `CREATE SECRET` on it (the inference
  table also needs `CREATE TABLE`). Create one with `databricks schemas create fireworks_demo <catalog>`.
- Callers need workspace access, `USE CATALOG`, `USE SCHEMA` and `EXECUTE` on the model service (setup grants
  these with `GRANT_PRINCIPAL`). Reading the audit log needs a grant on `system.access.audit`.
- Optional: `CREATE EXTERNAL METADATA` on the metastore, to register the model as a Unity Catalog entity. Setup
  skips this step with a message if you don't have it.
- A recent [Databricks CLI](https://docs.databricks.com/dev-tools/cli/install.html) with the `ai-gateway` and
  `secrets-uc` commands, logged in with OAuth (`databricks auth login --host <workspace-url> --profile <name>`).
  Tested with v1.27.0.
- Python 3.9 or newer (standard library only).
- A [Fireworks API key](https://app.fireworks.ai/settings/users/api-keys).

## Quick start

From a laptop with the Databricks CLI:

```bash
git clone https://github.com/jneil17/fireworks-databricks-serving.git
cd fireworks-databricks-serving

export DATABRICKS_CONFIG_PROFILE=<profile>  # the CLI profile for your workspace
export UC_SCHEMA=<catalog>.<schema>         # or fill in .env from .env.example and: set -a; source .env; set +a

bash scripts/store_fireworks_key.sh $UC_SCHEMA  # once: prompts for the key (hidden), stores it as a UC secret
bash scripts/serverless_setup.sh           # provider service, model service, inference table, rate limit, metadata
python3 scripts/query_gateway.py           # one request through the gateway -> "22"
python3 scripts/rate_limit_burst.py        # 70 parallel requests -> some 429 REQUEST_LIMIT_EXCEEDED
bash scripts/teardown.sh                   # lists the services, asks, deletes them (the inference table is kept)
```

To let others call it, set `GRANT_PRINCIPAL` (a user, group or service principal) before setup, or grant
`EXECUTE` on the model service yourself. Grant it on the model service only: `EXECUTE` on the provider service
lets callers call the provider directly and skip the rate limit and inference table.

Or in Databricks: import [`notebooks/govern_fireworks_on_uc.ipynb`](notebooks/govern_fireworks_on_uc.ipynb),
attach serverless compute, fill in the settings cell and run it top to bottom. It covers the same steps plus the
inference table, the audit log and a revoked grant. Each section that writes, spends or deletes is gated by a
`CONFIRM_*` flag that defaults to `False`. To get it into your workspace: Workspace, Import, then upload the
`.ipynb` (or clone this repo as a Git folder). Store the key first with `scripts/store_fireworks_key.sh`; the
notebook only references the secret.

Prefer the UI? Create the provider service from Unity Gateway with the same settings: custom provider, base URL
`https://api.fireworks.ai/inference/v1/chat/completions`, authentication type Secret pointing at your Unity
Catalog secret, and the model as the only target ([dialog screenshot](docs/screenshots/PROV1_dialog.png)).
Leave header and query-parameter forwarding off.

## Concepts in one minute

- **Provider service:** holds the Fireworks endpoint and key, and lists which models may be called. Nobody but the
  owner should call it directly.
- **Model service:** what callers address, as `<catalog>.<schema>.<service>`. It routes to the provider and adds
  the rate limit, the inference table and the `EXECUTE` check.
- **Inference table:** `<service>_payload` in the same schema, one row per request (requester, status, latency,
  prompt, response).
- **External metadata:** an optional Unity Catalog entry that registers the Fireworks model, for discovery and
  lineage.

## Calling it from your apps

Callers use a Databricks token, never the Fireworks key. Any OpenAI-compatible client works:

```python
from openai import OpenAI
client = OpenAI(base_url="https://<workspace-host>/ai-gateway/openai/v1", api_key="<databricks-token>")
resp = client.chat.completions.create(model="<catalog>.<schema>.fw_serverless_chat",
                                      messages=[{"role": "user", "content": "What is 42 - 20?"}])
print(resp.choices[0].message.content)
```

```bash
curl https://<workspace-host>/ai-gateway/openai/v1/chat/completions \
  -H "Authorization: Bearer $DATABRICKS_TOKEN" -H "Content-Type: application/json" \
  -d '{"model": "<catalog>.<schema>.fw_serverless_chat", "messages": [{"role": "user", "content": "hi"}]}'
```

- **Routes:** `/ai-gateway/openai/v1/...` (OpenAI clients) and `/ai-gateway/mlflow/v1/...` both work (tested).
- **Streaming:** `"stream": true` works on the OpenAI route and returns server-sent events (tested).
- **Tokens:** OAuth. For testing, a user's token (`databricks auth token`); for applications, a
  [service principal with OAuth M2M](https://docs.databricks.com/aws/en/dev-tools/auth/oauth-m2m) granted
  `EXECUTE` on the model service. Avoid personal access tokens.
- **SQL:** `ai_query()` can't call these services yet. We got "ai_query through UC Model Services is not enabled"
  (tested 2026-11-27).

| Error a caller sees | Meaning |
| --- | --- |
| `NOT_FOUND ... does not exist` | Missing `USE CATALOG`, `USE SCHEMA` or `EXECUTE` (Unity Catalog hides what you can't use) |
| `429 REQUEST_LIMIT_EXCEEDED` | Rate limit reached; retry after the minute |
| `403 Model '...' is not configured` | The model service points at a model the provider doesn't allow |
| `502` or `503` | Upstream unavailable, or a scaled-to-zero deployment starting (dedicated deployments only) |

## Choosing a model

Set `FW_MODEL` before the first setup. Any Fireworks serverless chat model works
(`accounts/fireworks/models/<id>`, see the [model library](https://fireworks.ai/models)). For a model you
fine-tuned and deployed on Fireworks (target `accounts/<acct>/models/<model>#accounts/<acct>/deployments/<id>`,
billed by GPU time while a replica runs), use `scripts/gateway_setup.sh` from the
[fine-tuning repo](https://github.com/jneil17/fireworks-databricks-finetuning): that path is the one we tested for
deployment targets.

Setup leaves existing services alone and warns if they point at a different model. To switch an existing service
in place (rate limit, grants and inference table stay):

```bash
M=accounts/fireworks/models/<new-model>
S=<catalog>.<schema>
databricks ai-gateway update-model-provider-service model-provider-services/$S.fireworks_serverless config.targets \
  --json "{\"config\": {\"targets\": [{\"model\": \"$M\", \"native_api_types\": [\"openai/v1/chat/completions\"]}]}}"
databricks ai-gateway update-model-service model-services/$S.fw_serverless_chat config.routing.destinations \
  --json "{\"config\": {\"routing\": {\"destinations\": [{\"name\": \"fireworks-serverless\", \"destination_type\": \"DESTINATION_TYPE_EXTERNAL_FOUNDATION_MODEL\", \"external_model_config\": {\"model_provider_service\": \"model-provider-services/$S.fireworks_serverless\", \"target\": {\"model\": \"$M\", \"native_api_types\": [\"openai/v1/chat/completions\"]}}}]}}}"
```

For several models, give each its own model service (rerun setup with a different `FW_MODEL`, `PROVIDER_NAME`
and `SERVICE_NAME`), so each gets its own limit and grants.

## Changing limits and access later

All of these change a live service in place:

```bash
S=<catalog>.<schema>.fw_serverless_chat
# Whole-service limit of 120/min, plus 20/min for one user or group (per-principal limits name the principal)
databricks ai-gateway update-model-service model-services/$S config.rate_limits --json '{"config": {"rate_limits": [
  {"key": "RATE_LIMIT_KEY_SERVICE", "renewal_period": "RATE_LIMIT_RENEWAL_PERIOD_MINUTE", "requests": 120},
  {"key": "RATE_LIMIT_KEY_USER", "principal": "<user-or-group>", "renewal_period": "RATE_LIMIT_RENEWAL_PERIOD_MINUTE", "requests": 20}]}}'
# Give a group access (grant groups, not individuals)
GRANT_PRINCIPAL=<group> bash scripts/serverless_setup.sh
```

## Before production

- Own the services with a service principal, not a person: they run with the owner's rights, and the owner must
  keep `READ SECRET` on the key's Unity Catalog secret
  (`databricks grants update secret <catalog>.<schema>.fireworks_api_key --json '{"changes": [{"principal": "<sp>", "add": ["READ_SECRET"]}]}'`).
- Grant groups, on the model service only. Avoid `ALL PRIVILEGES` on the schema (it grants `EXECUTE` on every
  service in it) and `EXECUTE` on the provider service (callers could skip the rate limit and inference table).
- The inference table holds raw prompts and responses: keep the schema restricted and decide on retention
  (for example a scheduled `DELETE` of old rows). The table name prefix can't be changed after creation.
- All teams spend one Fireworks key; attribute usage with the inference table's `requester` column.
- Guardrails and service policies on model services are in Beta and not covered here.

## What it costs

| Step | Cost |
| --- | --- |
| Creating the services, grants and metadata | $0 |
| One request through the gateway | under $0.01 (Fireworks per-token pricing) |
| Rate-limit burst, 70 requests | about $0.02; blocked requests never reach Fireworks |
| Inference table, audit queries | Databricks SQL or serverless compute time |

Gateway usage tracking is billed separately on the Databricks side
([docs](https://docs.databricks.com/aws/en/ai-gateway/usage-tracking/)). Itemized ledger:
[docs/findings/spend_ledger.md](docs/findings/spend_ledger.md).

## Gotchas

**The upstream URL must be the full endpoint.** The gateway calls `base_url` plus the target's optional
`endpoint_route`, and adds nothing else. Either form works (both tested): `base_url`
`https://api.fireworks.ai/inference/v1/chat/completions` with no route (used here), or `base_url`
`https://api.fireworks.ai/inference/v1` with `endpoint_route: chat/completions` (used in the fine-tuning repo).
With `.../inference/v1` and no route, every request fails with `404 Path not found: /v1`.

**Schema grants leak `EXECUTE`.** `ALL PRIVILEGES` on the schema also grants `EXECUTE` on every model service in
it, so revoking the service-level grant does not cut access. Grant `USE SCHEMA` plus service-level `EXECUTE`
instead. A caller without `USE SCHEMA` sees `NOT_FOUND ... does not exist`, not a 403.

**The key is a Unity Catalog secret, referenced, not copied.** The provider service stores
`api_key.secret_reference = secrets/<catalog>.<schema>.fireworks_api_key`; the gateway reads it at request time
under the service owner's access (tested 2026-11-27). Rotate the key by rerunning `store_fireworks_key.sh`; nothing
else changes. The owner must keep `READ SECRET` on it, and anyone with `EXECUTE` on the model service can spend it.
Passing the key inline (`api_key.plaintext`) also works, but isn't needed.

**Requests are not in the audit log.** `system.access.audit` records config changes (creates, grants).
Per-request records live in the inference table, which holds raw prompts and responses. Keep it in a
restricted schema.

**Some models answer in `reasoning_content`.** The scripts check `content` first, then `reasoning_content`.

**Teardown deletes by name.** It asks first, and leaves the external metadata object alone unless you set
`DELETE_METADATA=1`: that object is metastore-wide, may predate your setup, and deleting it also deletes its
lineage edges.

## What it looks like

| | |
| --- | --- |
| ![Model service overview: inference table and 60 QPM rate limit on](docs/screenshots/SRV1_model_service_overview.png) | ![Provider service: custom, one model available](docs/screenshots/SRV1_provider_service.png) |
| Model service with the inference table and the 60 requests-per-minute limit (shown as QPM) | Provider service; note the three-part `Databricks-Model-Provider-Service` header |
| ![Lineage graph: provider service -> model service -> payload table](docs/screenshots/SRV1_lineage_graph.png) | ![Sample rows in the payload table](docs/screenshots/OBS1_payload_table.png) |
| Lineage is automatic: provider upstream, inference table downstream | The inference table filling up |
| ![Permissions tab with EXECUTE](docs/screenshots/PERM1_permissions_tab.png) | ![Playground error after revoke: model service does not exist](docs/screenshots/PERM1_playground_denied.png) |
| Permissions are UC grants | The same call after access is removed |

## Layout

```
README.md                              this file
AGENTS.md                              instructions for coding agents (CLAUDE.md points here)
.env.example                           settings for the scripts; copy to .env
scripts/
  store_fireworks_key.sh               store or rotate the Fireworks key as a Unity Catalog secret (prompts, hidden)
  serverless_setup.sh                  provider service, model service, inference table, rate limit, grants, metadata
  query_gateway.py                     chat requests through the gateway
  rate_limit_burst.py                  parallel requests to trigger and capture the 429
  teardown.sh                          delete what setup created
  _gateway.py                          shared auth and request helper
notebooks/
  govern_fireworks_on_uc.ipynb         the same flow in Databricks, REST only, runs on CPU serverless
docs/
  architecture.html / .png             request path diagram (HTML is the source)
  findings/                            one file per control, tagged TESTED / DOCUMENTED / UNKNOWN
  screenshots/                         redacted UI captures
```

## License

[Apache 2.0](LICENSE)
