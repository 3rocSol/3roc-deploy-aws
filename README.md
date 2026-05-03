# 3ROC Desk — AWS Deployment Package

Deploy a complete, production-ready **3ROC Desk** MSP service desk platform to AWS in under 30 minutes.

## What Gets Deployed

| Component | AWS Service | Purpose |
|---|---|---|
| Frontend | ECS Fargate (0.5 vCPU / 1GB) | Next.js client portal |
| 12 Microservices | ECS Fargate (0.5 vCPU / 1GB each) | API gateway, auth, tickets, SLA, notifications, AI, KB, projects, billing, reports, files, admin |
| Database | Amazon RDS PostgreSQL 16 (db.t3.medium) | All persistent data |
| Cache | Amazon ElastiCache Redis 7 (cache.t3.micro) | Sessions, licence state, queues |
| Object Storage | Amazon S3 | File attachments, exports, backups |
| Secrets | AWS Secrets Manager | All credentials and keys |
| Container Images | Amazon ECR (13 repositories) | Docker images |
| Networking | VPC, ALB, Cloud Map | Private networking + service discovery |
| CDN + WAF | Amazon CloudFront + AWS WAF | Edge delivery + managed security rules |
| Observability | Amazon CloudWatch + Container Insights | Metrics, logs, alarms, dashboard |

