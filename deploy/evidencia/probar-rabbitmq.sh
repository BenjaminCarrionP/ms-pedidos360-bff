#!/usr/bin/env bash
# Evidencia de la mensajería (EP3/EP4): administración de RabbitMQ por la API, validaciones, DLQ y reintentos.
# Todo pasa por el API Gateway (JWT) → BFF (rol ADMINISTRADOR) → ms-pedidos360-rabbit-admin.
#
# Uso:
#   1. Iniciar sesión en el frontend con el Administrador → "Mi sesión" → "Copiar access token".
#   2. export TOKEN_ADMIN=...   (opcional: TOKEN_OPERADOR=... para probar el 403)
#   3. ./probar-rabbitmq.sh                    (usa API_URL de deploy/.env)
#      Demo local (deploy/local): API_URL=http://localhost:8000 ./probar-rabbitmq.sh
#
# Cada respuesta queda guardada en evidencia-rabbitmq-<fecha>/.
set -uo pipefail
# En Windows "python" puede ser el alias de la Microsoft Store: se usa el lanzador "py" si existe.
python() { if command -v py >/dev/null 2>&1; then py "$@"; else command python "$@"; fi; }
wp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else echo "$1"; fi; }

DIR="$(cd "$(dirname "$0")" && pwd)"
API_URL="${API_URL:-$(grep '^API_URL=' "$DIR/../.env" 2>/dev/null | cut -d= -f2-)}"
: "${API_URL:?Define API_URL}"
: "${TOKEN_ADMIN:?Define TOKEN_ADMIN (access token del Administrador)}"

OUT="$DIR/evidencia-rabbitmq-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
PASS=0; FAIL=0; N=0
RUN="$(date +%s)"

# check <descripción> <status esperado> <método> <ruta> [token] [body]
check() {
  local desc="$1" expected="$2" method="$3" path="$4" token="${5:-}" body="${6:-}"
  N=$((N + 1))
  local file="$OUT/$(printf '%02d' $N)-${method}-$(echo "$path" | tr '/{}?=&%' '_______').json"
  local args=(-s -o "$(wp "$file")" -w '%{http_code}' -X "$method" "$API_URL$path")
  [ -n "$token" ] && args+=(-H "Authorization: Bearer $token")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' -d "$body")
  local status
  status="$(curl "${args[@]}")"
  if [ "$status" = "$expected" ]; then PASS=$((PASS + 1)); mark="OK "; else FAIL=$((FAIL + 1)); mark="ERR"; fi
  printf '%s %3s (esperado %3s)  %-6s %-58s %s\n' "$mark" "$status" "$expected" "$method" "$path" "$desc" | tee -a "$OUT/resumen.txt"
  LAST="$file"
}

field() { python -c "import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2]))" "$(wp "$LAST")" "$1"; }
note() { echo "      → $*" | tee -a "$OUT/resumen.txt"; }
section() { echo "--- $*" | tee -a "$OUT/resumen.txt"; }

echo "API: $API_URL" | tee "$OUT/resumen.txt"

section "Seguridad"
check "Sin token" 401 GET /api/rabbitmq/queues
if [ -n "${TOKEN_OPERADOR:-}" ]; then
  check "El Operador no administra RabbitMQ" 403 GET /api/rabbitmq/queues "$TOKEN_OPERADOR"
fi

section "Topología del sistema (3 colas con su DLQ, exchanges direct y topic)"
check "Colas: principal, .retry y .dlq por caso de uso" 200 GET /api/rabbitmq/queues "$TOKEN_ADMIN"
check "Exchanges: pedidos360.eventos (topic), pedidos360.documentos (direct), pedidos360.dlx" 200 GET /api/rabbitmq/exchanges "$TOKEN_ADMIN"
check "Bindings" 200 GET /api/rabbitmq/bindings "$TOKEN_ADMIN"

section "Administración: crear exchange, cola con DLQ y binding; publicar"
check "Crea exchange direct" 201 POST /api/rabbitmq/exchanges "$TOKEN_ADMIN" '{"name":"demo.ep3","type":"direct"}'
check "Crea cola (con DLQ por defecto)" 201 POST /api/rabbitmq/queues "$TOKEN_ADMIN" '{"name":"demo.ep3.cola","messageTtlMs":600000}'
note "DLQ creada: $(field deadLetterQueue)"
check "Crea binding demo.ep3 --demo.saludo--> demo.ep3.cola" 201 POST /api/rabbitmq/bindings "$TOKEN_ADMIN" \
  '{"exchange":"demo.ep3","queue":"demo.ep3.cola","routingKey":"demo.saludo"}'
check "Publica con la clave del binding" 202 POST /api/rabbitmq/messages "$TOKEN_ADMIN" \
  '{"exchange":"demo.ep3","routingKey":"demo.saludo","payload":"{\"hola\":\"EP3\"}"}'
