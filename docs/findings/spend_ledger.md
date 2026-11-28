# Spend ledger

Every cost-incurring action in this repo's tests, with the estimate given before running it.

| Date | Action | Estimate ($) | Actual ($) |
| --- | --- | --- | --- |
| 2026-11-24 | 1 serverless request through the gateway (SRV1) | 0.01 | not itemized (no public usage endpoint) |
| 2026-11-24 | Burst 1: 70 requests, 66 reached the provider (RATE1) | 0.02 | not itemized |
| 2026-11-24 | Burst 2: 70 requests, 18 reached the provider (RATE1) | 0.01 | not itemized |
| 2026-11-24 | A few retry calls capturing the 429 body | 0.01 | not itemized |
| 2026-11-24 | 3 Playground calls as the second identity (2 granted, 1 denied) | 0.01 | not itemized |

Total estimated: about $0.05 (estimates, not billed actuals). Gateway usage tracking on the Databricks side is billed separately
(DOCUMENTED, https://docs.databricks.com/aws/en/ai-gateway/usage-tracking/); the amount was not
measured. No deployment was created, so there are no GPU hours.

Actuals were not pulled per request; check usage in the Fireworks console (Settings, Billing).
