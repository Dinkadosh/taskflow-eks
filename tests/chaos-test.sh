#!/usr/bin/env bash
# Chaos tests: break things on purpose and MEASURE what users would feel.
#
# A "probe" pod calls the app through the whole chain (Nginx -> API -> Postgres)
# 5 times a second during each experiment. Every request is logged OK or FAIL.
#
#   1. kill one backend pod      expect: 0 failed requests
#   2. kill one frontend pod     expect: 0 failed requests
#   3. drain an app node         expect: 0 failed requests, pods move to the other
#                                        app node, never onto the db node
#   4. kill the database pod     expect: short outage (one DB instance), the DB comes
#                                        back on the db node with ALL its data, and the
#                                        app recovers by itself - no human needed
#
# Usage:  bash tests/chaos-test.sh [namespace]          (default: production)
# Needs at least 2 nodes labeled role=app (for the drain test).
set -euo pipefail
NS=${1:-production}
RUN=$(date +%s)
FAILED=0

say()  { echo; echo "=== $*"; }
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; FAILED=1; }

# ---------- the probe: a tiny pod that calls the app 5x per second ----------
probe_start() {
  kubectl delete pod chaos-probe -n "$NS" --ignore-not-found --wait=true >/dev/null
  kubectl run chaos-probe -n "$NS" --image=busybox:1.37 --restart=Never --quiet -- sh -c '
    while true; do
      if wget -q -T 2 -O /dev/null http://frontend/api/tasks; then r=OK; else r=FAIL; fi
      echo "$(date +%s) $r"; sleep 0.2
    done' >/dev/null
  kubectl wait --for=condition=Ready pod/chaos-probe -n "$NS" --timeout=60s >/dev/null
  sleep 3   # a few OK requests first = the "before" baseline
}

# Prints: ok fail outage_seconds  (outage = first FAIL to last FAIL)
probe_stop() {
  local log; log=$(kubectl logs chaos-probe -n "$NS")
  kubectl delete pod chaos-probe -n "$NS" --wait=false >/dev/null
  local ok fail first last
  ok=$(grep -c ' OK$' <<<"$log" || true)
  fail=$(grep -c ' FAIL$' <<<"$log" || true)
  first=$(grep ' FAIL$' <<<"$log" | head -1 | cut -d' ' -f1 || true)
  last=$(grep ' FAIL$' <<<"$log" | tail -1 | cut -d' ' -f1 || true)
  local outage=0
  [ -n "$first" ] && outage=$(( last - first + 1 ))
  echo "$ok $fail $outage"
}

report() {   # name ok fail outage
  echo "requests OK: $2   FAILED: $3   outage: ${4}s"
}

wait_ready() { kubectl rollout status "$1" -n "$NS" --timeout=180s >/dev/null; }

sql() {
  kubectl exec -n "$NS" database-postgresql-0 -c postgresql -- sh -c \
    "PGPASSWORD=\$(cat /opt/bitnami/postgresql/secrets/password) psql -h 127.0.0.1 -U app -d tasks -tAc \"$1\""
}

APP_NODES=$(kubectl get nodes -l role=app -o jsonpath='{.items[*].metadata.name}')
DB_NODE=$(kubectl get nodes -l role=db -o jsonpath='{.items[0].metadata.name}')
echo "app nodes: $APP_NODES   db node: $DB_NODE"

# ======================================================== 1 + 2: kill one pod
for app in backend frontend; do
  say "Kill one $app pod"
  probe_start
  victim=$(kubectl get pod -n "$NS" -l "app.kubernetes.io/name=$app" -o jsonpath='{.items[0].metadata.name}')
  echo "deleting $victim"
  kubectl delete pod "$victim" -n "$NS" --wait=true >/dev/null
  wait_ready "deployment/$app"
  sleep 5
  read -r ok f outage < <(probe_stop)
  report "$app" "$ok" "$f" "$outage"
  if [ "$f" -eq 0 ]; then pass "users saw no errors"; else fail "$f requests failed while one $app pod died"; fi
done

# ======================================================== 3: drain an app node
say "Drain an app node (only our app pods are evicted, like a node going down for maintenance)"
node=$(echo "$APP_NODES" | tr ' ' '\n' | tail -1)
probe_start
echo "draining $node"
kubectl drain "$node" --pod-selector='app.kubernetes.io/name in (backend,frontend)' \
  --ignore-daemonsets --delete-emptydir-data --timeout=180s >/dev/null
wait_ready deployment/backend
wait_ready deployment/frontend
sleep 5
read -r ok f outage < <(probe_stop)
kubectl uncordon "$node" >/dev/null
report drain "$ok" "$f" "$outage"
on_db=$(kubectl get pods -n "$NS" -l 'app.kubernetes.io/name in (backend,frontend)' \
          -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | grep -c "^$DB_NODE$" || true)
on_drained=$(kubectl get pods -n "$NS" -l 'app.kubernetes.io/name in (backend,frontend)' \
          -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | grep -c "^$node$" || true)
kubectl get pods -n "$NS" -l 'app.kubernetes.io/name in (backend,frontend)' -o wide | awk '{print "  " $1, $3, $7}'
if [ "$f" -eq 0 ]; then pass "users saw no errors during the drain"; else fail "$f requests failed during the drain"; fi
if [ "$on_db" -eq 0 ]; then pass "no app pod moved onto the db node (taint works)"; else fail "$on_db app pods landed on the db node"; fi
if [ "$on_drained" -eq 0 ]; then pass "no app pod left on the drained node"; else fail "$on_drained app pods still on $node"; fi

# Kubernetes never moves running pods back to a node that returned, so both replicas
# would stay on one node. A rolling restart spreads them again (no downtime).
for app in backend frontend; do
  kubectl rollout restart "deployment/$app" -n "$NS" >/dev/null
  wait_ready "deployment/$app"
done

# ======================================================== 4: kill the database
say "Kill the database pod"
sql "INSERT INTO tasks (title, done, created_at) VALUES ('chaos-marker-$RUN', false, now())" >/dev/null
probe_start
start=$(date +%s)
kubectl delete pod database-postgresql-0 -n "$NS" --wait=true >/dev/null
kubectl wait --for=condition=Ready pod/database-postgresql-0 -n "$NS" --timeout=300s >/dev/null
# The app must come back by itself: wait until the probe sees 10 OK in a row
for i in $(seq 1 60); do
  if kubectl logs chaos-probe -n "$NS" --tail=10 | grep -q FAIL; then sleep 2; else break; fi
done
recovered=$(( $(date +%s) - start ))
read -r ok f outage < <(probe_stop)
report database "$ok" "$f" "$outage"
echo "time until the app answered normally again: ${recovered}s"
db_node_now=$(kubectl get pod database-postgresql-0 -n "$NS" -o jsonpath='{.spec.nodeName}')
marker=$(sql "SELECT count(*) FROM tasks WHERE title = 'chaos-marker-$RUN'")
if [ "$db_node_now" = "$DB_NODE" ]; then pass "database came back on the db node ($db_node_now)"; else fail "database is on $db_node_now"; fi
if [ "$marker" = "1" ]; then pass "no data lost (the disk survived the pod)"; else fail "data written before the crash is missing"; fi
if [ "$recovered" -lt 180 ]; then pass "app recovered by itself in ${recovered}s"; else fail "app took ${recovered}s to recover"; fi
sql "DELETE FROM tasks WHERE title LIKE 'chaos-marker-%'" >/dev/null

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL CHAOS TESTS PASSED"; else echo "SOME CHAOS TESTS FAILED"; exit 1; fi
