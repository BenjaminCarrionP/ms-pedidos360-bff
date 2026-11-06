#!/usr/bin/env bash
# Despliega Pedidos360 completo en el AWS Academy Learner Lab, en orden:
#
#   1. Cognito (IDaaS)       → User Pool, grupos, scopes, app client, login administrado
#   2. RDS PostgreSQL        → base privada, solo accesible desde el backend
#   3. EC2 backend           → bff + orders + catalog + notifications + rabbit-admin + clúster RabbitMQ
#                              (2 nodos) en Docker (solo el BFF expuesto)
#   4. API Gateway HTTP API  → JWT Authorizer + rutas + CORS (único punto público)
#   5. Frontend              → Angular en AWS Amplify Hosting (HTTPS)
#   6. Cierre                → registra la URL del frontend en Cognito (callback/logout), en el CORS del
#                              Gateway y en el del BFF (la EC2 recibe el .env con FRONTEND_ORIGIN y se reinicia)
#
# Uso (desde Git Bash, con las credenciales del Learner Lab en ~/.aws/credentials):
#   ./deploy-all.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"

"$DIR/01-cognito.sh"
"$DIR/02-database.sh"
"$DIR/03-backend.sh"
"$DIR/04-api-gateway.sh"
"$DIR/05-frontend.sh"
"$DIR/01-cognito.sh"
# El BFF arrancó antes de que existiera la URL de Amplify: sin ella en CORS_ALLOWED_ORIGINS rechaza con 403 toda
# petición del navegador (el Gateway reenvía el header Origin). Se vuelve a subir el .env, sin recompilar.
SKIP_BUILD=1 "$DIR/03-backend.sh"
"$DIR/04-api-gateway.sh"

source "$DIR/common.sh"
log "Pedidos360 desplegado"
echo "  Frontend:    $(env_get FRONTEND_ORIGIN)"
echo "  API Gateway: $(env_get API_URL)"
echo "  Login:       $(env_get COGNITO_DOMAIN)"
