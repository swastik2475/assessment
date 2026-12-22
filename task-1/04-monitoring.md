# 4. Monitoring plan

All thresholds are starting points to tune after load testing. None of these alarms has been created or tested.

## Targets

| Target | Metric | Warning | Page | First action |
|---|---|---|---|---|
| p95 < 800 ms | ALB `TargetResponseTime`, p95 | > 600 ms, 3 of 5 one-minute points | > 800 ms, 3 of 5 one-minute points | Check task CPU, running count and DB pool wait. Scale out if tasks are busy. If the DB is the bottleneck, do **not** add tasks; inspect Performance Insights and locks. |
| 5xx < 1% | Ratio below | > 0.5%, 2 of 3 one-minute points | >= 1%, 2 of 3 one-minute points | Split ELB and target 5xx. If it began with a release, roll back. ELB 502/503/504: check healthy targets and timeouts. Target 500: check logs by `request_id` and RDS events. |

```text
errors = HTTPCode_ELB_5XX_Count + HTTPCode_Target_5XX_Count
total  = RequestCount + HTTPCode_ELB_5XX_Count     (approximation: ELB errors may not reach a target)
ratio  = 100 * errors / total
```

Use metric math with `FILL(metric, 0)`, `Sum` over 60 s, and alarm only when `total` >= 100 per minute, to avoid noise at very low traffic.

**Window report:** also evaluate both targets over 09:00 to 09:30 as a whole after each opening.

`TargetResponseTime` does not include the student's slow network. Add a synthetic canary (or browser timing) to see the client side.

## Supporting signals

| Signal | Threshold and window | First action |
|---|---|---|
| `UnHealthyHostCount` | >= 1 for 2 min | Read ECS stopped reason |
| `HealthyHostCount` during the window | < 10 for 2 min (schedule this alarm) | Check scaling events and AZ health |
| ECS CPU / memory | > 70% / > 80% for 5 min | Scale out; check for leaks |
| RDS CPU | > 75% for 5 min | Performance Insights, slow queries |
| `DatabaseConnections` | > 70% of `max_connections` for 3 min | Check pool size; stop scale-out |
| RDS `FreeStorageSpace` | < 20% | Increase storage |
| RDS failover event | any | Verify reconnection and error rate |

Alarms go to SNS and then to the on-call person. At 08:45 on opening day, check that 10 tasks are healthy.

## Following one request

1. The ALB adds `X-Amzn-Trace-Id`. The API uses it as `request_id` (creating one if missing) and returns it in the response.
2. The API writes JSON logs to CloudWatch, and OpenTelemetry sends spans to X-Ray: request, DB pool wait, insert, select.
3. A student reports the ID shown on the error screen, and the team searches for it.

Example (illustrative data):

```json
{"ts":"2027-01-01T03:31:04.120Z","request_id":"Root=1-abc-123","route":"POST /jobs/{job_id}/applications","event":"request_received","student_ref":"9f2c41d8a7b3","task":"a1b2"}
{"ts":"2027-01-01T03:31:04.161Z","request_id":"Root=1-abc-123","event":"db_insert","duration_ms":18,"outcome":"duplicate"}
{"ts":"2027-01-01T03:31:04.170Z","request_id":"Root=1-abc-123","event":"request_completed","status":200,"duration_ms":50}
```

CloudWatch Logs Insights:

```text
fields @timestamp, event, status, outcome, duration_ms
| filter request_id = "Root=1-abc-123"
| sort @timestamp asc
```

## Protecting student data

- Never log names, emails, phone numbers, request or response bodies, tokens, cookies or SQL parameter values.
- `student_ref` is an HMAC of the student ID with a key in Secrets Manager. A plain hash could be guessed from sequential IDs.
- Log route templates, not full URLs. Never put personal data in URLs, because ALB access logs record them.
- Check PostgreSQL logging settings so that errors and slow-query logs do not record parameter values or row details.
- Restrict log access by IAM, encrypt logs and keep them 30 days.
