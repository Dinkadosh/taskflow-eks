# TaskFlow — Production-Style Kubernetes Stack (EKS-ready)

[![CI](https://github.com/Dinkadosh/taskflow-eks/actions/workflows/ci.yml/badge.svg)](https://github.com/Dinkadosh/taskflow-eks/actions/workflows/ci.yml)

A three-tier application (Nginx frontend, FastAPI backend, PostgreSQL) run on Kubernetes the way production teams do it: Helm charts per service, one-command deployment with Helmfile, monitoring, autoscaling, tested backups, chaos tests, and secrets that never touch Git.

> The application is intentionally small. The focus of this project is the **infrastructure and operations** around it.

**What runs where:** everything runs and is tested on a local 3-node cluster (minikube), and the application, database and backups again on a throwaway cluster (kind) on every push. The AWS side (Terraform for EKS, ExternalSecrets, ExternalDNS, Karpenter) is written, validated and security-scanned, but **not applied**, to keep the project free.

| Measured, not assumed | |
|---|---|
| Clean install | Empty cluster to running system in 5 minutes, one `helmfile sync` |
| Verification | 35 automated checks pass ([`tests/verify.sh`](tests/verify.sh)) |
| Autoscaling | Backend scales 2 → 10 pods under load |
| Node drain, pod kills | 0 failed requests |
| Database kill | ~14 s outage, recovers by itself, no data lost |
| Backup | Backup → delete every row → restore, on every push |

![Backend dashboard during the load test: the HPA scaled to 10 pods](docs/images/grafana-backend.png)

## Architecture

The target layout on AWS. Locally the same charts run with SeaweedFS instead of S3, hand-made Secrets instead of Secrets Manager, and `kubectl port-forward` instead of the load balancer.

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
- [x] **Phase 4** — CI/CD: tests, chart lint, image build + Trivy scan, e2e deploy on a kind cluster, publish to GHCR
- [x] **Phase 5** — Database backups: daily `pg_dump` CronJob to S3, one-command restore, backup alerts, and a backup → delete → restore drill that runs in CI
- [x] **Phase 6** — Chaos testing: pod kills, node drain and database kill under live traffic; the fixes they drove (PDB, topology spread, graceful shutdown) — runs in CI
- [x] **Phase 7** — Terraform for EKS (VPC, app + tainted db node groups, IRSA, S3 lifecycle, Secrets Manager, Karpenter IAM) and the production add-ons (ExternalSecrets, ExternalDNS, Karpenter) — validated and security-scanned in CI, **not applied**
- [x] **Phase 8** — Clean install from an empty cluster with one command, and an automated verification checklist

> Everything runs at no cost: phases 1–6 on a local cluster and in CI, and the AWS code is checked by `terraform validate` and a Trivy IaC scan without touching an AWS account. Running it on AWS is `terraform apply` + `helmfile -e production sync` (see below).

## CI/CD Pipeline

Every push and pull request runs [`.github/workflows/ci.yml`](.github/workflows/ci.yml):

```
terraform (fmt, validate, Trivy scan) ─ runs on its own, no AWS access

test (pytest) ──┐
                ├─► build + Trivy scan ─► e2e on kind ─► publish to ghcr.io (main only)
lint (helm)   ──┘
```

- **Build once, deploy the same artifact:** images are built once, saved as artifacts, and the exact same images are tested and published.
- **Security gate:** Trivy fails the build on fixable CRITICAL CVEs (it caught real ones in the Nginx base image, see [docs/04-ci-cd.md](docs/04-ci-cd.md)).
- **Real Kubernetes test:** a throwaway kind cluster with the same app/db node separation; the pipeline checks the database lands on the db node, creates a task through Nginx → API → Postgres, runs a full backup → delete all rows → restore drill, and then the chaos tests.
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

Needs Docker, minikube, kubectl, Helm (with the helm-diff plugin) and Helmfile. On Windows, run it in Git Bash.

```bash
bash scripts/setup-local.sh     # cluster, labels + taint, images, random secrets, then one `helmfile -e local sync`
bash tests/verify.sh            # the checklist: node separation, app, monitoring, autoscaling, backups
bash tests/verify.sh --full     # + restore drill, chaos tests, load test (~15 min)
```

Open it:

```bash
kubectl port-forward -n production svc/frontend 8080:80                       # http://localhost:8080
kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80  # http://localhost:3000
```

| The app | Database dashboard |
|---|---|
| ![TaskFlow web page](docs/images/app.png) | ![PostgreSQL dashboard](docs/images/grafana-database.png) |

Details: [docs/08-clean-install-and-checklist.md](docs/08-clean-install-and-checklist.md).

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

## Infrastructure as Code (Terraform)

`infra/terraform/` builds the AWS side. It is **validated and scanned in CI but has not been applied** — the project deliberately stays free.

| File | Creates |
|---|---|
| `vpc.tf` | VPC across 2 AZs, public subnets (load balancers, NAT) and private subnets (all nodes), single NAT gateway |
| `eks.tf` | EKS cluster + `app` node group (`role=app`) and `db` node group (`role=db`, taint `workload=database:NoSchedule`) — the same layout as minikube, so the charts run unchanged; EBS CSI driver with IRSA |
| `backups.tf` | Private, encrypted S3 bucket; lifecycle Standard → IA (30 d) → Glacier (60 d) → delete (90 d); IRSA role allowed only `Get/PutObject` on `postgres/*` |
| `secrets.tf` | DB credentials in Secrets Manager + IRSA role for ExternalSecrets (read that one secret) |
| `dns.tf`, `karpenter.tf` | IRSA for ExternalDNS (only with a domain); Karpenter controller/node IAM, Pod Identity, SQS interruption queue |

The API endpoint only accepts `api_allowed_cidrs`, and a validation rule rejects `0.0.0.0/0` — added after the Trivy scan flagged an open endpoint. The remaining accepted findings are listed with their reasons in `infra/terraform/.trivyignore`.

```bash
cd infra/terraform && cp example.tfvars terraform.tfvars   # set your IP
terraform init && terraform plan && terraform apply        # ~$0.30/hour while running
$(terraform output -raw configure_kubectl)
helmfile -e production sync                                # after copying role ARNs into values/production/
terraform destroy                                          # when done
```

Details: [docs/07-terraform-and-aws.md](docs/07-terraform-and-aws.md).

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
  platform-aws/  EKS only: gp3 StorageClass, ExternalSecret, Karpenter EC2NodeClass + NodePool
infra/terraform/  VPC, EKS, S3 backups, IRSA roles, Secrets Manager, Karpenter IAM
values/        Helmfile values: shared, local/ (minikube) and production/ (EKS)
scripts/       setup-local.sh: from nothing to a running system
tests/         verify.sh checklist, HPA load test, backup/restore drill, chaos tests, kind config for CI
docs/          Design notes and interview Q&A per phase (Hebrew)
.github/workflows/ci.yml   CI/CD pipeline
helmfile.yaml.gotmpl   All releases + environments, deployed with one command
docker-compose.yml
```
