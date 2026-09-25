#!/usr/bin/env bash
# Variables y utilidades compartidas por los scripts de despliegue en AWS (Learner Lab, us-east-1).
set -euo pipefail
shopt -s inherit_errexit   # un error dentro de $(...) también detiene el script

export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
export AWS_PAGER=""
# Git Bash convierte argumentos que empiezan con "/" en rutas de Windows (rompe /aws/service/..., /index.html).
# Las rutas de archivos se convierten a mano con wp().
export MSYS_NO_PATHCONV=1

PREFIX="pedidos360"
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(cd "$DEPLOY_DIR/../.." && pwd)"   # carpeta que contiene los 4 repositorios
ENV_FILE="$DEPLOY_DIR/.env"                   # configuración + secretos del despliegue (ignorado por git)

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
ARTIFACTS_BUCKET="${PREFIX}-artifacts-${ACCOUNT_ID}"
FRONTEND_BUCKET="${PREFIX}-frontend-${ACCOUNT_ID}"
LAB_ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/LabRole"   # en el Learner Lab no se pueden crear roles IAM

# El AWS CLI y Python de Windows no entienden rutas de Git Bash (/c/..., /tmp/...): se convierten.
wp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else echo "$1"; fi; }

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

# Lee y escribe valores CLAVE=valor en deploy/.env (lo usan los scripts y docker compose en la EC2).
env_get() {
  [ -f "$ENV_FILE" ] && grep "^$1=" "$ENV_FILE" | tail -1 | cut -d= -f2- || true
}
env_set() {
  touch "$ENV_FILE"
  grep -v "^$1=" "$ENV_FILE" > "$ENV_FILE.tmp" || true
  echo "$1=$2" >> "$ENV_FILE.tmp"
  mv "$ENV_FILE.tmp" "$ENV_FILE"
}

default_vpc() {
  aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text
}

# Security group del backend: solo el puerto 8080 del BFF (destino del API Gateway).
ensure_backend_sg() {
  local vpc sg
  vpc="$(default_vpc)"
  sg="$(aws ec2 describe-security-groups --filters Name=group-name,Values=$PREFIX-backend-sg Name=vpc-id,Values=$vpc \
    --query 'SecurityGroups[0].GroupId' --output text)"
  if [ "$sg" = "None" ]; then
    sg="$(aws ec2 create-security-group --group-name "$PREFIX-backend-sg" --vpc-id "$vpc" \
      --description "Pedidos360 BFF - API Gateway a puerto 8080" --query GroupId --output text)"
    aws ec2 authorize-security-group-ingress --group-id "$sg" --protocol tcp --port 8080 --cidr 0.0.0.0/0 >/dev/null
  fi
  echo "$sg"
}
