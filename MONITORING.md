# Project 10: monitoring the Nest app with CloudWatch

The [monitoring/](monitoring/) folder watches the app that [the main pipeline](README.md) deploys. It creates 8 CloudWatch alarms, an SNS topic that emails you, and one dashboard. The pipeline applies it after every healthy deploy.

**In plain words:** the app gets smoke alarms. Sensors watch the front door, the app and the database, and you get an email when something goes wrong.

**Status:** deployed by the pipeline and confirmed working on 19 and 20 December 2026. The email path was tested. A real outage hasn't been tested yet.

```mermaid
flowchart LR
  alb[Load balancer] --> cw[CloudWatch metrics]
  ecs[ECS service] --> cw
  rds[(RDS)] --> cw
  cw --> al[8 alarms] --> sns[SNS topic] --> mail([Your email])
  cw --> dash[Dashboard<br/>nest-dev-health]
```

It has its own Terraform state and only reads the app stack, so a problem here can't change or roll back the app.

## Words used here

| Word | Meaning |
|---|---|
| CloudWatch | Amazon's monitoring service. It collects numbers (metrics) from the app |
| Alarm | A rule on one number, such as "average response over 2 seconds" |
| SNS topic | A mailing list that alarms send to |
| 5xx | Error answers from the server side, such as 500 and 503 |
| Target | One running copy of the app, as the load balancer sees it |

## The alarms

| Alarm | Fires when | What it tells you |
|---|---|---|
| `nest-dev-site-down` | Fewer than 1 healthy target for 2 minutes | Containers are running but failing health checks. Also emails when it recovers |
| `nest-dev-app-5xx-errors` | More than 10 app 5xx in 5 minutes | The app is crashing on requests |
| `nest-dev-alb-5xx-errors` | More than 10 load balancer 5xx in 5 minutes | There is nothing healthy to send traffic to |
| `nest-dev-slow-responses` | Average response over 2 s for 15 minutes | Users are waiting |
| `nest-dev-ecs-cpu-high` | Container CPU over 80% for 15 minutes | More capacity is needed |
| `nest-dev-ecs-memory-high` | Container memory over 80% for 15 minutes | The container may be killed |
| `nest-dev-rds-cpu-high` | Database CPU over 80% for 15 minutes | Slow queries or too much load |
| `nest-dev-rds-low-storage` | Free storage below 10% of the disk | The database stops writing when full |

## Before you start

- The app stack is running. Terraform finds the load balancer, ECS service and database **by name**, and fails if they don't exist.
- `bucket` in `backend.tf` is your own state bucket.
- To run by hand: Terraform 1.10 or newer and an AWS CLI profile.

## Deploy with the pipeline

1. In GitHub, go to **Settings → Secrets and variables → Actions → Variables** and add `ALERT_EMAIL` with your email address. A variable is readable in the job log.
2. Set `TERRAFORM_ACTION: apply` in `.github/workflows/nest-app.yml` and push. Job 9 runs after the health checks pass.
3. Open the email *AWS Notification - Subscription Confirmation* (check spam) and click **Confirm subscription**. Until you do, alarms fire but no email is sent.

## Or deploy by hand

```bash
cd monitoring
export AWS_PROFILE=<your-profile> AWS_REGION=us-east-1
export TF_VAR_alert_email=you@example.com
terraform init
terraform plan
terraform apply
terraform output dashboard_url
```

If your app uses other names, set `project_name`, `environment` and `region` (see `variables.tf`).

## Check that it works

```bash
export AWS_PROFILE=<your-profile> AWS_REGION=us-east-1 AWS_PAGER=""
```

**1. The alarms exist.** Expect 8 rows. New alarms show `INSUFFICIENT_DATA` for a few minutes, then `OK`.

```bash
aws cloudwatch describe-alarms --alarm-name-prefix nest-dev- \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

**2. Emails arrive.** Force one alarm on. You get an ALARM email, then an OK email when CloudWatch next checks the real metric. In this project's test the two emails were 11 seconds apart.

```bash
aws cloudwatch set-alarm-state --alarm-name nest-dev-site-down \
  --state-value ALARM --state-reason "Manual test of the email path"
