# PERM1 Permissions: who can call the model

Status: WORKS WITH CAVEAT
Evidence type: TESTED
Tested on: AWS us-west-2, Premium workspace
Date: 2026-11-24

What we tried: grant `EXECUTE` on the provider and model services to a second workspace identity
(a non-owner user), call the model from that identity in the Playground, then revoke and call
again.

Commands:

```
databricks grants update model-provider-service "<catalog>.<schema>.fireworks_serverless" \
  --json '{"changes":[{"principal":"<user@example.com>","add":["EXECUTE"]}]}'
databricks grants update model-service "<catalog>.<schema>.fw_serverless_chat" \
  --json '{"changes":[{"principal":"<user@example.com>","add":["EXECUTE"]}]}'
databricks grants get model-service "<catalog>.<schema>.fw_serverless_chat"
```

Result (TESTED):

- The grant lands and reads back as `EXECUTE`. Securable types are `model-service` and
  `model-provider-service`; the `ai-gateway/...` resource form is rejected with
  "No API found for 'PATCH /unity-catalog/permissions/ai-gateway/model-service/...'".
- With the grant, the second identity called the model from the gateway Playground and got `22` back
  for "What is 42 - 20?".
- After removing the explicit `EXECUTE`, the call STILL worked. `get-effective` showed why:
  `ALL PRIVILEGES` inherited from the schema also confers EXECUTE on services in that schema. A
  service-level revoke is not enough (TESTED).
- Removing `ALL PRIVILEGES` on the schema took effect. The same Playground call then failed with
  `InternalError {"error_code":"NOT_FOUND","message":"'<catalog>.<schema>.fw_serverless_chat' does not exist."}`
  (../screenshots/PERM1_playground_denied.png). To a caller without USE SCHEMA the object looks
  nonexistent rather than forbidden.
- All grants restored afterward; `get-effective` confirmed.

Caveats:

- Because schema `ALL PRIVILEGES` implies EXECUTE on the services inside it, grant schema access
  narrowly. Grant `USE SCHEMA` plus service-level `EXECUTE` rather than `ALL PRIVILEGES` on the schema.
- Callers need `USE CATALOG` and `USE SCHEMA`; without them the denial surfaces as a 404-style
  "does not exist", not a 403.
- Model Serving `CAN_QUERY` on a legacy endpoint does NOT grant Unity Gateway access; the gateway checks
  UC privileges. DOCUMENTED: https://docs.databricks.com/aws/en/ai-gateway/
- The service runs with the owner's rights; move ownership to a service principal before production.
- This test granted `EXECUTE` on both the provider and the model service. The scripts now grant the model
  service only: a provider service can be called directly (SRV1), and that path has no rate limit or
  inference table. A caller with only model-service `EXECUTE` has not been tested separately (UNKNOWN).

Screenshot: ../screenshots/PERM1_playground_denied.png,
../screenshots/PERM1_permissions_tab.png
Cost of the test ($): about 0.01 (the granted calls bill per token; the denied call is free)