**Estimated monthly cost:** ~$188/month (~£150/month) — see [Cost Estimate](#cost-estimate) below.

---

## Prerequisites

- AWS account with AdministratorAccess (or equivalent)
- AWS CLI installed and configured ([download](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html))
- Docker Desktop installed ([download](https://www.docker.com/products/docker-desktop))
- PowerShell 7+ (Windows) or Bash + openssl (Linux/macOS)
- **Valid 3ROC licence key** — obtain from [licence@3roc.co.uk](mailto:licence@3roc.co.uk)

---

## Quick Start (30 minutes)

### Windows (PowerShell)

```powershell
git clone https://github.com/3rocSol/3roc-deploy-aws.git
cd 3roc-deploy-aws
.\scripts\deploy.ps1
```

### Linux / macOS (Bash)

```bash
git clone https://github.com/3rocSol/3roc-deploy-aws.git
cd 3roc-deploy-aws
chmod +x scripts/deploy.sh
./scripts/deploy.sh
```

The script prompts for your company name, admin email, and licence key. Everything else is automated — secret generation, CloudFormation deployment, ECR image push, database migrations, and health checks.

---

## Azure vs AWS Service Mapping

| Azure Service | AWS Equivalent | Notes |
|---|---|---|
| PostgreSQL Flexible Server | Amazon RDS PostgreSQL 16 | db.t3.medium, 100GB gp3 |
| Azure Cache for Redis (C1) | ElastiCache Redis 7 | cache.t3.micro, single node |
| Azure Blob Storage | Amazon S3 | Versioned, AES-256 encrypted |
| Azure Key Vault | AWS Secrets Manager | One secret per credential |
| Azure Container Registry | Amazon ECR | 13 repositories, scan-on-push |
| Azure Container Apps | Amazon ECS on Fargate | 13 tasks, Cloud Map service discovery |
| App Service Plan | ECS Fargate (serverless) | No persistent VMs to manage |
| Application Insights | CloudWatch + Container Insights | Log groups, alarms, dashboard |
| Azure Front Door + WAF | CloudFront + AWS WAF | Managed rule sets: Common, SQLi, Bad Inputs |
| Azure VNet | Amazon VPC | Public/private/DB subnet tiers |

---

## Self-Hosted (Docker Compose)

If you prefer to run on your own infrastructure rather than AWS managed services:

```bash
cp config/.env.template .env
# Edit .env with your values
docker compose -f docker/docker-compose.yml -f docker/docker-compose.prod.yml up -d
```

See [docs/CONFIGURATION.md](docs/CONFIGURATION.md) for the full environment variable reference.

---

## Cost Estimate

Estimated AWS monthly cost for a standard MSP deployment in **eu-west-2 (London)**.

| Service | Specification | Est. Monthly (USD) |
|---|---|---|
| RDS PostgreSQL 16 | db.t3.medium, 100GB gp3, 7-day backup | ~$60 |
| ElastiCache Redis 7 | cache.t3.micro, single node | ~$15 |
| ECS Fargate | 13 tasks × 0.5 vCPU / 1GB, 1 replica | ~$80 |
| Amazon S3 | 100GB storage + requests | ~$3 |
| Amazon CloudFront | 100GB transfer out/month | ~$10 |
| AWS Secrets Manager | 10 secrets + 1M API calls | ~$5 |
| Amazon CloudWatch | Logs + metrics + Container Insights | ~$15 |
| NAT Gateway | 1 NAT, ~50GB processed | ~$5 |
| **Total estimate** | | **~$193/month** |

> **Approximately £150/month** at current USD/GBP rates.

### Cost Comparison

| Provider | Est. Monthly | Notes |
|---|---|---|
| AWS (this package) | ~£150 | eu-west-2 (London) |
| Azure (3roc-deploy-azure) | ~£180–£250 | uksouth region |

AWS is approximately **£30–£100/month cheaper** than the equivalent Azure deployment, primarily because ECS Fargate is cheaper than Azure Container Apps for this workload profile, and RDS db.t3.medium is cheaper than Azure PostgreSQL Flexible Server (General Purpose).

### Scaling Costs

| Scenario | Additional Cost |
|---|---|
| RDS Multi-AZ (HA) | +$60/month |
| 2× Fargate replicas per service | +$80/month |
| Additional NAT Gateways (HA) | +$35/month |
| CloudFront 1TB transfer | +$90/month |

---

## Post-Deployment

After deployment completes, the setup wizard runs automatically. It:

1. Validates your licence key
2. Creates your super-admin account
3. Creates your first organisation
4. Configures branding
5. Sends a test email

---

## Default AWS Region

The default region is **eu-west-2 (London)** — appropriate for UK MSPs processing UK customer data.

Override with the `REGION` environment variable or the `-Region` parameter:

```powershell
.\scripts\deploy.ps1 -Region us-east-1
```

```bash
REGION=ap-southeast-1 ./scripts/deploy.sh
```

---

## Updating

```powershell
# Update to a new version (re-runs CloudFormation update + image push)
.\scripts\deploy.ps1 -MspSlug "acme-it"
```

The CloudFormation `update-stack` will apply infrastructure changes, and new Docker images will be pushed to ECR. ECS performs rolling replacements with `minimumHealthyPercent: 100`.

---

## Destroying the Deployment

```bash
# WARNING: This will delete all resources. RDS and S3 use DeletionPolicy: Retain.
aws cloudformation delete-stack --stack-name 3roc-<msp-slug>
```

The RDS instance and S3 bucket are protected with `DeletionPolicy: Retain` — they survive stack deletion and must be removed manually if required.

---

## Useful Commands

```bash
# View live logs for any service
aws logs tail /3roc/<slug>/api-gateway --follow
aws logs tail /3roc/<slug>/auth-service --follow

# List running ECS services
aws ecs list-services --cluster ecs-3roc-<slug>-production

# Restart a specific service (force new deployment)
aws ecs update-service --cluster ecs-3roc-<slug>-production \
    --service api-gateway --force-new-deployment

# View CloudFormation stack events
aws cloudformation describe-stack-events --stack-name 3roc-<slug>

# Open CloudWatch dashboard
aws cloudwatch get-dashboard --dashboard-name 3roc-<slug>-production
```

---

## Documentation

| Doc | Description |
|---|---|
| [AWS-DEPLOYMENT.md](docs/AWS-DEPLOYMENT.md) | Detailed AWS deployment reference |
| [CONFIGURATION.md](docs/CONFIGURATION.md) | All environment variables explained |
| [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Common issues and AWS-specific fixes |

---

## Support

- **Licence issues:** [licence@3roc.co.uk](mailto:licence@3roc.co.uk)
- **Technical support:** [support@3roc.co.uk](mailto:support@3roc.co.uk)
- **Documentation:** [docs.3roc.co.uk](https://docs.3roc.co.uk)

---

*3ROC Desk is a product of 3ROC Technology Ltd. All rights reserved.*
