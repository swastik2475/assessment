# Delivery notification flow

## Current (14:00 rollout)

```mermaid
flowchart LR
    P[Producers] --> Q[(SQS queue)]
    Q -->|concurrency 100| L[Lambda]
    L -->|"one call per message"| API["Partner API<br/>limit 50/s"]
    API -->|429| L
    L -->|"sends a new copy at once, returns success"| Q
    Q -.->|"ASSUMPTION: cause not yet known"| D[(DLQ)]
```

## Proposed

Dashed lines are assumptions or unverified paths. None of this is deployed.

```mermaid
flowchart TB
    P[Producers] --> Q[(SQS queue)]
    Q -->|"maximum concurrency 40 to 45"| L[Lambda]
    L <-->|"claim and mark sent"| I[(DynamoDB idempotency)]
    L -->|"shared limit 45/s"| API[Partner API]
    L -.->|idempotency key| API
    API -->|success| OK["Mark sent, message deleted"]
    API -->|429| B["Backoff with jitter<br/>change visibility, report item failed"]
    B -->|"same message returns later"| Q
    Q -->|"after 10 receives"| D[(DLQ)]
    D --> R["Manual review"]
    R -.->|"approved, 5/s redrive"| Q
    Q -.-> CW[CloudWatch alarms]
    L -.-> CW
    CW -.-> SNS["SNS or paging tool"]
    SNS -.-> OC[On-call engineer]
```
