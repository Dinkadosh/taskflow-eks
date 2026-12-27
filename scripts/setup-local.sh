#!/usr/bin/env bash
# From nothing to a running system: cluster -> images -> secrets -> ONE helmfile sync.
#
#   bash scripts/setup-local.sh              # create the cluster and install everything
#   bash scripts/setup-local.sh --recreate   # DELETE the existing cluster first (and its data!)
#
# Needs: Docker (running), minikube, kubectl, helm + the helm-diff plugin, helmfile.
# Then check the result with:  bash tests/verify.sh
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE=taskflow
START=$(date +%s)
step() { echo; echo "=== $*"; }

step "0. Check the tools"
for t in docker minikube kubectl helm helmfile openssl; do
  command -v "$t" >/dev/null || { echo "missing tool: $t"; exit 1; }
done
docker info >/dev/null 2>&1 || { echo "Docker is not running - start Docker Desktop"; exit 1; }

if [ "${1:-}" = "--recreate" ]; then
  step "Delete the old cluster '$PROFILE'"
  minikube delete -p "$PROFILE"
elif docker ps -a --format '{{.Names}}' | grep -qx "$PROFILE"; then
  echo "Cluster '$PROFILE' already exists. Use --recreate to delete it and start clean."
  exit 1
fi

step "1. Create a 3-node cluster"
minikube start -p "$PROFILE" --driver=docker --nodes 3 --cpus 2 --memory 3072
kubectl config use-context "$PROFILE" >/dev/null
kubectl wait --for=condition=Ready nodes --all --timeout=180s

step "2. Two app nodes, one tainted database node"
kubectl label node "$PROFILE" "$PROFILE-m02" role=app --overwrite
kubectl label node "$PROFILE-m03" role=db --overwrite
kubectl taint node "$PROFILE-m03" workload=database:NoSchedule --overwrite

step "3. Build the images and load them into the cluster"
for svc in backend frontend; do
  # The tag is the chart's appVersion, so image and chart can never disagree
  tag=$(sed -n 's/^appVersion: *"\([^"]*\)".*/\1/p' "charts/$svc/Chart.yaml")
  docker build -q -t "taskflow-$svc:$tag" "app/$svc"
  minikube -p "$PROFILE" image load "taskflow-$svc:$tag"
  echo "taskflow-$svc:$tag loaded"
done

step "4. Create the secrets (random, only in the cluster, never printed)"
for ns in production monitoring storage; do kubectl create namespace "$ns"; done
kubectl create secret generic db-credentials -n production \
  --from-literal=username=app \
  --from-literal=password="$(openssl rand -hex 16)" \
  --from-literal=postgres-password="$(openssl rand -hex 16)"
kubectl create secret generic grafana-admin -n monitoring \
  --from-literal=admin-user=admin --from-literal=admin-password="$(openssl rand -hex 16)"
# The same S3 keys in both namespaces: the storage and the backup job that uses it
S3_ID=$(openssl rand -hex 10); S3_KEY=$(openssl rand -hex 20)
for ns in storage production; do
  kubectl create secret generic backup-s3-credentials -n "$ns" \
    --from-literal=AWS_ACCESS_KEY_ID="$S3_ID" --from-literal=AWS_SECRET_ACCESS_KEY="$S3_KEY"
done

step "5. Install EVERYTHING with one command: helmfile -e local sync"
helmfile -e local sync

step "Done in $(( ($(date +%s) - START) / 60 )) minutes"
kubectl get pods -n production -o wide
cat <<'TXT'

Check it:   bash tests/verify.sh
Open it:    kubectl port-forward -n production svc/frontend 8080:80                        -> http://localhost:8080
Grafana:    kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80   -> http://localhost:3000
  user admin, password:  kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d
TXT
