# OBS1 Observe: the inference table

Status: WORKS
Evidence type: TESTED
Tested on: AWS us-west-2, Premium workspace
Date: 2026-11-24

What we tried: enable the inference table on the model service and check what lands, how fast, and with
which fields.

Result (TESTED):

- The table is `<prefix>_payload` (here `<catalog>.<schema>.fw_serverless_chat_payload`). The prefix is
  immutable once set.
- First row landed within 30 s of the request. The docs allow up to about 1 hour of lag.
- After the rate-limit tests the table held 145 rows: 89 x 200 (avg latency 704 ms), 55 x 429, 1 x 502.
- Blocked (429) requests are logged too, so rate-limit enforcement is itself auditable.
- Every row carries: `event_time, request_id, invocation_id, request_tags, status_code, latency_ms,
  time_to_first_byte_ms, request, response, destination_type, destination_name, destination_model,
  requester, api_type, url, logging_error_codes, sampling_fraction, schema_version`.
- The `request` column holds the full prompt JSON and `response` the completion, so treat the table as
  sensitive data and keep it in a restricted schema.

Query:

```
SELECT status_code, COUNT(*) AS n, ROUND(AVG(latency_ms),0) AS avg_ms
FROM <catalog>.<schema>.fw_serverless_chat_payload GROUP BY status_code
```

Doc links: https://docs.databricks.com/aws/en/ai-gateway/inference-tables/

Screenshot: ../screenshots/OBS1_payload_table.png

Cost of the test ($): 0 (covered by the RATE1 requests)
