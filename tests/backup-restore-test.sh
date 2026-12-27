#!/usr/bin/env bash
# Backup & restore drill: "a backup you never restored is not a backup".
#
#   1. write a marker row          3. DISASTER: delete every row
#   2. run a backup (-> S3)        4. restore the newest backup from S3
#                                  5. check the data is exactly as before
#
# Usage:  bash tests/backup-restore-test.sh [namespace]      (default: production)
# Runs locally (minikube) and in CI (kind) - see .github/workflows/ci.yml
set -euo pipefail
NS=${1:-production}
RUN=$(date +%s)

# Run SQL inside the Postgres pod (the password is read from the file the
# Bitnami chart mounts from our Secret - it is never printed).
sql() {
  kubectl exec -n "$NS" database-postgresql-0 -c postgresql -- sh -c \
    "PGPASSWORD=\$(cat /opt/bitnami/postgresql/secrets/password) psql -h 127.0.0.1 -U app -d tasks -tAc \"$1\""
}

# Start a Job from a CronJob template and wait for it; print its logs either way.
run_job() {
  local cronjob=$1 job="$1-$RUN"
  kubectl create job "$job" --from="cronjob/$cronjob" -n "$NS"
  if ! kubectl wait --for=condition=complete "job/$job" -n "$NS" --timeout=300s; then
    kubectl logs -n "$NS" "job/$job" --all-containers --prefix || true
    echo "FAIL: $job did not complete"; exit 1
  fi
  kubectl logs -n "$NS" "job/$job" --all-containers --prefix
}

echo "=== 1. Write a marker row"
sql "INSERT INTO tasks (title, done, created_at) VALUES ('backup-marker-$RUN', false, now())"
BEFORE=$(sql "SELECT count(*) FROM tasks")
echo "rows before backup: $BEFORE"

echo "=== 2. Backup -> S3"
run_job database-backup

echo "=== 3. Disaster: delete every row"
sql "DELETE FROM tasks"
test "$(sql 'SELECT count(*) FROM tasks')" = "0"
echo "rows now: 0"

echo "=== 4. Restore the newest backup from S3"
run_job database-restore

echo "=== 5. Verify"
AFTER=$(sql "SELECT count(*) FROM tasks")
MARKER=$(sql "SELECT count(*) FROM tasks WHERE title = 'backup-marker-$RUN'")
echo "rows after restore: $AFTER (before: $BEFORE), marker found: $MARKER"
test "$AFTER" = "$BEFORE"
test "$MARKER" = "1"

kubectl delete job "database-backup-$RUN" "database-restore-$RUN" -n "$NS" --wait=false >/dev/null
sql "DELETE FROM tasks WHERE title = 'backup-marker-$RUN'" >/dev/null   # leave no test data behind
echo "PASS: backup and restore work"
