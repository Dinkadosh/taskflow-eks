# TaskFlow on EKS — Production-Grade Kubernetes Stack

[![CI](https://github.com/Dinkadosh/taskflow-eks/actions/workflows/ci.yml/badge.svg)](https://github.com/Dinkadosh/taskflow-eks/actions/workflows/ci.yml)

A three-tier application (Nginx frontend, FastAPI backend, PostgreSQL) deployed to **AWS EKS** the way production teams do it: Helm charts per service, one-command deployment with Helmfile, monitoring, autoscaling, automated backups, and secrets that never touch Git.

> The application is intentionally small. The focus of this project is the **infrastructure and operations** around it.

## Architecture

```
                 Route53 (ExternalDNS)
                        │
                 ALB Ingress Controller
                        │
   ┌──────── app-nodes (role=app) ────────┐   ┌──── db-nodes (role=db, tainted) ────┐
   │  Frontend (Nginx)  ──/api──►  Backend │──►│  PostgreSQL (Bitnami) + PVC         │
   │  HPA + VPA              HPA + VPA     │   │  Backup CronJob ──► S3 (lifecycle)  │
   └───────────────────────────────────────┘   └──────────────────────────────────────┘
   Prometheus + Grafana · ExternalSecrets ◄─ AWS Secrets Manager · Karpenter
```

## Tech Stack

| Area | Tools |
|---|---|
| Application | Python FastAPI, Nginx, PostgreSQL |
| Containers | Docker, docker-compose |
| Orchestration | Kubernetes (EKS), Helm, Helmfile |
| Infrastructure as Code | Terraform |
| Observability | Prometheus, Grafana, Alertmanager |
| Scaling | HPA, VPA, Karpenter |
| Security | ExternalSecrets + AWS Secrets Manager, IRSA, non-root containers |
| CI/CD | GitHub Actions, Trivy image scanning, kind (Kubernetes-in-Docker) e2e, GitHub Container Registry |
| Backups | CronJob `pg_dump` → S3 (SeaweedFS locally, AWS S3 + IRSA in production), tested restore |
| Operations | ExternalDNS + Route53 |

## Roadmap

- [x] **Phase 1** — Application, Dockerfiles, docker-compose, tests
- [x] **Phase 2** — Helm charts (frontend, backend, database wrapper) on a local 3-node minikube cluster with node separation
- [x] **Phase 3** — Helmfile (one-command deploy), Prometheus + Grafana dashboards + alerts, HPA (load-tested 2→10 pods) and VPA
- [x] **Phase 4** — CI/CD: tests, chart lint, image build + Trivy scan, e2e deploy on a 3-node kind cluster, publish to GHCR
- [x] **Phase 5** — Database backups: daily `pg_dump` CronJob to S3, one-command restore, backup alerts, and a backup → delete → restore drill that runs in CI
- [x] **Phase 6** — Chaos testing: pod kills, node drain and database kill under live traffic; the fixes they drove (PDB, topology spread, graceful shutdown) — runs in CI
- [ ] **Phase 7** — EKS infrastructure as code with Terraform (VPC, node groups, IRSA, S3 lifecycle, Secrets Manager), ExternalSecrets, ExternalDNS, Karpenter

> Phases 1–6 run entirely on a local cluster and in CI, at no cost. Every AWS-specific setting is already in `values/production/`.

## CI/CD Pipeline

Every push and pull request runs [`.github/workflows/ci.yml`](.github/workflows/ci.yml):

```
test (pytest) ──┐
                ├─► build + Trivy scan ─► e2e on kind ─► publish to ghcr.io (main only)
lint (helm)   ──┘
```

- **Build once, deploy the same artifact:** images are built once, saved as artifacts, and the exact same images are tested and published.
- **Security gate:** Trivy fails the build on fixable CRITICAL CVEs (it caught real ones in the Nginx base image, see [docs/04-ci-cd.md](docs/04-ci-cd.md)).
- **Real Kubernetes test:** a throwaway 3-node kind cluster with the same app/db node separation; the pipeline checks the database lands on the db node, creates a task through Nginx → API → Postgres, and runs a full backup → delete all rows → restore drill.
- **Traceable images:** `ghcr.io/dinkadosh/taskflow-backend:<commit-sha>` and `taskflow-frontend:<commit-sha>`, pushed with the short-lived `GITHUB_TOKEN` and least-privilege permissions.

## Run Locally

```bash
docker compose up --build
```

- App: http://localhost:8080
- API docs: http://localhost:8000/docs
- Metrics: http://localhost:8000/metrics

Backend tests (no Docker or database needed):

```bash
cd app/backend
python -m venv .venv && . .venv/bin/activate   # Windows: .venv\Scripts\activate
pip install -r requirements-dev.txt
pytest -q
```

## Run on Kubernetes (local, minikube)

A 3-node cluster that mirrors the EKS layout: two `role=app` nodes and one `role=db` node tainted `workload=database:NoSchedule`.

```bash
minikube start -p taskflow --driver=docker --nodes 3
kubectl label node taskflow taskflow-m02 role=app
kubectl label node taskflow-m03 role=db
kubectl taint node taskflow-m03 workload=database:NoSchedule

docker build -t taskflow-backend:1.0.0 app/backend
docker build -t taskflow-frontend:1.0.0 app/frontend
minikube -p taskflow image load taskflow-backend:1.0.0
minikube -p taskflow image load taskflow-frontend:1.0.0

kubectl create namespace production
kubectl create secret generic db-credentials -n production \
  --from-literal=username=app --from-literal=password=<pw> --from-literal=postgres-password=<admin-pw>

kubectl create namespace monitoring
kubectl create secret generic grafana-admin -n monitoring \
  --from-literal=admin-user=admin --from-literal=admin-password=<pw>

# Keys for the local S3 (same Secret in both namespaces: the storage and its client)
kubectl create namespace storage
for ns in storage production; do
  kubectl create secret generic backup-s3-credentials -n $ns \
    --from-literal=AWS_ACCESS_KEY_ID=<key> --from-literal=AWS_SECRET_ACCESS_KEY=<secret>
done

# Everything (Prometheus/Grafana, metrics-server, VPA, local S3, database + backups, backend, frontend)
# in dependency order, with one command:
helmfile -e local sync

kubectl get pods -n production -o wide   # DB on the db node, apps on app nodes
kubectl port-forward -n production svc/frontend 8080:80
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80
```

Load test (HPA scales the backend from 2 to 10 pods):

```bash
kubectl apply -f tests/load-test.yaml
kubectl get hpa -n production -w
```

## Backups & Restore

A daily CronJob dumps PostgreSQL (`pg_dump`, custom format, integrity-checked) and uploads it to S3. Restore is a suspended CronJob used as a template, so both are one command:

```bash
kubectl create job backup-now  --from=cronjob/database-backup  -n production
kubectl create job restore-now --from=cronjob/database-restore -n production   # newest backup, one transaction
bash tests/backup-restore-test.sh    # drill: backup -> delete every row -> restore -> verify
```

Locally, S3 is [SeaweedFS](https://github.com/seaweedfs/seaweedfs) (`charts/s3-local`), so the same `aws s3` commands run for free; on EKS only the endpoint and credentials change (IRSA instead of keys). Prometheus alerts fire if a backup fails or the last success is older than 26 hours. Details: [docs/05-backups-and-restore.md](docs/05-backups-and-restore.md).

## Chaos Testing

`tests/chaos-test.sh` breaks the system on purpose while a probe pod calls the app through Nginx → API → Postgres 5 times a second and counts failed requests:

| Experiment | First run | After the fixes |
|---|---|---|
| Kill a backend pod | 0 failed | 0 failed |
| Kill a frontend pod | 0 failed | 0 failed |
| Drain an app node | **2 failed** — all replicas sat on one node | **0 failed** |
| Kill the database pod | ~15 s outage, self-recovered, no data lost | ~14 s outage (single instance, by design), self-recovered, no data lost |

The fixes, now in both app charts: a **PodDisruptionBudget**, **topologySpreadConstraints** across app nodes (`DoNotSchedule` + `matchLabelKeys: [pod-template-hash]`), and a **preStop sleep** so the Service stops routing to a pod before it shuts down. Details: [docs/06-chaos-testing.md](docs/06-chaos-testing.md).

## Repository Layout

```
app/
  backend/     FastAPI service (health, readiness, metrics endpoints) + tests
  frontend/    Static UI served by Nginx, reverse-proxies /api to the backend
charts/
  frontend/    Deployment (+ nginx exporter sidecar), Service, Ingress, HPA, ServiceMonitor
  backend/     Deployment, ConfigMap, Secret reference, Service, Ingress, HPA, ServiceMonitor
  database/    Wrapper chart around Bitnami PostgreSQL (tolerations + required node affinity),
               backup CronJob + restore template
  s3-local/    SeaweedFS: S3-compatible storage for local/CI backups
values/        Helmfile values: shared, local/ (minikube) and production/ (EKS)
tests/         HPA load test, backup/restore drill, chaos tests, kind cluster config for CI
docs/          Design notes per phase
.github/workflows/ci.yml   CI/CD pipeline
helmfile.yaml.gotmpl   All releases + environments, deployed with one command
docker-compose.yml
```
