# 2. CI/CD

Files: [pipeline.yml](pipeline.yml) and [deploy.sh](deploy.sh). To run them in GitHub, copy the YAML to `.github/workflows/pipeline.yml` and keep the script at `task-1/deploy.sh`.

## Successful release path

```mermaid
flowchart LR
    C[Commit to main] --> T[Tests] --> B["Build image once<br/>push to ECR"] --> S["Deploy digest to staging"]
    S --> SH{Staging healthy?}
    SH -->|yes| A[Manual approval] --> K["Record current task definition<br/>(known good)"]
    K --> P[Deploy same digest to production] --> PH{Production healthy?}
    PH -->|yes| OK[Release complete]
```

## Failed health check and rollback path

```mermaid
flowchart LR
    D[Deploy new digest] --> H{"ECS stable, running the new<br/>revision, and /health/ready OK?"}
    H -->|no| R["update-service to the recorded<br/>known-good task definition"]
    R --> W[Wait until stable] --> V{"/health/ready OK?"}
    V -->|yes| F["Old image serving<br/>pipeline marked FAILED"]
    V -->|no| I[Page on-call]
```

A staging failure stops the pipeline, so production is never touched.

## Design points

- **One image:** staging and production use the same digest. Nothing is rebuilt.
- **Known image:** the task definition revision that is running before the deploy records the exact image to return to.
- **Two layers of rollback:** the ECS deployment circuit breaker handles tasks that never become healthy; `deploy.sh` handles a failed readiness check.
- **Silent rollback trap:** ECS can become "stable" after rolling back by itself, so the script also compares the running revision with the new one.
- **Database changes:** use expand and contract migrations so the previous image still works. Image rollback does not undo schema changes.

## ECS service settings

`minimumHealthyPercent=100`, `maximumPercent=200`, deployment circuit breaker with rollback enabled, ALB deregistration delay 30 s.

## What is real and what is not

| Item | Status |
|---|---|
| Test commands (`make test`) | **PSEUDOCODE**: there is no application code |
| AWS resource names, role ARNs, URLs | **PLACEHOLDERS** set as GitHub variables |
| `deploy.sh` success, failed health and ECS self-rollback branches | Run locally against a **mock** `aws` and `curl` only |
| `pipeline.yml` | YAML syntax checked; **never run** in GitHub Actions |
| Real ECS, ECR, OIDC and ALB behaviour | **UNTESTED** |

To rehearse the rollback after deployment, run the workflow manually with `simulate_prod_failure` set to `true`.

## GitHub setup needed

Create environments `build`, `staging` and `production`. Set `AWS_ROLE_ARN` and `ECR_REPOSITORY` in each; add `ECS_CLUSTER`, `ECS_SERVICE` and `HEALTH_URL` (the `/health/ready` URL) in staging and production.
