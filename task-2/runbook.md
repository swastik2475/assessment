# Runbook: delayed delivery notifications (SQS → Lambda → partner)

[Diagram](diagram.md). Untested against AWS. **(A)** = assumption.

## 1. Impact and trend

| UTC | Backlog growth (In − Sent) | Attempts/s (Sent + 429) | 429 share | Oldest |
|---|---|---|---|---|
| 13:55 | 0/s | 30 | 0% | 8 s |
| 14:05 | +32/s | 79 | 39% | 146 s |
| 14:15 | +13/s | 87 | 75% | 410 s |
| 14:20 | +14/s | 89 | 76% | 530 s (4.4 × the 120 s limit) |

Backlog at 14:20: **about 27,000 and growing** (interpolated; assumes In/s is new messages only **(A)**; confirm in SQS).

**Observed:** concurrency 20 → 100 at 14:00; attempts exceed the 50/s limit; delivery fell to 21/s; the handler re-sends on 429 and returns success, so Lambda errors stay near zero.

**Hypotheses:** H1 (leading): the rollout exceeded the limit and the re-send loop sustains it. H2: rejected calls use up partner quota. H3: copies reset age and receive count, so `Oldest` understates delay.

**Does not add up:** 20 workers at 1 s cannot send 30/s (check duration, batch size). Fresh copies should not hit the receive limit, so the 61 DLQ messages need another cause (throttles, timeouts, bad payloads).

**Checks that could disprove H1**
1. Repeats should be *new* SQS message IDs with receive count 1. If they are the same ID with a rising count, the cause is redelivery (visibility timeout or failures), not the re-send loop. Logs Insights **(A: these fields are logged)**:
```text
filter ispresent(notification_id)
| stats count(*) as attempts, count_distinct(sqs_message_id) as copies,
        max(receive_count) as max_receives by notification_id
| filter attempts > 1 | sort attempts desc | limit 50
```
2. Ask the partner for the limit and request log since 13:55. If 429s began before 14:00, or the quota was cut or is shared with another client, H1 is not the full cause.

## 2. First 15 minutes

| Min | Action | Approval |
|---|---|---|
| 0–3 | Page service owner; name an incident commander (IC). Shadow records the timeline; on-call makes changes. | None |
| 3–5 | Record current settings and queue/DLQ retention. Do not purge or redrive. | None |
| 5–7 | Set the SQS event source **maximum concurrency to 40** (undo: restore 100). Do not use reserved concurrency: throttled messages can drift into the DLQ. | IC **(A)** |
| 7–12 | Watch attempts, sent and 429. Attempts above 50/s: lower to 30. Clean: raise toward 45. Run the two checks. | IC |
| 12–15 | Still looping: disable the event source mapping (messages wait; undo: enable). Contact partner and support team. Start the handler fix. | IC; code release needs owner review |

**Would 20 workers drain the queue? No.** About 20/s (30/s at the pre-rollout rate) is below the 35/s arriving. A cap of 40 is not a rate limit: fast 429s can still exceed 50/s. At 45 sent/s and 35 in/s, draining 27,000 takes **about 45 minutes**; at 40 sent/s, about 90.

## 3. Safe retries, duplicates and DLQ

- **Retry:** remove the re-send. On 429, set visibility using exponential backoff with jitter (honour `Retry-After`), then return the item in `batchItemFailures` (enable `ReportBatchItemFailures`). Limit all workers to 45 calls/s with a shared limiter. `maxReceiveCount` 10 **(A)**; visibility timeout ≥ 6 × function timeout.
- **Duplicates:** key on business `notification_id`, not the SQS message ID. Conditional write in DynamoDB (in progress with expiry → sent). Pass the key to the partner **(A: supported)**. After a timeout, check with the partner before resending.
- **DLQ, before replay:** check retention; sample without deleting; group by cause; drop already-sent or out-of-date notifications; fix bad payloads. After recovery replay 10, verify, then redrive at 5/s within the 45/s total.

**Dashboard:** in, sent, attempts, 429 share, visible and in-flight messages, age from original `created_at`, DLQ depth and causes, Lambda concurrency, throttles and duration.

| Alert (pages on-call) | Condition | First action |
|---|---|---|
| Delivery delay | SQS oldest age or `created_at` age > 120 s for 3 min | Compare in vs sent; check partner and concurrency |
| Partner throttling | 429 share > 5% for 3 min | Lower maximum concurrency; check limiter |

**Recovered when, for 15 minutes:** age from `created_at` < 120 s, visible messages < 200, 429 share < 1%, attempts ≤ 45/s and no new DLQ messages. Close only after every DLQ message has a decision and duplicate sends are reconciled.
