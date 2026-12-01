#!/usr/bin/env bash
# Paso 3: compila los microservicios, sube los artefactos a S3 y crea (o reinicia) la EC2 del backend.
#
#   EC2 (t3.large, Amazon Linux 2023, IP elástica)
#     └─ docker compose: bff:8080 (público) · orders:8081 · catalog:8082 · rabbit-admin:8083 ·
#                        notifications:8084 · kafka-admin:8085 · reporting:8086 · audit:8087 (red interna)
#                        rabbitmq1 + rabbitmq2 (clúster) · zookeeper1..3 + kafka1..3 · kafka-ui:8090
#
# Requisitos: credenciales del Learner Lab en ~/.aws/credentials y pasos 1 (Cognito) y 2 (RDS) ejecutados.
source "$(dirname "$0")/common.sh"

[ -n "$(env_get DB_URL)" ] || { echo "Falta DB_URL en deploy/.env: ejecuta primero 02-database.sh"; exit 1; }
[ -n "$(env_get COGNITO_USER_POOL_ID)" ] || { echo "Falta Cognito: ejecuta primero 01-cognito.sh"; exit 1; }

# Microservicios Spring Boot del backend (cada uno en su repositorio, junto a este).
SERVICES=(catalog orders notifications rabbit-admin kafka-admin reporting audit bff)

# Con Kafka (3 Zookeeper + 3 brokers + Kafka UI) y 8 microservicios, 4 GB no alcanzan: t3.large (8 GB).
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.large}"

log "Credenciales de RabbitMQ y Kafka UI (se generan una sola vez y quedan en deploy/.env)"
random_secret() { python -c "import secrets,string; a=string.ascii_letters+string.digits; print(''.join(secrets.choice(a) for _ in range($1)))"; }
[ -n "$(env_get RABBITMQ_USERNAME)" ] || env_set RABBITMQ_USERNAME pedidos360
[ -n "$(env_get RABBITMQ_PASSWORD)" ] || env_set RABBITMQ_PASSWORD "$(random_secret 28)"
[ -n "$(env_get RABBITMQ_ERLANG_COOKIE)" ] || env_set RABBITMQ_ERLANG_COOKIE "$(random_secret 40)"
[ -n "$(env_get KAFKA_UI_USERNAME)" ] || env_set KAFKA_UI_USERNAME admin
[ -n "$(env_get KAFKA_UI_PASSWORD)" ] || env_set KAFKA_UI_PASSWORD "$(random_secret 20)"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  log "Compilando y probando los microservicios"
  for svc in "${SERVICES[@]}"; do
    # Sin MSYS_NO_PATHCONV (common.sh lo activa para el AWS CLI): el script mvn de Maven necesita que Git Bash
    # convierta sus rutas a formato Windows; si no, Java no encuentra plexus-classworlds y la compilación falla.
    (cd "$ROOT_DIR/ms-pedidos360-$svc" && env -u MSYS_NO_PATHCONV ./mvnw -q clean package)
  done
fi

log "Subiendo artefactos a s3://$ARTIFACTS_BUCKET/backend/"
aws s3api head-bucket --bucket "$ARTIFACTS_BUCKET" 2>/dev/null \
  || aws s3api create-bucket --bucket "$ARTIFACTS_BUCKET" >/dev/null
aws s3api put-public-access-block --bucket "$ARTIFACTS_BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
STAGE="$(mktemp -d)"
mkdir -p "$STAGE/jars"
for svc in "${SERVICES[@]}"; do
  cp "$ROOT_DIR"/ms-pedidos360-$svc/target/ms-pedidos360-$svc-*.jar "$STAGE/jars/ms-pedidos360-$svc.jar"
done
cp "$DEPLOY_DIR/docker-compose.yml" "$DEPLOY_DIR/.env" "$STAGE/"
cp -r "$DEPLOY_DIR/rabbitmq" "$STAGE/rabbitmq"
aws s3 sync "$(wp "$STAGE")/" "s3://$ARTIFACTS_BUCKET/backend/" --delete --only-show-errors
rm -rf "$STAGE"

