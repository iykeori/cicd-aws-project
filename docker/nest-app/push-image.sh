#!/bin/bash
# Pushes the image as nest:<commit SHA> (used by deploys and rollback)
# and nest:latest (used only when Terraform first creates the service).
set -euo pipefail

ECR_REGISTRY="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"

# Create the repository the first time
aws ecr describe-repositories --repository-names "$IMAGE_NAME" --region "$AWS_REGION" >/dev/null 2>&1 || \
  aws ecr create-repository --repository-name "$IMAGE_NAME" --region "$AWS_REGION" \
    --image-scanning-configuration scanOnPush=true >/dev/null

aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REGISTRY"

for TAG in "$IMAGE_TAG" latest; do
  docker tag "${IMAGE_NAME}:${IMAGE_TAG}" "${ECR_REGISTRY}/${IMAGE_NAME}:${TAG}"
  docker push "${ECR_REGISTRY}/${IMAGE_NAME}:${TAG}"
done
