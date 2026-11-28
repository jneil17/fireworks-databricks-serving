# SRV1 Serve a serverless Fireworks model through Unity Gateway

Status: WORKS
Evidence type: TESTED
Tested on: AWS us-west-2, Premium workspace
Date: 2026-11-24

What we tried: a custom provider service (OpenAI-compatible) plus a model service routing to the
serverless model `accounts/fireworks/models/deepseek-v4p1-flash-1017`, with an inference table and a
60 requests-per-minute limit, then one chat completion through the gateway.

The one gotcha that matters (TESTED): for a custom provider the gateway forwards to `base_url` exactly
as given and appends nothing. With `https://api.fireworks.ai/inference/v1` every request dies upstream:

```
404 {"error_code":"ENDPOINT_NOT_FOUND","message":"Model Provider Service returned error with status code 404: Path not found: /v1. ..."}
```

The fix is the full endpoint: `https://api.fireworks.ai/inference/v1/chat/completions`.

An equivalent fix, used in the companion fine-tuning repo: keep `base_url` at `.../inference/v1` and set
`endpoint_route: chat/completions` on the provider target. Each was tested on its own; the combination was not.

Result (TESTED): first request through `POST /ai-gateway/mlflow/v1/chat/completions` with
`model = <catalog>.<schema>.fw_serverless_chat` returned 200 in 998 ms. "What is 42 - 20? Answer with
just the number." -> `22`.

Caveats:

- The key can come from a Unity Catalog secret (TESTED 2026-11-27): create the secret with
  `databricks secrets-uc create-secret`, then set `"api_key": {"secret_reference": {"name":
  "secrets/<catalog>.<schema>.<secret>"}}`. A request through such a provider returned 200. Workspace secret
  scopes can't be referenced, and other field names (`api_key.secret`, ...) are rejected with "plaintext must be a
  non-empty inline value". An inline `plaintext` key also works; it is input-only and does not round-trip on
  reads (TESTED 2026-11-24).
- `allow_all_targets: false` is enforced: a model not on the provider's target list returns
  `403 "Model '...' is not configured on the custom model provider service ..."`. TESTED.
- Calling the provider service directly (not through a model service) needs the header
  `Databricks-Model-Provider-Service: <catalog>.<schema>.<provider>`; the slash form is rejected with
  "Invalid Unity Catalog name ... Must be a three-part name". TESTED.
- Some Fireworks models return the answer in `reasoning_content` rather than `content`. TESTED with the
  same model from a serverless notebook.

Doc links: https://docs.databricks.com/aws/en/ai-gateway/create-model-provider-services/

Script: ../../scripts/serverless_setup.sh, ../../scripts/query_gateway.py
Screenshots: ../screenshots/SRV1_model_service_overview.png, ../screenshots/SRV1_provider_service.png,
../screenshots/SRV1_lineage_graph.png
Cost of the test ($): about 0.01 (one serverless request)
