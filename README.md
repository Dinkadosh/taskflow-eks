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
| Operations | ExternalDNS + Route53, CronJob backups to S3 |

## Roadmap

- [x] **Phase 1** — Application, Dockerfiles, docker-compose, tests
- [x] **Phase 2** — Helm charts (frontend, backend, database wrapper) on a local 3-node minikube cluster with node separation
- [x] **Phase 3** — Helmfile (one-command deploy), Prometheus + Grafana dashboards + alerts, HPA (load-tested 2→10 pods) and VPA
- [x] **Phase 4** — CI/CD: tests, chart lint, image build + Trivy scan, e2e deploy on a 3-node kind cluster, publish to GHCR
- [ ] **Phase 5** — EKS infrastructure with Terraform (VPC, node groups, IRSA, S3, Secrets Manager)
- [ ] **Phase 6** — ExternalSecrets, ExternalDNS, Karpenter, backups to S3
- [ ] **Phase 7** — Full deployment from scratch + chaos testing

## CI/CD Pipeline

Every push and pull request runs [`.github/workflows/ci.yml`](.github/workflows/ci.yml):

```
test (pytest) ──┐
                ├─► build + Trivy scan ─► e2e on kind ─► publish to ghcr.io (main only)
lint (helm)   ──┘
```

- **Build once, deploy the same artifact:** images are built once, saved as artifacts, and the exact same images are tested and published.
- **Security gate:** Trivy fails the build on fixable CRITICAL CVEs (it caught real ones in the Nginx base image, see [docs/04-ci-cd.md](docs/04-ci-cd.md)).
- **Real Kubernetes test:** a throwaway 3-node kind cluster with the same app/db node separation; the pipeline checks the database lands on the db node and creates a task through Nginx → API → Postgres.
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

# Everything (Prometheus/Grafana, metrics-server, VPA, database, backend, frontend)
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

## Repository Layout

```
app/
  backend/     FastAPI service (health, readiness, metrics endpoints) + tests
  frontend/    Static UI served by Nginx, reverse-proxies /api to the backend
charts/
  frontend/    Deployment (+ nginx exporter sidecar), Service, Ingress, HPA, ServiceMonitor
  backend/     Deployment, ConfigMap, Secret reference, Service, Ingress, HPA, ServiceMonitor
  database/    Wrapper chart around Bitnami PostgreSQL (tolerations + required node affinity)
values/        Helmfile values: shared, local/ (minikube) and production/ (EKS)
tests/         Load test for the HPA, kind cluster config for CI
docs/          Design notes per phase
.github/workflows/ci.yml   CI/CD pipeline
helmfile.yaml.gotmpl   All releases + environments, deployed with one command
docker-compose.yml
```
