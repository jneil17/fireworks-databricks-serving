# Findings: govern a Fireworks model on Unity Catalog

What we tested and what happened, one file per control. Every claim is tagged TESTED (ran in a live workspace), DOCUMENTED (with a doc link) or UNKNOWN. Tested 2026-11-24, AWS us-west-2, Premium workspace, serverless Fireworks model
(no deployment, no GPU hours).

| Control | Result file | Status | One-line evidence |
| --- | --- | --- | --- |
| Register the model | [REG1](REG1_register.md) | WORKS | External metadata object, entity_type model |
| Serve through the gateway | [SRV1](SRV1_serve.md) | WORKS | First request 200 in 998 ms; base_url must include `/chat/completions` |
| Permissions | [PERM1](PERM1_permissions.md) | WORKS WITH CAVEAT | Grant works in the Playground; schema `ALL PRIVILEGES` also confers EXECUTE, so revoke at schema level |
| Rate limit | [RATE1](RATE1_rate_limit.md) | WORKS | 70 requests in 7.5 s -> 429 `REQUEST_LIMIT_EXCEEDED`, rejected in the gateway (`latency_ms` about 1) |
| Observe | [OBS1](OBS1_observe.md) | WORKS | First row within 30 s; 145 rows after the tests, including the 429s |
| Audit | [AUD1](AUD1_audit.md) | WORKS WITH CAVEAT | Config changes in `system.access.audit`; requests only in the inference table |

Open items:

- Per-user and token rate limits (config shape known, not tested).
- Guardrails / service policies on the model service (Beta; not tested).
- Move ownership from a personal account to a service principal before production.
