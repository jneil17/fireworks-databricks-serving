# Fireworks models on Databricks Unity Catalog: serving and governance

[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Serve a [Fireworks](https://fireworks.ai) model to your Databricks users through Unity Gateway, with Unity
Catalog deciding who can call it. Your users call the model with their Databricks identity. The Fireworks key
stays inside the gateway. Every request, including blocked ones, lands in an inference table, and a rate limit
caps traffic.

It uses a Fireworks serverless model, so you have no deployment to manage and no GPU hours: requests bill
per token. We estimate our full test run cost about $0.05.

Fine-tuning a model on Unity Catalog data instead? See the companion repo,
[fireworks-databricks-finetuning](https://github.com/jneil17/fireworks-databricks-finetuning).

![Request path: client with a Databricks token, Unity Gateway model service with EXECUTE check and rate limit, provider service holding the Fireworks key, Fireworks serverless model; inference table and audit log written by the gateway](docs/architecture.png)

## What you get

| Control | How | Result |
| --- | --- | --- |
| Register | External metadata object, so the model is a named entity in Unity Catalog | [REG1](docs/findings/REG1_register.md) |
| Serve | Custom provider service (holds the key) plus a model service (what callers address) | [SRV1](docs/findings/SRV1_serve.md) |
| Permissions | `EXECUTE` grants on the services | [PERM1](docs/findings/PERM1_permissions.md) |
| Rate limit | 60 requests per minute, enforced in the gateway before Fireworks is called (approximate over short bursts) | [RATE1](docs/findings/RATE1_rate_limit.md) |
| Observe | Inference table with requester, status, latency, prompt and response | [OBS1](docs/findings/OBS1_observe.md) |
| Audit | Config changes in `system.access.audit` | [AUD1](docs/findings/AUD1_audit.md) |

Everything was tested against a live AWS workspace on 2026-11-24; the scripts and the notebook were re-run end
to end on 2026-11-27. [docs/findings/](docs/findings/README.md) has the evidence, numbers and exact error texts
for each control.

## Prerequisites

- A Databricks workspace with Unity Catalog and Unity Gateway (model provider services and model services).
- A schema you own, or one where you have `USE CATALOG`, `USE SCHEMA` and permission to create services,
  connections and tables. Create one with `databricks schemas create fireworks_demo <catalog>`.
- Optional: `CREATE EXTERNAL METADATA` on the metastore, to register the model as a Unity Catalog entity. Setup
  skips this step with a message if you don't have it.
- A recent [Databricks CLI](https://docs.databricks.com/dev-tools/cli/install.html) with the `ai-gateway`
  commands, logged in with `databricks auth login`. Tested with v1.27.0.
- Python 3.9 or newer (standard library only).
- A [Fireworks API key](https://app.fireworks.ai/settings/users/api-keys).

## Quick start

From a laptop with the Databricks CLI:

```bash
git clone https://github.com/jneil17/fireworks-databricks-serving.git
cd fireworks-databricks-serving

# Store the Fireworks key as a Databricks secret once (the script and notebook read it from there)
databricks secrets create-scope fireworks
databricks secrets put-secret fireworks api_key   # paste the key at the prompt; overwrites an existing value

export UC_SCHEMA=<catalog>.<schema>         # or fill in .env from .env.example and: set -a; source .env; set +a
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
`CONFIRM_*` flag that defaults to `False`. It reads the Fireworks key from the same `fireworks/api_key` secret.

Prefer the UI? Create the provider service from Unity Gateway with the same settings: custom provider, base URL
`https://api.fireworks.ai/inference/v1/chat/completions`, your Fireworks key, and the model as the only target
([dialog screenshot](docs/screenshots/PROV1_dialog.png)). Leave header and query-parameter forwarding off.

Then call the model like any OpenAI-compatible endpoint, with a Databricks token:

```python
from openai import OpenAI
client = OpenAI(base_url="https://<workspace-host>/ai-gateway/openai/v1", api_key="<databricks-token>")
client.chat.completions.create(model="main.fireworks_demo.fw_serverless_chat",
                               messages=[{"role": "user", "content": "What is 42 - 20?"}])
```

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

**The base URL must be the full endpoint.** For a custom provider the gateway forwards to `base_url` exactly as
given and appends nothing. Use `https://api.fireworks.ai/inference/v1/chat/completions`. With
`https://api.fireworks.ai/inference/v1`, every request fails upstream with `404 Path not found: /v1`.

**Schema grants leak `EXECUTE`.** `ALL PRIVILEGES` on the schema also grants `EXECUTE` on every model service in
it, so revoking the service-level grant does not cut access. Grant `USE SCHEMA` plus service-level `EXECUTE`
instead. A caller without `USE SCHEMA` sees `NOT_FOUND ... does not exist`, not a 403.

**The key is inline at create time.** Custom providers can't reference a Databricks secret or a UC service
credential (as of November 2026), so the script reads your secret and passes the key in the create call. It is
input-only and never reads back. Anyone with `EXECUTE` on the model service can spend it.

**Requests are not in the audit log.** `system.access.audit` records config changes (creates, grants).
Per-request records live in the inference table, which holds raw prompts and responses. Keep it in a
restricted schema.

**Some models answer in `reasoning_content`.** The scripts check `content` first, then `reasoning_content`.

Before production, transfer the services to a service principal, since they run with the owner's rights.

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
