# REG1 Register a Fireworks model in Unity Catalog

Status: WORKS
Evidence type: TESTED
Tested on: AWS us-west-2, Premium workspace
Date: 2026-11-24

What we tried: register the serverless model `accounts/fireworks/models/deepseek-v4p1-flash-1017` as an
external metadata object so it appears as a governed entity in Unity Catalog.

Command:

```
databricks external-metadata create-external-metadata fireworks_model_deepseek_v4p1_flash_1017 OTHER model \
  --url "https://app.fireworks.ai/models/fireworks/deepseek-v4p1-flash-1017"
```

Result (TESTED): created, id `9050e654-...`, `entity_type: model`, `system_type: OTHER`, owner = the
creating user. It appears in Catalog Explorer under the metastore's external metadata.

Caveats:

- The command is top-level `databricks external-metadata ...`. `databricks catalogs external-metadata ...`
  is a nonexistent path and fails silently inside a script if you add `|| echo` (TESTED).
- A serverless model has no Unity Catalog training input, so there is no lineage edge to write. When the
  model is fine-tuned from a UC table, add the edge with
  `create-external-lineage-relationship --json` (covered in the training-side repo).

Doc links: https://docs.databricks.com/aws/en/data-governance/unity-catalog/external-lineage/

Cost of the test ($): 0
