#!/usr/bin/env bash
# The verification checklist: does every requirement of the project really work
# on the cluster that is running now? Changes nothing except one test task, which
# it deletes, and one test pod that never starts.
#
#   bash tests/verify.sh          # quick checklist (~1-2 minutes)
#   bash tests/verify.sh --full   # + backup/restore drill, chaos tests, HPA load test (~15 minutes)
set -uo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash on Windows: don't rewrite /api/... into a Windows path
cd "$(dirname "$0")/.."
NS=production
OK=0; BAD=0
section() { echo; echo "--- $*"; }
check() {   # check "description" command...
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then echo "  PASS  $name"; OK=$((OK+1)); else echo "  FAIL  $name"; BAD=$((BAD+1)); fi
}
# Retry for up to N seconds: metrics need a few scrapes after a fresh install
eventually() { local end=$(( $(date +%s) + $1 )); shift
  until "$@"; do [ "$(date +%s)" -lt "$end" ] || return 1; sleep 5; done; }
jp() { kubectl get "$@"; }

# HTTP through the Kubernetes API server, so no port-forward is needed
app()  { kubectl get --raw "/api/v1/namespaces/$NS/services/frontend:80/proxy$1"; }
prom() { kubectl get --raw "/api/v1/namespaces/monitoring/services/kube-prometheus-stack-prometheus:9090/proxy/api/v1/$1"; }
# The first number a PromQL query returns (empty if there is no result)
value() { prom "query?query=$1" | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p'; }
at_least() { local v; v=$(value "$1"); [ -n "$v" ] && awk "BEGIN{exit !($v >= $2)}"; }

echo "Cluster: $(kubectl config current-context)"

section "Node separation"
nodes_of() { jp pods -n $NS -l "app.kubernetes.io/name=$1" --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}'; }
only_on_role() {   # every running pod of app $1 sits on a node with role=$2
  local n found=0
  for n in $(nodes_of "$1"); do found=1; [ "$(jp node "$n" -o jsonpath='{.metadata.labels.role}')" = "$2" ] || return 1; done
  [ $found = 1 ]; }
on_two_nodes() { [ "$(nodes_of "$1" | sort -u | grep -c .)" -ge 2 ]; }
taint_blocks() {   # a pod that asks for the db node without a toleration must stay Pending
  kubectl delete pod taint-check -n $NS --ignore-not-found
  kubectl run taint-check -n $NS --image=busybox:1.37 --restart=Never \
    --overrides='{"spec":{"nodeSelector":{"role":"db"}}}' -- true
  eventually 30 sh -c "kubectl get pod taint-check -n $NS -o jsonpath='{.status.conditions[0].message}' | grep -q 'untolerated taint'"
  local r=$?; kubectl delete pod taint-check -n $NS --wait=false; return $r; }
db_taint() { jp nodes -l role=db -o jsonpath='{.items[*].spec.taints[*].key}={.items[*].spec.taints[*].value}' | grep -q 'workload=database'; }
check "db node has the taint workload=database"            db_taint
check "database runs on the db node"                       only_on_role postgresql db
check "backend runs only on app nodes"                     only_on_role backend app
check "frontend runs only on app nodes"                    only_on_role frontend app
check "backend replicas are on different nodes"            on_two_nodes backend
check "frontend replicas are on different nodes"           on_two_nodes frontend
check "an ordinary pod is refused by the db node"          taint_blocks

section "Helm releases"
for r in kube-prometheus-stack:monitoring metrics-server:kube-system vpa:vpa s3-local:storage database:$NS backend:$NS frontend:$NS; do
  check "${r%%:*} is deployed" sh -c "helm status ${r%%:*} -n ${r##*:} | grep -q 'STATUS: deployed'"
done

section "Application (Nginx -> API -> PostgreSQL)"
title="verify-$(date +%s)"
page()   { app / | grep -qi taskflow; }
create() { kubectl exec -n $NS deploy/frontend -c nginx -- wget -q -O - --header 'Content-Type: application/json' \
             --post-data "{\"title\":\"$title\"}" http://127.0.0.1:8080/api/tasks | grep -q "$title"; }
listed() { app /api/tasks | grep -q "$title"; }
in_db()  { [ "$(sql "SELECT count(*) FROM tasks WHERE title='$title'")" = 1 ]; }
sql()    { kubectl exec -n $NS database-postgresql-0 -c postgresql -- sh -c \
             "PGPASSWORD=\$(cat /opt/bitnami/postgresql/secrets/password) psql -h 127.0.0.1 -U app -d tasks -tAc \"$1\""; }
check "the web page loads"                                 page
check "a new task is created through Nginx"                create
check "the task comes back from the API"                   listed
check "the task is really in PostgreSQL"                   in_db
sql "DELETE FROM tasks WHERE title='$title'" >/dev/null 2>&1

section "Monitoring"
rules() { local r a; r=$(prom rules); for a in BackendHighErrorRate BackendDown PostgresDown PostgresDiskAlmostFull DatabaseBackupFailed DatabaseBackupTooOld; do
            grep -q "\"name\":\"$a\"" <<<"$r" || return 1; done; }
dashboards() { [ "$(jp configmap -n $NS -l grafana_dashboard=1 -o name | grep -c .)" -ge 3 ]; }
grafana() { kubectl get --raw "/api/v1/namespaces/monitoring/services/kube-prometheus-stack-grafana:80/proxy/api/health" | grep -q '"database": *"ok"'; }
check "Prometheus scrapes the backend"                     eventually 120 at_least 'sum(up{namespace="production",service="backend"})' 2
check "Prometheus scrapes the frontend (nginx exporter)"   eventually 120 at_least 'sum(nginx_up{namespace="production"})' 2
check "Prometheus scrapes PostgreSQL"                      eventually 120 at_least 'sum(pg_up{namespace="production"})' 1
check "our 6 alert rules are loaded"                       eventually 120 rules
check "Grafana is healthy"                                 grafana
check "our 3 dashboards exist"                             dashboards

section "Autoscaling and availability"
hpa_ok() { [ "$(jp hpa "$1" -n $NS -o jsonpath='{.spec.minReplicas}-{.spec.maxReplicas}')" = 2-10 ] &&
           jp hpa "$1" -n $NS -o jsonpath='{.status.conditions[?(@.type=="ScalingActive")].status}' | grep -q True; }
vpa_off() { [ "$(jp vpa -n $NS -o jsonpath='{range .items[*]}{.spec.updatePolicy.updateMode}{"\n"}{end}' | grep -c '^Off$')" -ge 3 ]; }
for a in backend frontend; do
  check "$a HPA is 2-10 pods and reads metrics"            eventually 120 hpa_ok $a
  check "$a has a PodDisruptionBudget"                     jp pdb $a -n $NS
done
check "VPA gives recommendations only (Off) for 3 services" vpa_off

section "Backups and secrets"
suspended() { [ "$(jp cronjob database-restore -n $NS -o jsonpath='{.spec.suspend}')" = true ]; }
no_secret_in_git() { ! git grep -nIE '(password|secret_access_key) *[:=] *"?[A-Za-z0-9/+]{16,}' -- values charts infra; }
check "daily backup CronJob exists"                        jp cronjob database-backup -n $NS
check "restore template exists and never runs by itself"   suspended
check "no password is written in values/, charts/, infra/" no_secret_in_git

if [ "${1:-}" = "--full" ]; then
  section "Backup -> delete everything -> restore"
  bash tests/backup-restore-test.sh $NS; check "backup and restore drill" test $? -eq 0
  section "Chaos tests"
  bash tests/chaos-test.sh $NS;          check "chaos tests" test $? -eq 0
  section "HPA under load (waits up to 5 minutes)"
  kubectl delete -f tests/load-test.yaml --ignore-not-found >/dev/null
  kubectl apply -f tests/load-test.yaml >/dev/null
  scaled() { local n; n=$(jp deploy backend -n $NS -o jsonpath='{.status.readyReplicas}'); echo "  ready backend pods: $n" >&2; [ "$n" -gt 2 ]; }
  if eventually 300 scaled; then r=0; else r=1; fi
  check "load made the HPA add backend pods" test $r -eq 0
  kubectl delete -f tests/load-test.yaml >/dev/null
fi

echo
echo "RESULT: $OK passed, $BAD failed"
[ "$BAD" -eq 0 ]
