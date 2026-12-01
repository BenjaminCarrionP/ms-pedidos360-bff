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
ROOT_DIR="$(cd "$DEPLOY_DIR/../.." && pwd)"   # carpeta que contiene todos los repositorios de Pedidos360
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

# Abre la consola web de los dos nodos RabbitMQ (15672-15673) y Kafka UI (8090) solo a la IP pública de quien ejecuta el
# script (para mostrarla en la presentación) y el SSH solo al servicio EC2 Instance Connect de la región
# (botón "Conectar" de la consola de AWS, para ejecutar docker compose en la instancia).
# Si la regla ya existe, AWS responde "Duplicate" y se ignora.
allow_rabbitmq_console() {
  local sg="$1" my_ip eic_range
  my_ip="$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')" || my_ip=""
  if [ -n "$my_ip" ]; then
    aws ec2 authorize-security-group-ingress --group-id "$sg" --ip-permissions \
      "IpProtocol=tcp,FromPort=15672,ToPort=15673,IpRanges=[{CidrIp=$my_ip/32,Description=Consola RabbitMQ}]" \
      >/dev/null 2>&1 || true
    aws ec2 authorize-security-group-ingress --group-id "$sg" --ip-permissions \
      "IpProtocol=tcp,FromPort=8090,ToPort=8090,IpRanges=[{CidrIp=$my_ip/32,Description=Kafka UI}]" \
      >/dev/null 2>&1 || true
    echo "Consola RabbitMQ y Kafka UI permitidas para $my_ip"
  else
    echo "No se pudo obtener tu IP pública: las consolas de RabbitMQ y Kafka UI quedan cerradas"
  fi
  eic_range="$(curl -fsS https://ip-ranges.amazonaws.com/ip-ranges.json | python -c "import json,sys; \
print(next(p['ip_prefix'] for p in json.load(sys.stdin)['prefixes'] \
if p['service']=='EC2_INSTANCE_CONNECT' and p['region']=='$AWS_REGION'))")" || eic_range=""
  if [ -n "$eic_range" ]; then
    aws ec2 authorize-security-group-ingress --group-id "$sg" --ip-permissions \
      "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$eic_range,Description=EC2 Instance Connect}]" \
      >/dev/null 2>&1 || true
    echo "SSH permitido solo desde EC2 Instance Connect ($eic_range)"
  fi
}
