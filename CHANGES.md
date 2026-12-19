# Project 7 upgrade: all five changes

| # | Change | Where |
|---|--------|-------|
| 1 | OIDC instead of stored AWS keys | `oidc/` (apply once from your Mac) + workflow `permissions` and `configure-aws-credentials` in every AWS job |
| 2 | Image tagged with the commit SHA (rollback really goes back) | workflow `IMAGE_TAG: ${{ github.sha }}`, `docker/nest-app/push-image.sh` |
| 3 | Terraform stops reverting pipeline deploys | module repo `ecs/main.tf`: `ignore_changes = [task_definition]` |
| 4 | DB password and GitHub token read from Secrets Manager | workflow job 2 "Build Docker image" |
| 5 | Rollback test | deliberate broken deploy, then revert (see below) |

Unchanged: Dockerfile, build-image.sh, start-services.sh, AppServiceProvider.php, main.tf, providers.tf, backend.tf.
