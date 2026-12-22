#!/usr/bin/env bash
# Deploy an image to an ECS service; roll back to the previous revision on failure.
# UNTESTED against real AWS.
# Required env: CLUSTER SERVICE IMAGE HEALTH_URL
# Optional env: SIMULATE_FAILURE=true forces the new release's health check to fail.
set -euo pipefail

running_revision() {
  aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" \
    --query 'services[0].taskDefinition' --output text
}

update_to() {
  aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" \
    --task-definition "$1" >/dev/null
}

wait_stable() {
  aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICE"
}

healthy() {
  curl --fail --silent --show-error --max-time 5 \
    --retry 5 --retry-delay 5 --retry-all-errors "$HEALTH_URL" >/dev/null
}

PREVIOUS=$(running_revision)
echo "Known-good revision: $PREVIOUS"

NEW_DEF=$(aws ecs describe-task-definition --task-definition "$PREVIOUS" \
  --query taskDefinition --output json |
  jq --arg image "$IMAGE" '
    .containerDefinitions[0].image = $image
    | del(.taskDefinitionArn, .revision, .status, .requiresAttributes,
          .compatibilities, .registeredAt, .registeredBy)')

NEW=$(aws ecs register-task-definition --cli-input-json "$NEW_DEF" \
  --query 'taskDefinition.taskDefinitionArn' --output text)
echo "New revision: $NEW"

release_ok() {
  update_to "$NEW" || return 1
  wait_stable || return 1
  # The circuit breaker may have restored the old revision already.
  [ "$(running_revision)" = "$NEW" ] || return 1
  [ "${SIMULATE_FAILURE:-false}" != "true" ] || return 1
  healthy
}

if release_ok; then
  echo "Release succeeded: $IMAGE"
  exit 0
fi

echo "::error::Release failed. Rolling back to $PREVIOUS"
update_to "$PREVIOUS"
if wait_stable && healthy; then
  echo "Rollback succeeded"
else
  echo "::error::Rollback failed. Page on-call."
fi
exit 1
