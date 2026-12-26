# Project 7: a CI/CD pipeline that deploys a Laravel app to AWS ECS Fargate

Push to `main`, and GitHub Actions builds the AWS infrastructure, builds and scans a Docker image, deploys it to ECS Fargate, checks that the site works, and rolls back by itself if it doesn't. One setting tears everything down again.

**In plain words:** you save a code change, and robots do the rest: build, check, publish and test. If the new version is broken, they put the old one back.

**Status:** deployed and confirmed working on 19 December 2026, then destroyed to stop the cost. The real output is in [How it went live](#how-it-went-live).

- **Infrastructure:** Terraform 1.17.3, using reusable modules from [terraform_module_git](https://github.com/iykeori/terraform_module_git)
- **App:** "Nest", a ready-made online shop with many sellers (a Laravel script built on the Botble CMS), on PHP 8.4 with a MySQL database on RDS. It is the sample app, and the work in this project is the pipeline and cloud setup around it
- **AWS login:** GitHub OIDC. No AWS keys are stored in GitHub.
- **Monitoring:** CloudWatch alarms, email alerts and a dashboard, documented in [MONITORING.md](MONITORING.md)

## Architecture

```mermaid
flowchart LR
  user([Visitor]) --> r53[Route 53<br/>www record]
  user -->|HTTPS| alb[Application Load Balancer<br/>public subnets, 80 redirects to 443]
  acm[ACM certificate] -.-> alb
  alb -->|HTTP 80| ecs[ECS Fargate task<br/>private app subnets]
  ecs -->|MySQL 3306 over TLS| rds[(RDS MySQL<br/>private data subnets)]
  fly[Flyway EC2<br/>runs once, then stops] -->|loads the schema| rds
  s3[(S3: SQL file)] --> fly
  ecr[ECR image] --> ecs
  ecs --> logs[CloudWatch Logs]
```

The VPC (`10.0.0.0/16`) has six subnets across two Availability Zones. Only the load balancer faces the internet. Private servers reach out through a NAT gateway, and you reach the Flyway server through an EC2 Instance Connect Endpoint.

## What the pipeline does

The workflow is [.github/workflows/nest-app.yml](.github/workflows/nest-app.yml).

```mermaid
flowchart LR
  j1[1 Terraform] --> j2[2 Build, scan, push image]
  j2 --> j3[3 New task definition]
  j3 --> j4[4 Update service and wait]
  j4 --> j5[5 Site returns 200]
  j4 --> j6[6 Running = desired]
  j5 --> j9[9 Apply monitoring]
  j6 --> j9
  j4 -. fails .-> j7[7 Roll back]
  j5 -. fails .-> j7
  j6 -. fails .-> j7
  j7 --> j8[8 Slack message, always sent]
```

| Job | What happens |
|---|---|
| 1 | `terraform plan`, then `apply` or `destroy` |
| 2 | Builds the image, scans it with Trivy, pushes it to ECR as `nest:<commit SHA>` and `nest:latest` |
| 3 | Copies the current task definition, swaps in the new image, registers a new revision |
| 4 | Points the ECS service at the new revision and waits until it is stable |
| 5 and 6 | Checks `https://www.<domain>` returns 200, and that running tasks equal desired tasks |
| 7 | Runs only if 4, 5 or 6 failed: puts the previous revision back |
| 8 | Sends the result to Slack |
| 9 | Applies the CloudWatch alarms and dashboard, only after a healthy deploy |

A push starts the pipeline only if it changes the workflow file, `docker/nest-app/`, `terraform-modules/nest-app/` or `monitoring/`.

## Words used here

| Word | Meaning |
|---|---|
| CI/CD | Every code change is built, tested and deployed automatically |
| GitHub Actions | GitHub's own automation. It runs the steps in the workflow file on a temporary computer |
| Terraform | A tool that builds cloud resources from code files |
| Image, ECR | An image is the app packed with everything it needs. ECR is where AWS stores images |
| ECS Fargate | Runs the image without you managing servers |
| Task definition, revision | The recipe for running the app. Each change makes a new numbered revision, so you can go back |
| OIDC | Lets GitHub log in to AWS for a short time, with no stored keys |
| Trivy | Scans an image for known security problems |
| Flyway | Runs SQL files in order. Here it creates the database tables once |

## Before you start

**You need**

- An AWS account and an AWS CLI profile with admin rights (used once, to create the pipeline's role)
- A domain with a **public hosted zone in Route 53**
- Terraform 1.17.3, AWS CLI v2, `git`, `gh` (GitHub CLI) and `jq`
- A Slack [incoming webhook](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks/)
- **Your own app package and database script.** The Nest app is in a private repo, so bring a PHP/Laravel app that meets these rules:

| Item | Requirement |
|---|---|
| GitHub repo | Contains `<app>.zip` at its root, tracked with Git LFS |
| The zip | Unpacks to a folder named `<app>/` holding `index.php`, an `.htaccess` that sends requests to `public/`, a `.env` file, and the PHP dependencies (`vendor/`). The build doesn't run Composer |
| `.env` | Already has an `APP_KEY` and these keys: `APP_NAME`, `APP_URL`, `APP_DEBUG`, `DB_HOST`, `DB_DATABASE`, `DB_USERNAME`, `DB_PASSWORD`. The build fills in the values |
| `config/database.php` | Reads `MYSQL_ATTR_SSL_CA` (Laravel's default file does) |
| `app/Providers/AppServiceProvider.php` | The build replaces it with `docker/nest-app/AppServiceProvider.php`, which writes HTTPS links when `.env` has `APP_ENV=production`. Merge yours into that file if you customised it |
| SQL script | In an S3 bucket, with a Flyway name such as `V1__nest.sql` |

> **Run one Nest project at a time.** Projects 4, 5, 6 and 7 use the same resource names and the same `www` address, so destroy one before you build another.

> **Cost:** the NAT gateway, load balancer, RDS and Fargate task are billed by the hour. [Destroy](#destroy) the stack when you finish testing.

## Set it up (once)

Everything runs in `us-east-1`. Keep that region for your first run, because it is written in several files.

### 1. Get the code

```bash
git clone https://github.com/iykeori/cicd-aws-project.git
cd cicd-aws-project
gh repo create cicd-aws-project --private --source=. --remote=mine
export AWS_PROFILE=<your-profile> AWS_REGION=us-east-1 AWS_PAGER=""
```

Don't push yet.

### 2. Create the Terraform state bucket and lock table

```bash
aws s3api create-bucket --bucket <your-state-bucket>
aws s3api put-bucket-versioning --bucket <your-state-bucket> \
  --versioning-configuration Status=Enabled
aws dynamodb create-table --table-name terraform-state-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST
```

### 3. Store the secrets in AWS Secrets Manager

Create a file named `dev-secrets.json` **outside the repo**:

```json
{
  "username": "admin",
  "password": "<letters and digits only, 16 or more>",
  "dbname": "applicationdb",
  "personal_access_token": "<GitHub token that can read your app repo>"
}
```

```bash
aws secretsmanager create-secret --name dev-secrets --secret-string file://<path>/dev-secrets.json
rm <path>/dev-secrets.json
```

Use letters and digits only in the password: it passes through shell and `sed` commands that treat characters such as `|`, `&` and `$` specially. `username` and `dbname` must match `RDS_DB_USERNAME` and `RDS_DB_NAME` in the workflow.

### 4. Upload the SQL script

```bash
aws s3 cp V1__nest.sql s3://<your-bucket>/V1__nest.sql
```

### 5. Put your own values in the code

| File | Change |
|---|---|
| `terraform-modules/nest-app/backend.tf`, `oidc/backend.tf`, `monitoring/backend.tf` | `bucket` → your state bucket |
| `oidc/backend.tf`, `oidc/providers.tf` | `profile` → your AWS CLI profile |
| `terraform-modules/nest-app/main.tf` | `domain_name` and `alternative_names` → your domain; `sql_script_s3_uri` → your SQL file. In `container_image`, put your own AWS account ID in the image address |
| `.github/workflows/nest-app.yml` | `DOMAIN_NAME`, `GITHUB_USERNAME`, `REPOSITORY_NAME` (your app repo), `APPLICATION_CODE_FILE_NAME` (zip name without `.zip`) |

Keep the project name `nest`: the pipeline's role can only manage IAM roles with `nest` in their name.

**Load the Terraform modules over HTTPS.** The code uses SSH, which needs a key. The modules repo is public, so HTTPS needs none:

```bash
sed -i.bak 's#git::ssh://git@github.com/#git::https://github.com/#' terraform-modules/nest-app/main.tf
rm terraform-modules/nest-app/main.tf.bak
```

### 6. Create the pipeline's AWS role

GitHub puts your repo's identity in the login token, and AWS checks it. Repos created on or after 15 July 2026 use a format that includes numeric IDs ([GitHub docs](https://docs.github.com/en/actions/reference/security/oidc)), so build the value from your repo:

```bash
export TF_VAR_github_repo=$(gh api repos/<you>/cicd-aws-project \
  --jq '"\(.owner.login)@\(.owner.id)/\(.name)@\(.id)"')
echo "$TF_VAR_github_repo"      # like: you@123456/cicd-aws-project@456789

cd oidc
terraform init
terraform apply
terraform output -raw role_arn
cd ..
```

For a repo created before that date, use `export TF_VAR_github_repo=<you>/cicd-aws-project` instead.

### 7. Add the GitHub settings

In your repo: **Settings → Secrets and variables → Actions**.

| Kind | Name | Value |
|---|---|---|
| Variable | `AWS_ROLE_ARN` | The `role_arn` output from step 6 |
| Variable | `ALERT_EMAIL` | Where alarm emails go. A variable is readable in the job log |
| Secret | `SLACK_WEBHOOK_URL` | Your Slack webhook URL |
| Secret | `SSH_PRIVATE_KEY` | Only if you kept the SSH module sources: a key that can read the modules repo |

## Deploy

1. In `.github/workflows/nest-app.yml`, set `TERRAFORM_ACTION: apply`. It is committed as `destroy`, so that the stack isn't left running.
2. Commit and push:

```bash
git add -A
git commit -m "Deploy Nest"
git push mine main
gh run watch --repo <you>/cicd-aws-project
```

A full build takes about 15 to 20 minutes. AWS then emails you a link to confirm the alarm subscription: click it, or no alerts arrive.

## Check that it works

```bash
curl -sI https://www.<domain> | head -1        # HTTP/2 200
curl -sI http://www.<domain> | grep -i location # redirects to https
curl -sI https://www.<domain>/.env | head -1   # 404, never 200

aws ecs describe-services --cluster nest-dev-cluster --services nest-dev-service \
  --query 'services[0].[runningCount,desiredCount]' --output text   # 1  1

aws logs tail /ecs/nest-dev-td --since 10m
```

### Prove the rollback

1. Deploy a healthy version first.
2. Replace the last line of `docker/nest-app/Dockerfile` with a command that fails:

   ```dockerfile
   CMD ["sh", "-c", "echo 'deliberate failure for rollback test'; exit 1"]
   ```
3. Commit and push. Job 4 waits about 10 minutes, fails, and job 7 restores the previous revision. ECS is set to keep the old task running until a new one is healthy.
4. Run `git revert HEAD` and push to deploy the good version again.

The real output of this test is in [How it went live](#how-it-went-live).

## How it went live

These are the steps this project went through, with the real output from its pipeline logs and the terminal. `...` marks trimmed lines, and `<hidden>` replaces account details.

**1. Found out why the site was broken (14 December).** The pipeline's own health check caught it: the app redirected to `/install`, as if the database were empty.

```text
HTTP Status: 302
Application health check failed
```

The database was fine. `db-test.sh` ran inside the real container and showed that it only accepts connections over TLS:

```text
$ ./db-test.sh
php=8.4.28
DB FAIL: SQLSTATE[HY000] [3159] Connections using insecure transport are prohibited while --require_secure_transport=ON.
WITH TLS: DB OK, tables=136
```

**2. First working deploy, with the database over TLS (14 December).** Five runs failed that day before this one passed.

```text
Apply complete! Resources: 50 added, 0 changed, 0 destroyed.
PHP 8.4.28 (cli) (built: Nov 17 2026 20:29:32) (NTS gcc x86_64)
```

The site was then checked by hand:

```text
$ curl -sI https://www.iykeori.com | head -1
HTTP/2 200 

$ curl -sI http://www.iykeori.com | grep -iE "^HTTP|^location"
HTTP/1.1 301 Moved Permanently
Location: https://www.iykeori.com:443/

$ curl -sI https://www.iykeori.com/.env | head -1
HTTP/2 404 
```

**3. Created the role for keyless login.** This ran once, from a computer.

```text
$ cd oidc && terraform apply
Apply complete! Resources: 4 added, 0 changed, 0 destroyed.
```

**4. Deployed with keyless login and one image tag per commit (15 December).** The full run took about 15 minutes.

```text
Apply complete! Resources: 50 added, 0 changed, 0 destroyed.
158 found (11 critical, 147 high)
Current revision: 62
New revision: 63 (image tag f437cc16319502f64a424c42a3d46bbb8471d24e)
Waiting for nest-dev-service to become stable on revision 63...
Running: 1 / Desired: 1
HTTP status: 200
```

The `found` line is the Trivy scan. It reports and doesn't block, because this is a `dev` environment. Afterwards, the running image matched the commit exactly:

```text
$ git rev-parse HEAD
f437cc16319502f64a424c42a3d46bbb8471d24e
```

**5. A broken image, on purpose (15 December).** The container was changed to exit as soon as it started. Job 4 gave up after about 10 minutes, and job 7 restored the previous revision.

```text
Current revision: 63
New revision: 64 (image tag 949c41152d3a50522c5279f09c92a331bad1477f)
Waiting for nest-dev-service to become stable on revision 64...
aws: [ERROR]: Waiter ServicesStable failed: Max attempts exceeded
Rolling back to nest-dev-td:63
Rollback complete
```

AWS confirmed that the service was back on the last good revision:

```text
$ aws ecs describe-services ...
    "taskDef": "<hidden>:task-definition/nest-dev-td:63",
    "running": 1,
    "desired": 1
```

Whether the site stayed reachable during the test wasn't recorded.

**6. The good version again (15 December).** The bad commit was reverted and pushed. Terraform had nothing to change, so this run took about 10 minutes.

```text
Apply complete! Resources: 0 added, 0 changed, 0 destroyed.
New revision: 65 (image tag 606ea5b1c4eae1c5942f58cfc929269ef42f4b9a)
Running: 1 / Desired: 1
HTTP status: 200
```

**7. Torn down to stop the cost (15 December).** Checks for clusters, load balancers, databases and NAT gateways all came back empty.

```text
Destroy complete! Resources: 50 destroyed.

$ aws ecs list-clusters --query 'clusterArns'
[]
$ aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
[]
$ aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'
[]
$ aws ec2 describe-nat-gateways --filter Name=state,Values=available --query 'NatGateways[].NatGatewayId'
[]
```

**8. Rebuilt from nothing, with monitoring added (19 December).** The same code built everything again in about 16 minutes. The monitoring result is in [MONITORING.md](MONITORING.md#how-it-went-live).

```text
Apply complete! Resources: 50 added, 0 changed, 0 destroyed.
New revision: 67 (image tag d30ac12d17d6d018774eab4074a05e5a1d7044d6)
Running: 1 / Desired: 1
HTTP status: 200
```

It was destroyed the same day: `Destroy complete! Resources: 50 destroyed.`

### Problems met on the way

| Problem | Fix |
|---|---|
| The image and the ECS task used different CPU types | Both are now `X86_64` |
| Laravel's debug page was public | `APP_DEBUG` is now `false` |
| The site returned HTTP 500, because Amazon Linux's `php` package had moved to 8.5 | The Dockerfile installs PHP 8.4 by name |
| The site redirected to `/install`, because MySQL required TLS and the app connected without it | The app now connects with the RDS certificate bundle |
| Rolling back did nothing useful while every revision pointed to `:latest` | Every image is tagged with its commit SHA |

## Destroy

Set `TERRAFORM_ACTION: destroy` in the workflow, commit and push. Job 1 removes the app stack **and its database, without a final snapshot**.

These stay on purpose, so remove them by hand if you're finished for good:

- ECR repository `nest` and its images
- CloudWatch alarms, SNS topic and dashboard: destroy these **before** the app ([how](MONITORING.md#destroy))
- The `dev-secrets` secret, the SQL bucket, the pipeline role (`oidc/`), the state bucket and the lock table

## If something goes wrong

| What you see | Cause and fix |
|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The repo identity in the role doesn't match your token. Redo step 6. The role also accepts only the `main` branch |
| `EntityAlreadyExists` in `oidc/` | Your account already has a GitHub OIDC provider. Import it with `terraform import aws_iam_openid_connect_provider.github <provider-arn>` |
| Job 1 can't download the modules | The SSH key is missing or can't read the repo. Use the HTTPS change in step 5 |
| Site returns 500 | Check `aws logs tail /ecs/nest-dev-td`. The PHP version must suit your app: this image pins 8.4 because Amazon Linux's plain `php` package moved to 8.5 and broke Nest |
| Site redirects to `/install` | The app can't read the database. Run `db-test.sh`, which tests the login from inside the container with and without TLS. It uses AWS profile `iykeori`, so change that line first |
| Tables are missing | Read the Flyway log: connect to the `dev-nest-db-migrate` instance with `aws ec2-instance-connect ssh --instance-id <id>`, then `sudo cat /var/log/cloud-init-output.log`. The server stops itself about 7 minutes after it finishes |
| `exec format error` in the logs | The image and the task use different CPU types. This pipeline builds `X86_64` |

## Known limits

This is a `dev` setup. Before using it in production:

- Pass the database password to the container at run time. Today it is written into the image's `.env`.
- Delete `.git` in the same Dockerfile step that clones the app. Today the GitHub token stays in the image, inside `.git/config`, so keep the ECR repository private.
- Store `ALERT_EMAIL` as a secret, so that it is masked in the job log.
- Let Trivy block the deploy. It only reports unless `ENVIRONMENT` is `prod`.
- Pin the RDS version. The module always takes the newest MySQL, which is how TLS became mandatory mid-project.
- Pin the module sources to a Git tag, and pin all GitHub Actions to commit SHAs.
- Add a required approval, Multi-AZ RDS and a NAT gateway per Availability Zone.
- Tighten the pipeline role (`PowerUserAccess`) and the ECS task role to the actions they use.
- A rollback restores the image only. It does not undo Terraform or database changes.

## What's in this repo

| Path | Purpose |
|---|---|
| `.github/workflows/nest-app.yml` | The pipeline |
| `terraform-modules/nest-app/` | The app stack: VPC, ALB, ECS, RDS, Flyway, DNS, certificate |
| `oidc/` | The IAM role GitHub Actions logs in with. Applied once from your computer |
| `docker/nest-app/` | Dockerfile, plus the build and push scripts the pipeline runs |
| `docker/nest-app/manual/` | Older scripts for building by hand. The pipeline doesn't use them. Put in your own account ID and database address before you run them |
| `monitoring/` | CloudWatch alarms, email alerts and dashboard. Guide: [MONITORING.md](MONITORING.md) |
| `db-test.sh` | Tests the database login from inside a running task |
