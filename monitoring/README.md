# Project 10: Monitoring the Nest app with CloudWatch

Project 7 deploys the Nest app. Project 10 **watches** it: 8 CloudWatch alarms,
email alerts through SNS, and one dashboard, all in Terraform and applied by
the same pipeline after every healthy deploy.

**Like you're five:** the shop already has workers and a doorman. Now it gets
smoke alarms. Sensors watch the door, the workers and the storeroom. If
something goes wrong, an alarm rings and a message lands in your inbox. A big
screen by the door shows how busy and healthy the shop is.

```
ALB / ECS / RDS metrics -> CloudWatch alarms -> SNS topic -> your email
                        -> CloudWatch dashboard
```

## What gets added to your repo

| Path | What it is |
|---|---|
| `monitoring/backend.tf` | Its own state file (`nest/monitoring/terraform.tfstate`) + provider |
| `monitoring/variables.tf` | Region, project, environment, alert email |
| `monitoring/main.tf` | Looks up the app's ALB, target group, ECS service and RDS by name; SNS topic + email; 8 alarms |
| `monitoring/dashboard.tf` | One dashboard: alarm status, traffic, errors, response time, containers, database |
| `monitoring/outputs.tf` | Dashboard link, topic ARN, alarm names |
| `.github/workflows/nest-app.yml` | Your workflow + **Job 9: Apply monitoring**, and `monitoring/**` in the trigger paths |

Nothing in Project 7's Terraform or modules changes.

## The 8 alarms

| Alarm | Fires when | Why it matters |
|---|---|---|
| `nest-dev-site-down` | healthy targets < 1 for 2 minutes | The website is down. Also emails when it recovers. |
| `nest-dev-app-5xx-errors` | > 10 app 5xx in 5 minutes | The app is crashing on requests |
| `nest-dev-alb-5xx-errors` | > 10 ALB 5xx (502/503/504) in 5 minutes | Nothing healthy to send traffic to |
| `nest-dev-slow-responses` | average response > 2 s for 15 minutes | Users are waiting |
| `nest-dev-ecs-cpu-high` | container CPU > 80% for 15 minutes | Needs more capacity |
| `nest-dev-ecs-memory-high` | container memory > 80% for 15 minutes | Risk of the container being killed |
| `nest-dev-rds-cpu-high` | database CPU > 80% for 15 minutes | Slow queries or too much load |
| `nest-dev-rds-low-storage` | free storage < 10% of the disk | The database will stop writing when full |

`treat_missing_data = notBreaching`: when the app stack is destroyed there's no
data, and that doesn't send false "site down" emails.

## One-time setup

1. GitHub repo → **Settings → Secrets and variables → Actions → Variables** →
   New repository variable: `ALERT_EMAIL` = your email.
   (A variable, not in Git, so the email isn't in your public repo.)
2. Copy `monitoring/` into the root of `cicd-aws-project`, and replace
   `.github/workflows/nest-app.yml` with the one here.
   Check it says `TERRAFORM_ACTION: apply`.

## Run it

```bash
git add monitoring .github/workflows/nest-app.yml
git commit -m "Project 10: CloudWatch alarms, SNS email alerts and dashboard"
git push
```

The pipeline deploys the app as before (about 15-20 minutes), then Job 9
applies the monitoring and prints a table of alarm states.

**Then check your inbox** for *AWS Notification - Subscription Confirmation*
and click **Confirm subscription**. Until you do, alarms fire but no email is
sent. You only confirm once: the topic stays when you destroy the app.

## Prove it works

```bash
export AWS_PROFILE=iykeori AWS_REGION=us-east-1 AWS_PAGER=""

# 1. All 8 alarms exist and are OK (new alarms may show INSUFFICIENT_DATA for a few minutes)
aws cloudwatch describe-alarms --alarm-name-prefix nest-dev- \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table

# 2. Email path test (10 seconds): force the site-down alarm into ALARM
aws cloudwatch set-alarm-state --alarm-name nest-dev-site-down \
  --state-value ALARM --state-reason "Manual test of the email path"
#    -> email "ALARM: nest-dev-site-down"; it returns to OK at the next check (OK email)

# 3. Real outage test: take the app down on purpose
aws ecs update-service --cluster nest-dev-cluster --service nest-dev-service --desired-count 0
#    -> within about 3 minutes: site returns 503, email "ALARM: nest-dev-site-down"
aws ecs update-service --cluster nest-dev-cluster --service nest-dev-service --desired-count 1
#    -> a few minutes later: email "OK: nest-dev-site-down"
```

Open the dashboard: CloudWatch → Dashboards → `nest-dev-health`
(or `terraform output dashboard_url` in `monitoring/`).

## Destroy

- **App only** (normal): set `TERRAFORM_ACTION: destroy` and push, as before.
  Job 9 is skipped; the alarms and topic stay (about $0.80/month for 8 alarms;
  the dashboard is free). Next deploy re-points them at the new app.
- **Monitoring too** (when you retire the project): while the app is still up,
  ```bash
  cd monitoring
  export AWS_PROFILE=iykeori TF_VAR_alert_email=you@example.com
  terraform init && terraform destroy
  ```
  It must run while the app is up, because it looks the app up by name.

## Run it by hand instead (optional)

With the app stack up:
```bash
cd monitoring
export AWS_PROFILE=iykeori TF_VAR_alert_email=you@example.com
terraform init && terraform plan && terraform apply
```
