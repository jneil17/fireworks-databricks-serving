# AUD1 Audit: system.access.audit

Status: WORKS WITH CAVEAT
Evidence type: TESTED (config-change events), DOCUMENTED (scope)
Tested on: AWS us-west-2, Premium workspace
Date: 2026-11-24

What we tried: find the gateway's actions in `system.access.audit`.

Result (TESTED): configuration changes are audited under `service_name = 'unityCatalog'`, for example
`createModelProviderService` rows with the actor's email, at create time. Grants show up as
`updatePermissions` rows.

Caveats:

- Individual inference requests do NOT appear in `system.access.audit`. Per-request records are the
  inference table's job (OBS1): every request in the inference table, every config change in the audit
  log.
- Lag: our own create and grant events had not landed when checked minutes later, while events from
  about 10 minutes earlier were visible. Budget for lag before claiming an event is missing.
- Reading `system.access.audit` needs account admin or a system-table grant.

Query:

```
SELECT event_time, action_name, user_identity.email AS actor
FROM system.access.audit
WHERE event_date >= current_date() - 1 AND action_name IN ('createModelService','createModelProviderService','updatePermissions')
ORDER BY event_time
```

Doc links: https://docs.databricks.com/aws/en/ai-gateway/observability/

Cost of the test ($): 0
