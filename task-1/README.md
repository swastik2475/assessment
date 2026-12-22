# Task 1: AWS design for a college application API

| # | Deliverable | File |
|---|---|---|
| 1 | Deployment architecture, network, scaling, IAM, cost | [01-architecture.md](01-architecture.md) |
| 2 | CI/CD diagrams, pipeline and deploy script | [02-cicd.md](02-cicd.md), [pipeline.yml](pipeline.yml), [deploy.sh](deploy.sh) |
| 3 | Schema, safe retries, query, index, restore test | [applications.sql](applications.sql) |
| 4 | Monitoring, alarms, request tracing | [04-monitoring.md](04-monitoring.md) |

**Load:** 20 req/s normal, 200 req/s for 30 minutes from 09:00 IST.
**Targets:** survive one AZ failure, p95 < 800 ms, 5xx < 1%.

**Status:** design only. Nothing has been deployed to AWS. Capacity figures are assumptions until load tested.

**Assumptions:** region `ap-south-1`; the API is stateless, listens on 8080 and needs no public internet access; authentication is verified inside the API without calling an external service.
