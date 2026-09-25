#!/usr/bin/env bash
# Paso 2: Amazon RDS for PostgreSQL.
#  - Sin acceso público: solo la EC2 del backend (su security group) puede conectarse al 5432.
#  - Una base "pedidos360"; orders y catalog usan cada uno su propio esquema (los crea Hibernate).
#  - La contraseña maestra se genera aquí y se guarda solo en deploy/.env (ignorado por git).
source "$(dirname "$0")/common.sh"

DB_ID="$PREFIX-db"
DB_NAME="pedidos360"
DB_USER="pedidos360"

BACKEND_SG="$(ensure_backend_sg)"
VPC_ID="$(default_vpc)"

log "Security group de la base de datos (5432 solo desde el backend)"
DB_SG="$(aws ec2 describe-security-groups --filters Name=group-name,Values=$PREFIX-db-sg Name=vpc-id,Values=$VPC_ID \
  --query 'SecurityGroups[0].GroupId' --output text)"
if [ "$DB_SG" = "None" ]; then
  DB_SG="$(aws ec2 create-security-group --group-name "$PREFIX-db-sg" --vpc-id "$VPC_ID" \
    --description "Pedidos360 PostgreSQL - solo desde el backend" --query GroupId --output text)"
fi
# Regla 5432 desde el SG del backend (idempotente: si ya existe, AWS responde Duplicate y se ignora).
if ! OUT="$(aws ec2 authorize-security-group-ingress --group-id "$DB_SG" --protocol tcp --port 5432 \
      --source-group "$BACKEND_SG" 2>&1)"; then
  echo "$OUT" | grep -q "InvalidPermission.Duplicate" || { echo "$OUT"; exit 1; }
fi

if ! aws rds describe-db-instances --db-instance-identifier "$DB_ID" >/dev/null 2>&1; then
  log "Creando instancia RDS PostgreSQL (tarda ~5-10 minutos)"
  DB_PASSWORD="$(python -c "import secrets,string; a=string.ascii_letters+string.digits; print(''.join(secrets.choice(a) for _ in range(28)))")"
  env_set DB_USERNAME "$DB_USER"
  env_set DB_PASSWORD "$DB_PASSWORD"
  aws rds create-db-instance --db-instance-identifier "$DB_ID" \
    --engine postgres --db-instance-class db.t3.micro \
    --allocated-storage 20 --storage-type gp2 \
    --db-name "$DB_NAME" --master-username "$DB_USER" --master-user-password "$DB_PASSWORD" \
    --vpc-security-group-ids "$DB_SG" --no-publicly-accessible --no-multi-az \
    --backup-retention-period 0 --no-deletion-protection \
    --tags "Key=Name,Value=$DB_ID" >/dev/null
fi

aws rds wait db-instance-available --db-instance-identifier "$DB_ID"
ENDPOINT="$(aws rds describe-db-instances --db-instance-identifier "$DB_ID" --query 'DBInstances[0].Endpoint.Address' --output text)"
env_set DB_URL "jdbc:postgresql://$ENDPOINT:5432/$DB_NAME?sslmode=require"

log "RDS listo: $ENDPOINT (privado, solo accesible desde la EC2)"
