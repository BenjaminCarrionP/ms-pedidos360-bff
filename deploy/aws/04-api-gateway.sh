#!/usr/bin/env bash
# Paso 4: API Gateway (HTTP API) como único punto público de entrada al backend.
#
#  - JWT Authorizer: valida firma (JWKS de Cognito), issuer, audiencia (client_id) y expiración.
#  - Cada ruta exige además un scope (pedidos360/pedidos.read o .write): si falta, el Gateway responde 403.
#  - CORS: solo el origen del frontend, solo los métodos y headers usados.
#  - Preflight OPTIONS: lo responde el propio API Gateway gracias a la configuración CORS (sin pasar por el
#    autorizador ni por el backend). Por eso NO debe existir una ruta OPTIONS explícita.
#  - Todas las rutas se integran con el BFF (HTTP proxy), conservando path y query string.
source "$(dirname "$0")/common.sh"

POOL_ID="$(env_get COGNITO_USER_POOL_ID)"
CLIENT_ID="$(env_get COGNITO_CLIENT_ID)"
FRONTEND_ORIGIN="$(env_get FRONTEND_ORIGIN)"
BACKEND_IP="$(env_get BACKEND_IP)"
[ -n "$BACKEND_IP" ] || { echo "Primero ejecuta 03-backend.sh"; exit 1; }

ISSUER="https://cognito-idp.$AWS_REGION.amazonaws.com/$POOL_ID"
API_NAME="$PREFIX-api"
CORS_ORIGINS="http://localhost:4200${FRONTEND_ORIGIN:+,$FRONTEND_ORIGIN}"

CORS_JSON="$(cat <<EOF
{"AllowOrigins":["${CORS_ORIGINS//,/\",\"}"],
 "AllowMethods":["GET","POST","PUT","PATCH","DELETE","OPTIONS"],
 "AllowHeaders":["authorization","content-type"],
 "ExposeHeaders":["www-authenticate"],
 "MaxAge":3600,
 "AllowCredentials":false}
EOF
)"

API_ID="$(aws apigatewayv2 get-apis --query "Items[?Name=='$API_NAME'].ApiId | [0]" --output text)"
if [ "$API_ID" = "None" ]; then
  log "Creando HTTP API $API_NAME"
  API_ID="$(aws apigatewayv2 create-api --name "$API_NAME" --protocol-type HTTP \
    --cors-configuration "$CORS_JSON" --query ApiId --output text)"
else
  log "Actualizando CORS de $API_ID"
  aws apigatewayv2 update-api --api-id "$API_ID" --cors-configuration "$CORS_JSON" >/dev/null
fi
env_set API_ID "$API_ID"

log "JWT Authorizer (Amazon Cognito)"
AUTH_ID="$(aws apigatewayv2 get-authorizers --api-id "$API_ID" --query "Items[?Name=='cognito-jwt'].AuthorizerId | [0]" --output text)"
JWT_CONFIG="{\"Issuer\":\"$ISSUER\",\"Audience\":[\"$CLIENT_ID\"]}"
if [ "$AUTH_ID" = "None" ]; then
  AUTH_ID="$(aws apigatewayv2 create-authorizer --api-id "$API_ID" --name cognito-jwt \
    --authorizer-type JWT --identity-source '$request.header.Authorization' \
    --jwt-configuration "$JWT_CONFIG" --query AuthorizerId --output text)"
else
  aws apigatewayv2 update-authorizer --api-id "$API_ID" --authorizer-id "$AUTH_ID" --jwt-configuration "$JWT_CONFIG" >/dev/null
fi

log "Integración HTTP proxy hacia el BFF (http://$BACKEND_IP:8080)"
INTEGRATION_ID="$(aws apigatewayv2 get-integrations --api-id "$API_ID" --query 'Items[0].IntegrationId' --output text)"
INTEGRATION_ARGS=(--integration-type HTTP_PROXY --integration-method ANY
  --integration-uri "http://$BACKEND_IP:8080"
  --payload-format-version 1.0 --timeout-in-millis 29000
  --request-parameters '{"overwrite:path":"$request.path"}')
if [ "$INTEGRATION_ID" = "None" ]; then
  INTEGRATION_ID="$(aws apigatewayv2 create-integration --api-id "$API_ID" "${INTEGRATION_ARGS[@]}" --query IntegrationId --output text)"
else
  aws apigatewayv2 update-integration --api-id "$API_ID" --integration-id "$INTEGRATION_ID" "${INTEGRATION_ARGS[@]}" >/dev/null
fi