```

**3. A real outage is noticed.** Stop the app, then send 20 requests:

```bash
aws ecs update-service --cluster nest-dev-cluster --service nest-dev-service --desired-count 0
sleep 120
for i in $(seq 20); do curl -s -o /dev/null -w '%{http_code}\n' https://www.<domain>; done   # 503
```

Expect an email for `nest-dev-alb-5xx-errors` within about 5 minutes. Then bring the app back:

```bash
aws ecs update-service --cluster nest-dev-cluster --service nest-dev-service --desired-count 1
```

Tests 1 and 2 have been run on this project. Test 3 has not been run yet.

## Good to know

- **`site-down` doesn't cover zero containers.** AWS reports `HealthyHostCount` only while targets are registered ([AWS docs](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/load-balancer-cloudwatch-metrics.html)). With no containers at all there is no data, and the alarm treats missing data as healthy. In that case `alb-5xx-errors` is the one that fires, and only if visitors arrive. A Route 53 health check on the site would close this gap.
- **Why missing data counts as healthy:** the alarms stay when the app is destroyed, and this stops them sending false alerts.
- **Cost:** about $0.80 a month for the 8 alarms while they exist.

## How it went live

These are the steps followed on 19 and 20 December 2026, with the real output. Account details are left out.

**1. The pipeline deployed the app, then the monitoring.** Job 9 ran after the health checks passed and took 18 seconds. The 11 resources are 8 alarms, the SNS topic, the email subscription and the dashboard.

```text
Running: 1 / Desired: 1
HTTP status: 200
Plan: 11 to add, 0 to change, 0 to destroy.
Apply complete! Resources: 11 added, 0 changed, 0 destroyed.
```

**2. All alarms started without data,** which is normal for new alarms. This is from the end of job 9:

```text
---------------------------------------------------
|                 DescribeAlarms                  |
+---------------------------+---------------------+
|  nest-dev-alb-5xx-errors  |  INSUFFICIENT_DATA  |
|  nest-dev-app-5xx-errors  |  INSUFFICIENT_DATA  |
|  nest-dev-ecs-cpu-high    |  INSUFFICIENT_DATA  |
|  nest-dev-ecs-memory-high |  INSUFFICIENT_DATA  |
|  nest-dev-rds-cpu-high    |  INSUFFICIENT_DATA  |
|  nest-dev-rds-low-storage |  INSUFFICIENT_DATA  |
|  nest-dev-site-down       |  INSUFFICIENT_DATA  |
|  nest-dev-slow-responses  |  INSUFFICIENT_DATA  |
+---------------------------+---------------------+
```

**3. A few minutes later, with the app running, all 8 were OK:**

```text
$ aws cloudwatch describe-alarms --alarm-name-prefix nest-dev- --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
------------------------------------
|          DescribeAlarms          |
+----------------------------+-----+
|  nest-dev-alb-5xx-errors   |  OK |
|  nest-dev-app-5xx-errors   |  OK |
|  nest-dev-ecs-cpu-high     |  OK |
|  nest-dev-ecs-memory-high  |  OK |
|  nest-dev-rds-cpu-high     |  OK |
|  nest-dev-rds-low-storage  |  OK |
|  nest-dev-site-down        |  OK |
|  nest-dev-slow-responses   |  OK |
+----------------------------+-----+
```

**4. The email subscription was confirmed.** Until then, AWS listed it as `PendingConfirmation`.

**5. The email path was tested** by forcing `site-down` on with the test 2 command. The app had already been destroyed by then, which doesn't affect this test: it checks alarm, SNS and email, not the outage detection.

```text
$ aws cloudwatch describe-alarm-history --alarm-name nest-dev-site-down \
    --history-item-type StateUpdate --max-items 5 \
    --query 'AlarmHistoryItems[].[Timestamp,HistorySummary]' --output table
------------------------------------------------------------------------------------
|                               DescribeAlarmHistory                               |
+-----------------------------------+----------------------------------------------+
|  2026-12-20T02:01:18.733000+00:00 |  Alarm updated from ALARM to OK              |
|  2026-12-20T02:01:07.944000+00:00 |  Alarm updated from OK to ALARM              |
|  2026-12-19T20:43:58.731000+00:00 |  Alarm updated from INSUFFICIENT_DATA to OK  |
+-----------------------------------+----------------------------------------------+
```

**6. Both emails arrived:**

```text
ALARM: "nest-dev-site-down" in US East (N. Virginia)
  Reason for State Change:  Manual test of the email path
  Timestamp:                Sunday 20 December, 2026 02:01:07 UTC

OK: "nest-dev-site-down" in US East (N. Virginia)
  Reason for State Change:  Threshold Crossed: no datapoints were received for 2 periods and 2 missing datapoints were treated as [NonBreaching].
  Timestamp:                Sunday 20 December, 2026 02:01:18 UTC
```

The real outage test (test 3) is still to do on the next deploy.

## Destroy

Destroying the app leaves the monitoring in place, and the next deploy points it at the new app.

To remove the monitoring, run this **while the app is still up**, because Terraform looks the app up by name:

```bash
cd monitoring
export AWS_PROFILE=<your-profile> TF_VAR_alert_email=you@example.com
terraform init
terraform destroy
```

## Files in `monitoring/`

| File | Purpose |
|---|---|
| `main.tf` | Finds the app's resources; creates the SNS topic, email subscription and 8 alarms |
| `dashboard.tf` | The dashboard: alarm status, traffic, errors, response time, containers, database |
| `variables.tf` | Region, project name, environment, alert email |
| `outputs.tf` | Dashboard link, topic ARN, alarm names |
| `backend.tf` | State location, provider and versions |