note "routed=$(field routed)"
check "Publica con una clave sin binding" 202 POST /api/rabbitmq/messages "$TOKEN_ADMIN" \
  '{"exchange":"demo.ep3","routingKey":"sin.destino","payload":"{}"}'
note "routed=$(field routed): $(field detail)"

section "Validaciones de entrada"
check "Cola sin nombre" 400 POST /api/rabbitmq/queues "$TOKEN_ADMIN" '{"name":""}'
check "Nombre con prefijo reservado amq." 400 POST /api/rabbitmq/queues "$TOKEN_ADMIN" '{"name":"amq.mia"}'
check "TTL negativo" 400 POST /api/rabbitmq/queues "$TOKEN_ADMIN" '{"name":"demo.x","messageTtlMs":-1}'
check "Tipo de exchange desconocido" 400 POST /api/rabbitmq/exchanges "$TOKEN_ADMIN" '{"name":"demo.x","type":"broadcast"}'
check "Comodín en un exchange direct" 400 POST /api/rabbitmq/bindings "$TOKEN_ADMIN" \
  '{"exchange":"demo.ep3","queue":"demo.ep3.cola","routingKey":"demo.*"}'
check "Cola duplicada" 409 POST /api/rabbitmq/queues "$TOKEN_ADMIN" '{"name":"demo.ep3.cola"}'
check "Cola del sistema protegida" 409 DELETE /api/rabbitmq/queues/pedidos360.documentos.generar "$TOKEN_ADMIN"
check "Exchange inexistente" 404 DELETE /api/rabbitmq/exchanges/no.existe "$TOKEN_ADMIN"

section "DLQ y reintentos en los consumidores"
check "Solicitud de documento con JSON roto (va directo a la DLQ)" 202 POST /api/rabbitmq/messages "$TOKEN_ADMIN" \
  '{"exchange":"pedidos360.documentos","routingKey":"documento.comprobante","payload":"{esto no es json"}'
check "Evento de pedido para un correo cuyo proveedor falla (3 reintentos y DLQ)" 202 POST /api/rabbitmq/messages "$TOKEN_ADMIN" \
  "{\"exchange\":\"pedidos360.eventos\",\"routingKey\":\"pedido.estado.aceptado\",\"payload\":\"{\\\"eventId\\\":\\\"demo-$RUN\\\",\\\"eventType\\\":\\\"PEDIDO_ESTADO_CAMBIADO\\\",\\\"orderId\\\":999,\\\"customerId\\\":\\\"demo\\\",\\\"customerName\\\":\\\"Demo\\\",\\\"customerEmail\\\":\\\"demo@falla.test\\\",\\\"previousStatus\\\":\\\"CREADO\\\",\\\"status\\\":\\\"ACEPTADO\\\",\\\"total\\\":1000,\\\"occurredAt\\\":\\\"2026-11-05T12:00:00Z\\\"}\"}"
echo "      (esperando 25 s: 3 reintentos de 5 s cada uno + estadísticas de la consola)"
sleep 25
check "DLQ de documentos" 200 GET /api/rabbitmq/queues/pedidos360.documentos.generar.dlq "$TOKEN_ADMIN"
note "mensajes en la DLQ: $(field messages)"
check "DLQ de notificaciones" 200 GET /api/rabbitmq/queues/pedidos360.notificaciones.pedido.dlq "$TOKEN_ADMIN"
note "mensajes en la DLQ: $(field messages)"
check "Cola de prueba (1 mensaje enrutado)" 200 GET /api/rabbitmq/queues/demo.ep3.cola "$TOKEN_ADMIN"
note "mensajes: $(field messages)"

section "Limpieza: eliminar binding, vaciar y eliminar cola y exchange"
check "Elimina el binding (la clave va en la URL)" 204 DELETE \
  "/api/rabbitmq/bindings?exchange=demo.ep3&queue=demo.ep3.cola&routingKey=demo.saludo" "$TOKEN_ADMIN"
check "Vacía la cola" 200 DELETE /api/rabbitmq/queues/demo.ep3.cola/messages "$TOKEN_ADMIN"
check "Elimina la cola" 204 DELETE /api/rabbitmq/queues/demo.ep3.cola "$TOKEN_ADMIN"
check "Elimina su DLQ" 204 DELETE /api/rabbitmq/queues/demo.ep3.cola.dlq "$TOKEN_ADMIN"
check "Elimina el exchange" 204 DELETE /api/rabbitmq/exchanges/demo.ep3 "$TOKEN_ADMIN"

echo | tee -a "$OUT/resumen.txt"
echo "Resultado: $PASS OK, $FAIL con diferencias. Respuestas en $OUT" | tee -a "$OUT/resumen.txt"
[ "$FAIL" -eq 0 ]