# ruta | scope requerido
ROUTES=(
  "GET /api/me|pedidos360/pedidos.read"
  "GET /api/dashboard|pedidos360/pedidos.read"
  "GET /api/catalog/products|pedidos360/pedidos.read"
  "GET /api/catalog/products/{id}|pedidos360/pedidos.read"
  "POST /api/catalog/products|pedidos360/pedidos.write"
  "PUT /api/catalog/products/{id}|pedidos360/pedidos.write"
  "DELETE /api/catalog/products/{id}|pedidos360/pedidos.write"
  "PATCH /api/catalog/products/{id}/stock|pedidos360/pedidos.write"
  "GET /api/orders|pedidos360/pedidos.read"
  "GET /api/orders/{id}|pedidos360/pedidos.read"
  "POST /api/orders|pedidos360/pedidos.write"
  "PATCH /api/orders/{id}/status|pedidos360/pedidos.write"
  "DELETE /api/orders/{id}|pedidos360/pedidos.write"
  # Administración de RabbitMQ (el BFF exige además el rol ADMINISTRADOR)
  "GET /api/rabbitmq/queues|pedidos360/pedidos.read"
  "GET /api/rabbitmq/queues/{name}|pedidos360/pedidos.read"
  "POST /api/rabbitmq/queues|pedidos360/pedidos.write"
  "DELETE /api/rabbitmq/queues/{name}|pedidos360/pedidos.write"
  "DELETE /api/rabbitmq/queues/{name}/messages|pedidos360/pedidos.write"
  "GET /api/rabbitmq/exchanges|pedidos360/pedidos.read"
  "POST /api/rabbitmq/exchanges|pedidos360/pedidos.write"
  "DELETE /api/rabbitmq/exchanges/{name}|pedidos360/pedidos.write"
  "GET /api/rabbitmq/bindings|pedidos360/pedidos.read"
  "POST /api/rabbitmq/bindings|pedidos360/pedidos.write"
  "DELETE /api/rabbitmq/bindings|pedidos360/pedidos.write"
  "POST /api/rabbitmq/messages|pedidos360/pedidos.write"
  # Administración de Kafka (el BFF exige además el rol ADMINISTRADOR)
  "GET /api/kafka/cluster|pedidos360/pedidos.read"
  "GET /api/kafka/topics|pedidos360/pedidos.read"
  "GET /api/kafka/topics/{name}|pedidos360/pedidos.read"
  "POST /api/kafka/topics|pedidos360/pedidos.write"
  "PATCH /api/kafka/topics/{name}/configs|pedidos360/pedidos.write"
  "POST /api/kafka/topics/{name}/partitions|pedidos360/pedidos.write"
  "DELETE /api/kafka/topics/{name}|pedidos360/pedidos.write"
  "GET /api/kafka/topics/{name}/messages|pedidos360/pedidos.read"
  "POST /api/kafka/topics/{name}/messages|pedidos360/pedidos.write"
  "GET /api/kafka/consumer-groups|pedidos360/pedidos.read"
  "GET /api/kafka/consumer-groups/{groupId}|pedidos360/pedidos.read"
  "POST /api/kafka/consumer-groups/{groupId}/reset-offsets|pedidos360/pedidos.write"
  "DELETE /api/kafka/consumer-groups/{groupId}|pedidos360/pedidos.write"
  # Servicios alimentados por Kafka: reportería (Operador/Administrador) y auditoría (Administrador)
  "GET /api/reports/metrics|pedidos360/pedidos.read"
  "GET /api/audit|pedidos360/pedidos.read"
  "GET /api/audit/summary|pedidos360/pedidos.read"
)

log "Rutas protegidas con JWT"
EXISTING="$(aws apigatewayv2 get-routes --api-id "$API_ID" --query 'Items[].[RouteKey,RouteId]' --output text)"
for entry in "${ROUTES[@]}"; do
  KEY="${entry%%|*}"
  SCOPE="${entry##*|}"
  ROUTE_ID="$(echo "$EXISTING" | awk -F'\t' -v k="$KEY" '$1==k {print $2}')"
  ARGS=(--target "integrations/$INTEGRATION_ID" --authorization-type JWT --authorizer-id "$AUTH_ID"
        --authorization-scopes "$SCOPE")
  if [ -z "$ROUTE_ID" ]; then
    aws apigatewayv2 create-route --api-id "$API_ID" --route-key "$KEY" "${ARGS[@]}" >/dev/null
  else
    aws apigatewayv2 update-route --api-id "$API_ID" --route-id "$ROUTE_ID" "${ARGS[@]}" >/dev/null
  fi
  printf '  %-42s JWT + %s\n' "$KEY" "$SCOPE"
done

log "Preflight OPTIONS resuelto por la configuración CORS del Gateway (se elimina cualquier ruta OPTIONS manual)"
OPT_ID="$(echo "$EXISTING" | awk -F'	' '$1=="OPTIONS /{proxy+}" {print $2}')"
if [ -n "$OPT_ID" ]; then
  aws apigatewayv2 delete-route --api-id "$API_ID" --route-id "$OPT_ID"
fi

log "Logs de acceso en CloudWatch (evidencia de 200/401/403 por petición)"
LOG_GROUP="/aws/apigateway/$API_NAME"
aws logs create-log-group --log-group-name "$LOG_GROUP" 2>/dev/null || true
LOG_ARN="arn:aws:logs:$AWS_REGION:$ACCOUNT_ID:log-group:$LOG_GROUP"
LOG_FORMAT='{"requestId":"$context.requestId","ip":"$context.identity.sourceIp","time":"$context.requestTime","method":"$context.httpMethod","route":"$context.routeKey","status":"$context.status","authError":"$context.authorizer.error","user":"$context.authorizer.claims.username","integrationStatus":"$context.integrationStatus","latency":"$context.responseLatency"}'

ACCESS_LOG="$(python -c 'import json,sys; print(json.dumps({"DestinationArn": sys.argv[1], "Format": sys.argv[2]}))' "$LOG_ARN" "$LOG_FORMAT")"
ROUTE_SETTINGS='{"ThrottlingBurstLimit":100,"ThrottlingRateLimit":50}'
if aws apigatewayv2 get-stage --api-id "$API_ID" --stage-name '$default' >/dev/null 2>&1; then
  aws apigatewayv2 update-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy     --default-route-settings "$ROUTE_SETTINGS" --access-log-settings "$ACCESS_LOG" >/dev/null
else
  aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy     --default-route-settings "$ROUTE_SETTINGS" --access-log-settings "$ACCESS_LOG" >/dev/null
fi

API_URL="$(aws apigatewayv2 get-api --api-id "$API_ID" --query ApiEndpoint --output text)"
env_set API_URL "$API_URL"
log "API Gateway listo: $API_URL"
echo "Prueba sin token (debe dar 401): curl -i $API_URL/api/orders"
