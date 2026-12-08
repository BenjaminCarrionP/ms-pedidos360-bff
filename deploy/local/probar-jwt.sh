#!/usr/bin/env bash
# Evidencia de seguridad de la demo local: el API Manager (Kong) valida el JWT del IDaaS (Keycloak) antes de
# llegar al backend, y el BFF vuelve a validar y aplica los roles.
#
# Uso (con ./levantar.sh ya ejecutado):   ./probar-jwt.sh
# Para obtener tokens usa el grant "password" del app client (habilitado solo para estas pruebas); el
# frontend usa Authorization Code + PKCE.
set -uo pipefail
DEMO_PASSWORD="${DEMO_PASSWORD:-Pedidos360.Demo}"
TOKEN_URL=http://localhost:8180/realms/pedidos360/protocol/openid-connect/token
API=http://localhost:8000

token() {
  curl -s "$TOKEN_URL" -d grant_type=password -d client_id=pedidos360-spa -d scope=openid \
    --data-urlencode "username=$1" --data-urlencode "password=$DEMO_PASSWORD" |
    sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p'
}
check() {   # check "descripción" esperado método url [token] [body]
  local desc="$1" want="$2" method="$3" url="$4" tok="${5:-}" body="${6:-}"
  local args=(-s -o /tmp/p360-body -w '%{http_code}' -X "$method" "$url")
  [ -n "$tok" ] && args+=(-H "Authorization: Bearer $tok")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' -d "$body")
  local got; got="$(curl "${args[@]}")"
  local mark="OK "; [ "$got" = "$want" ] || mark="XX "
  printf '%s %-62s esperado %s → %s  %s\n' "$mark" "$desc" "$want" "$got" "$(head -c 90 /tmp/p360-body | tr '\n' ' ')"
}

CLIENTE="$(token emanuel@pedidos360.local)"
OPERADOR="$(token pedro@pedidos360.local)"
ADMIN="$(token anuel@pedidos360.local)"
[ -n "$CLIENTE" ] && [ -n "$OPERADOR" ] && [ -n "$ADMIN" ] || { echo "No se pudieron obtener los tokens de Keycloak"; exit 1; }
ALTERADO="${CLIENTE%?????}AAAAA"   # misma estructura, firma inválida

echo "--- API Manager (Kong, :8000)"
check "Sin token"                                  401 GET  "$API/api/me"
check "Token alterado (firma inválida)"            401 GET  "$API/api/me" "$ALTERADO"
check "Token basura"                               401 GET  "$API/api/orders" "no.es.un.jwt"
check "Token válido de Cliente → /api/me"          200 GET  "$API/api/me" "$CLIENTE"
check "Cliente lista sus pedidos"                  200 GET  "$API/api/orders" "$CLIENTE"
check "Operador lista el catálogo"                 200 GET  "$API/api/catalog/products" "$OPERADOR"
check "Admin consulta reportería"                  200 GET  "$API/api/reports/metrics" "$ADMIN"
check "Admin consulta auditoría"                   200 GET  "$API/api/audit" "$ADMIN"
check "Admin lista colas RabbitMQ"                 200 GET  "$API/api/rabbitmq/queues" "$ADMIN"
check "Admin lista tópicos Kafka"                  200 GET  "$API/api/kafka/topics" "$ADMIN"
echo "--- Autorización por rol (la decide el BFF)"
check "Cliente intenta crear un producto"          403 POST "$API/api/catalog/products" "$CLIENTE" '{"sku":"X","name":"X","price":1,"stock":1}'
check "Cliente intenta ver colas RabbitMQ"         403 GET  "$API/api/rabbitmq/queues" "$CLIENTE"
echo "--- Defensa en profundidad (BFF directo, :8080, saltándose Kong)"
check "BFF directo sin token"                      401 GET  "http://localhost:8080/api/me"
check "BFF directo con token alterado"             401 GET  "http://localhost:8080/api/me" "$ALTERADO"
check "BFF directo con token válido"               200 GET  "http://localhost:8080/api/me" "$CLIENTE"
