#!/usr/bin/env bash
# Build the Docker image, push to ECR, and run terraform apply.
# Run from the project root: ./scripts/deploy.sh
set -euo pipefail

AWS_REGION="${AWS_REGION:-eu-west-2}"
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
ECR_REPO="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com/health-agent"
TAG=$(git rev-parse --short HEAD 2>/dev/null || echo "latest")
IMAGE_URI="${ECR_REPO}:${TAG}"

echo "==> Logging in to ECR..."
aws ecr get-login-password --region "$AWS_REGION" \
  | docker login --username AWS --password-stdin "${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"

echo "==> Building image for linux/amd64..."
docker buildx build --platform linux/amd64 -t "${IMAGE_URI}" -t "${ECR_REPO}:latest" .

echo "==> Pushing image..."
docker push "${IMAGE_URI}"
docker push "${ECR_REPO}:latest"

echo "==> Running Terraform..."
cd infra
terraform init -upgrade
terraform apply -var "ecr_image_uri=${IMAGE_URI}" -auto-approve

echo ""
echo "==> Deployed! ECR image: ${IMAGE_URI}"
echo "    Tail logs with:"
echo "    aws logs tail /ecs/health-agent --follow --region ${AWS_REGION}"
