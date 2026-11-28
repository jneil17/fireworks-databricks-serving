# RATE1 Rate limit enforcement

Status: WORKS
Evidence type: TESTED
Tested on: AWS us-west-2, Premium workspace
Date: 2026-11-24

What we tried: a service-wide limit of 60 requests per minute on the model service, then 70 parallel
requests to force and capture the 429.

Result (TESTED):

- Burst 1: 70 requests in 7.5 s -> 66 x 200, 4 x 429.
- Burst 2 (immediately after): 70 requests -> 51 x 429, 18 x 200, 1 x 502.

The 429 body, verbatim:

```
{"error_code":"REQUEST_LIMIT_EXCEEDED","message":"User defined rate limit(s) exceeded for '<catalog>.<schema>.fw_serverless_chat'. Requests-per-minute (RPM) rate limit exceeded for endpoint"}
```

The inference table logs the 429s with `latency_ms` of about 1, so the limit is enforced inside the
gateway, before the upstream call; blocked requests cost nothing at the provider. Burst 1 let 66 of 70
requests through a 60-per-minute limit, so expect the limit to be approximate over short bursts (a re-run
on 2026-11-27 gave the same 66 x 200, 4 x 429).

Caveats:

- The single service-wide key (`RATE_LIMIT_KEY_SERVICE`) is shared by everyone. Per-user, per-group and
  token limits are also available (`RATE_LIMIT_KEY_USER`, token counts per renewal period); not tested
  here.
- One 502 appeared during the second burst (an upstream failure under load, not investigated). The
  inference table logged it, which is the point.

Script: ../../scripts/rate_limit_burst.py
Cost of the test ($): about 0.02 (the 200s bill per token; the 429s are free)