log "Security group (solo 8080 abierto: destino del API Gateway)"
SG_ID="$(ensure_backend_sg)"

log "Consolas de RabbitMQ (15672 y 15673) y Kafka UI (8090) abiertas solo para tu IP pública"
allow_rabbitmq_console "$SG_ID"

INSTANCE_ID="$(aws ec2 describe-instances \
  --filters Name=tag:Name,Values=$PREFIX-backend Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)"

if [ "$INSTANCE_ID" = "None" ]; then
  log "Creando instancia EC2"
  AMI_ID="$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
    --query Parameter.Value --output text)"
  USER_DATA="$(mktemp)"
  sed "s/__ARTIFACTS_BUCKET__/$ARTIFACTS_BUCKET/" "$DEPLOY_DIR/aws/ec2-user-data.sh" > "$USER_DATA"
  INSTANCE_ID="$(aws ec2 run-instances --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" \
    --iam-instance-profile Name=LabInstanceProfile \
    --security-group-ids "$SG_ID" \
    --block-device-mappings 'DeviceName=/dev/xvda,Ebs={VolumeSize=20,VolumeType=gp3}' \
    --user-data "file://$(wp "$USER_DATA")" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$PREFIX-backend}]" \
    --query 'Instances[0].InstanceId' --output text)"
  rm -f "$USER_DATA"
else
  STATE="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" --query 'Reservations[0].Instances[0].State.Name' --output text)"
  CURRENT_TYPE="$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].InstanceType' --output text)"
  if [ "$CURRENT_TYPE" != "$INSTANCE_TYPE" ]; then
    # Una instancia creada antes de Kafka (t3.medium) se agranda: hay que detenerla para cambiar el tipo.
    log "Cambiando $INSTANCE_ID de $CURRENT_TYPE a $INSTANCE_TYPE (la IP elástica se conserva)"
    if [ "$STATE" != "stopped" ]; then
      aws ec2 stop-instances --instance-ids "$INSTANCE_ID" >/dev/null
      aws ec2 wait instance-stopped --instance-ids "$INSTANCE_ID"
    fi
    aws ec2 modify-instance-attribute --instance-id "$INSTANCE_ID" --instance-type "{\"Value\":\"$INSTANCE_TYPE\"}"
    STATE="stopped"
  fi
  if [ "$STATE" = "stopped" ]; then
    log "Iniciando instancia existente $INSTANCE_ID"
    aws ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null
  else
    log "Reiniciando $INSTANCE_ID para que descargue la nueva versión desde S3"
    aws ec2 wait instance-running --instance-ids "$INSTANCE_ID"
    aws ec2 reboot-instances --instance-ids "$INSTANCE_ID"
  fi
fi
env_set INSTANCE_ID "$INSTANCE_ID"
aws ec2 wait instance-running --instance-ids "$INSTANCE_ID"

log "IP elástica (la dirección no cambia aunque el Learner Lab se reinicie)"
EIP_ALLOC="$(aws ec2 describe-addresses --filters Name=tag:Name,Values=$PREFIX-backend-eip \
  --query 'Addresses[0].AllocationId' --output text)"
if [ "$EIP_ALLOC" = "None" ]; then
  EIP_ALLOC="$(aws ec2 allocate-address --domain vpc \
    --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=$PREFIX-backend-eip}]" \
    --query AllocationId --output text)"
fi
aws ec2 associate-address --instance-id "$INSTANCE_ID" --allocation-id "$EIP_ALLOC" --allow-reassociation >/dev/null
EIP="$(aws ec2 describe-addresses --allocation-ids "$EIP_ALLOC" --query 'Addresses[0].PublicIp' --output text)"
env_set BACKEND_IP "$EIP"

log "Esperando a que el BFF responda en http://$EIP:8080/actuator/health (puede tardar 3-5 min)"
for i in $(seq 1 60); do
  if curl -fs "http://$EIP:8080/actuator/health" >/dev/null 2>&1; then
    echo "BFF arriba: http://$EIP:8080"
    exit 0
  fi
  sleep 10
done
echo "El BFF aún no responde. Revisa /var/log/pedidos360-deploy.log en la instancia."
exit 1
