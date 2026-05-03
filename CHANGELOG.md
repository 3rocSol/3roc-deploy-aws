# Changelog

## [1.0.0] — 2026-05-03

### Initial Release — AWS Deployment Package

Full production deployment package for 3ROC Desk on AWS (eu-west-2 / London).
AWS equivalent of the `3roc-deploy-azure` package.

#### Infrastructure (CloudFormation)
- Amazon VPC with public, private, and database subnet tiers across two AZs
- NAT Gateway for private subnet outbound internet access
- Amazon RDS PostgreSQL 16 (db.t3.medium, 100GB gp3, 7-day backups)
- Amazon ElastiCache Redis 7 (cache.t3.micro, single node)
- Amazon S3 (versioned, AES-256 encrypted, lifecycle policies)
- AWS Secrets Manager (one secret per credential, ECS task access via IAM)
- Amazon ECR (13 repositories, scan-on-push, 10-image lifecycle policy)
- Amazon ECS on Fargate (13 tasks: 12 backend microservices + 1 Next.js frontend)
- AWS Cloud Map (private DNS for ECS service-to-service communication)
- Application Load Balancer with path-based routing (API vs frontend)
- Amazon CloudFront distribution (CachingDisabled for API, AllViewer policy)
- AWS WAF (Common, SQLi, KnownBadInputs managed rule sets + rate limiting)
- IAM ECS Execution Role and Task Role with least-privilege policies
- CloudWatch log groups, dashboard, and alarms (RDS CPU, ALB 5xx)

#### Deployment Scripts
- `scripts/deploy.ps1` — Windows PowerShell 7+ one-click deployment
- `scripts/deploy.sh` — Linux / macOS Bash one-click deployment
- `scripts/health-check.ps1` — Windows health verification (13 checks)
- `scripts/health-check.sh` — Linux / macOS health verification

#### Self-Hosted
- `docker/docker-compose.yml` — full stack for bare-metal / local use
- `docker/docker-compose.prod.yml` — production resource limits overlay
- `config/.env.template` — environment variable reference

#### Cost
- Estimated ~$193/month (~£150/month) in eu-west-2
- ~£30–£100/month cheaper than equivalent Azure deployment
