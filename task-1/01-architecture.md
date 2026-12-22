# 1. Deployment architecture

## Request flow

```mermaid
flowchart TB
    U[Student browser] -.->|"1. DNS query"| R53["Route 53 alias record"]
    U -->|"2. HTTPS 443"| ALB

    subgraph VPC["VPC 10.0.0.0/16 (ap-south-1)"]
        ALB["Application Load Balancer<br/>ACM certificate, nodes in both public subnets"]

        subgraph AZA["Availability Zone A"]
            PUBA["Public subnet 10.0.0.0/24<br/>ALB node"]
            APPA["Private app subnet 10.0.10.0/24<br/>ECS Fargate tasks<br/>+ VPC interface endpoints"]
            DBA["Private DB subnet 10.0.20.0/24<br/>RDS PostgreSQL primary"]
        end

        subgraph AZB["Availability Zone B"]
            PUBB["Public subnet 10.0.1.0/24<br/>ALB node"]
            APPB["Private app subnet 10.0.11.0/24<br/>ECS Fargate tasks<br/>+ VPC interface endpoints"]
            DBB["Private DB subnet 10.0.21.0/24<br/>RDS standby"]
        end

        ALB --- PUBA
        ALB --- PUBB
        PUBA -->|"HTTP 8080"| APPA
        PUBB -->|"HTTP 8080"| APPB
        APPA -->|"TLS 5432"| DBA
        APPB -->|"TLS 5432"| DBA
        DBA ==>|"synchronous replication"| DBB
    end
```

**AWS service access:** tasks use HTTPS 443 to interface endpoints in both AZs (ECR API, ECR Docker, CloudWatch Logs, Secrets Manager, X-Ray). ECR image layers come through the S3 gateway endpoint.

After an RDS failover the standby becomes primary and the same DNS endpoint points to it. The API must reconnect and re-resolve DNS.

## Subnets and routes

| Route table | Subnets | Destination | Target |
|---|---|---|---|
| public | 10.0.0.0/24, 10.0.1.0/24 | 10.0.0.0/16 | local |
| public | same | 0.0.0.0/0 | Internet Gateway |
| private-app | 10.0.10.0/24, 10.0.11.0/24 | 10.0.0.0/16 | local |
| private-app | same | S3 prefix list | S3 gateway endpoint |
| private-db | 10.0.20.0/24, 10.0.21.0/24 | 10.0.0.0/16 | local |

Private subnets have no default route. There is no NAT Gateway.

## Security groups (allowed ports and sources)

| Group | Inbound | Source | Outbound |
|---|---|---|---|
| `alb-sg` | 443 | 0.0.0.0/0 | 8080 to `app-sg` |
| `alb-sg` | 80 (redirects to 443) | 0.0.0.0/0 | none needed |
| `app-sg` | 8080 | `alb-sg` | 5432 to `db-sg`; 443 to `vpce-sg` and the S3 prefix list |
| `db-sg` | 5432 | `app-sg` | none needed |
| `vpce-sg` | 443 | `app-sg` | none needed |

No SSH port is open. Tasks have no public IP. RDS is not publicly accessible.

## Scaling

**Assumption to verify:** one task (0.5 vCPU, 1 GB) serves 40 req/s within the latency target.

| Period | Tasks | Reason |
|---|---|---|
| Normal | 2 (1 per AZ) | Covers 20 req/s with one AZ lost |
| 08:30 to 10:00 IST | minimum 10 (5 per AZ) | If one AZ fails, the other 5 still serve 200 req/s |
| Burst | maximum 20 | Target tracking |

- **Scheduled scaling** raises the minimum before 09:00. Reactive scaling alone would be too slow for a step from 20 to 200 req/s.
- **Target tracking:** CPU at 60% and `ALBRequestCountPerTarget` at 1500 requests per minute (25 req/s per task).
- **Health check:** ALB calls `/health/live`, which does not query the database, so a short DB failover does not restart every task.
- **Database:** `db.m6g.large`, Multi-AZ, non-burstable. Pool of 10 connections per task: 200 at 20 tasks, about 400 during a deployment. Check this against `max_connections`.
- **No releases** between 08:30 and 09:45 IST.
- **Before opening day:** load test at 200 req/s with slow clients and retries, then with one AZ's tasks stopped, and force an RDS failover.

A Multi-AZ failover can interrupt writes for roughly one to two minutes. Clients should retry with backoff and jitter; retries are safe (see `applications.sql`). A failover in the middle of the peak could exceed the 1% 5xx target for that window.

## IAM

| Role | Used by | Permissions |
|---|---|---|
| ECS execution role | ECS agent | Pull from the app's ECR repo, write to its log group, read its one DB secret |
| ECS task role | API process | Send traces and custom metrics only |
| GitHub deploy role (one per environment) | GitHub Actions via OIDC | Push images, register task definitions, update that environment's service, `iam:PassRole` for the two ECS roles only |

- GitHub uses short-lived OIDC credentials. No AWS access keys are stored.
- The role trust policy is restricted to this repository and the matching GitHub environment.
- The API's database user can read and write `applications` but cannot change the schema. Migrations use a separate user.
- Secrets live in Secrets Manager. RDS, snapshots and logs are encrypted.

## Cost trade-off: pre-scaling vs capacity all day

**Chosen:** run 10 tasks only from 08:30 to 10:00, and 2 otherwise.

- **Saves:** 8 idle tasks for about 22.5 hours a day. On days without an opening, the scheduled action can be disabled entirely.
- **Costs:** an unexpected surge outside the window depends on reactive scaling, so latency may rise for a few minutes.

VPC endpoints are also billed per AZ. They are used here instead of NAT Gateways to keep traffic private; compare both prices for the region before building. The database stays Multi-AZ at all times because removing it would break the availability requirement.
