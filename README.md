# TaskFlow on EKS — Production-Grade Kubernetes Stack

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
| Operations | ExternalDNS + Route53, CronJob backups to S3 |

## Roadmap

- [x] **Phase 1** — Application, Dockerfiles, docker-compose, tests
- [ ] **Phase 2** — Helm charts (frontend, backend, database wrapper) on a local cluster
- [ ] **Phase 3** — Helmfile, Prometheus + Grafana, HPA/VPA (local)
- [ ] **Phase 4** — EKS infrastructure with Terraform (VPC, node groups, IRSA, S3, Secrets Manager)
- [ ] **Phase 5** — ExternalSecrets, ExternalDNS, Karpenter, backups to S3
- [ ] **Phase 6** — CI/CD pipeline
- [ ] **Phase 7** — Full deployment from scratch + chaos testing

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

## Repository Layout

```
app/
  backend/     FastAPI service (health, readiness, metrics endpoints) + tests
  frontend/    Static UI served by Nginx, reverse-proxies /api to the backend
docs/          Design notes per phase
docker-compose.yml
```
