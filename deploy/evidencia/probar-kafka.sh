#!/usr/bin/env bash
# Evidencia del streaming (EP5/EP6): administración de Kafka por la API, flujo de eventos en tiempo real,
# consumer groups (offsets y lag), manejo de errores (DLT) y auditoría.
# Todo pasa por el API Gateway (JWT) → BFF (rol) → kafka-admin / reporting / audit / orders.
#
# Uso:
#   1. Iniciar sesión en el frontend con el Administrador → "Mi sesión" → "Copiar access token".
#   2. export TOKEN_ADMIN=...   (opcional: TOKEN_OPERADOR=... y TOKEN_CLIENTE=... para probar los 403)
#   3. ./probar-kafka.sh                        (usa API_URL de deploy/.env)
#      API_URL=http://localhost:8080 ./probar-kafka.sh   (contra el BFF local)
#
# Cada respuesta queda guardada en evidencia-kafka-<fecha>/.
set -uo pipefail
wp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else echo "$1"; fi; }

DIR="$(cd "$(dirname "$0")" && pwd)"
API_URL="${API_URL:-$(grep '^API_URL=' "$DIR/../.env" 2>/dev/null | cut -d= -f2-)}"
: "${API_URL:?Define API_URL}"
: "${TOKEN_ADMIN:?Define TOKEN_ADMIN (access token del Administrador)}"

OUT="$DIR/evidencia-kafka-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
PASS=0; FAIL=0; N=0
RUN="$(date +%s)"
DEMO="demo.ep5.$RUN"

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
  printf '%s %3s (esperado %3s)  %-6s %-62s %s\n' "$mark" "$status" "$expected" "$method" "$path" "$desc" | tee -a "$OUT/resumen.txt"
  LAST="$file"
}

# json <expresión JS sobre d>: extrae un dato de la última respuesta (Node.js, ya requerido por el frontend).
json() { node -e "const d=JSON.parse(require('fs').readFileSync(process.argv[1],'utf8')); console.log($1)" "$(wp "$LAST")" 2>/dev/null; }
note() { echo "      → $*" | tee -a "$OUT/resumen.txt"; }
section() { echo "--- $*" | tee -a "$OUT/resumen.txt"; }

echo "API: $API_URL" | tee "$OUT/resumen.txt"

section "Seguridad"
check "Sin token" 401 GET /api/kafka/topics
[ -n "${TOKEN_OPERADOR:-}" ] && check "El Operador no administra Kafka" 403 GET /api/kafka/topics "$TOKEN_OPERADOR"
[ -n "${TOKEN_OPERADOR:-}" ] && check "El Operador sí ve la reportería" 200 GET /api/reports/metrics "$TOKEN_OPERADOR"
[ -n "${TOKEN_CLIENTE:-}" ] && check "El Cliente no ve la reportería" 403 GET /api/reports/metrics "$TOKEN_CLIENTE"

section "Clúster y tópicos del sistema (3 particiones, 3 réplicas)"
check "Clúster: 3 brokers y controlador" 200 GET /api/kafka/cluster "$TOKEN_ADMIN"
note "brokers: $(json "d.brokers.map(b=>b.id+(b.controller?'(controlador)':'')).join(', ')")"
check "Tópicos" 200 GET /api/kafka/topics "$TOKEN_ADMIN"
note "$(json "d.map(t=>t.name+' p='+t.partitions+' rf='+t.replicationFactor+' sub-replicadas='+t.underReplicatedPartitions).join(' | ')")"
check "Pedidos: líder, réplicas e ISR por partición; retención 7 días" 200 GET /api/kafka/topics/pedidos360.pedidos.eventos "$TOKEN_ADMIN"
note "$(json "d.partitions.map(p=>'p'+p.partition+' líder='+p.leader+' isr='+p.isr).join(' | ')+' · cleanup='+d.configs['cleanup.policy'].value+' retention.ms='+d.configs['retention.ms'].value")"
check "Inventario: compactado (último estado por producto)" 200 GET /api/kafka/topics/pedidos360.inventario.stock "$TOKEN_ADMIN"
note "cleanup.policy=$(json "d.configs['cleanup.policy'].value") min.insync.replicas=$(json "d.configs['min.insync.replicas'].value")"

section "Administración: crear, configurar, ampliar y eliminar un tópico"
check "Crea $DEMO" 201 POST /api/kafka/topics "$TOKEN_ADMIN" \
  "{\"name\":\"$DEMO\",\"partitions\":3,\"replicationFactor\":3,\"configs\":{\"retention.ms\":\"3600000\"}}"
check "Tópico duplicado" 409 POST /api/kafka/topics "$TOKEN_ADMIN" "{\"name\":\"$DEMO\",\"partitions\":1,\"replicationFactor\":1}"
check "Configuración no permitida" 400 POST /api/kafka/topics "$TOKEN_ADMIN" \
  '{"name":"demo.malo","partitions":1,"replicationFactor":3,"configs":{"unclean.leader.election.enable":"true"}}'
check "Modifica retención y política" 200 PATCH "/api/kafka/topics/$DEMO/configs" "$TOKEN_ADMIN" \
  '{"set":{"retention.ms":"7200000","cleanup.policy":"compact,delete"}}'
check "Aumenta a 6 particiones" 200 POST "/api/kafka/topics/$DEMO/partitions" "$TOKEN_ADMIN" '{"count":6}'
check "No se pueden reducir particiones" 400 POST "/api/kafka/topics/$DEMO/partitions" "$TOKEN_ADMIN" '{"count":2}'
check "Mensaje de prueba" 201 POST "/api/kafka/topics/$DEMO/messages" "$TOKEN_ADMIN" '{"key":"k1","value":"{\"hola\":\"kafka\"}"}'
note "partición $(json d.partition), offset $(json d.offset)"
check "Lee el mensaje" 200 GET "/api/kafka/topics/$DEMO/messages?limit=5" "$TOKEN_ADMIN"
check "Un tópico del sistema no se elimina" 409 DELETE /api/kafka/topics/pedidos360.pedidos.eventos "$TOKEN_ADMIN"
check "Elimina $DEMO" 204 DELETE "/api/kafka/topics/$DEMO" "$TOKEN_ADMIN"

section "Flujo en tiempo real: un pedido nuevo llega a reportería y auditoría"
check "Métricas antes" 200 GET /api/reports/metrics "$TOKEN_ADMIN"
BEFORE="$(json d.orders.total)"
check "Crea un pedido (orders publica PEDIDO_CREADO)" 201 POST /api/orders "$TOKEN_ADMIN" \
  '{"notes":"evidencia EP5","items":[{"productId":1,"quantity":1}]}'
ORDER_ID="$(json d.id)"
sleep 3
check "Métricas después (reportería consumió el evento)" 200 GET /api/reports/metrics "$TOKEN_ADMIN"
note "pedidos: $BEFORE → $(json d.orders.total) · último evento: $(json "d.stream.recent[0].eventType+' '+d.stream.recent[0].topic+'-'+d.stream.recent[0].partition+'@'+d.stream.recent[0].offset+' latencia '+d.stream.recent[0].latencyMs+' ms'")"
check "Auditoría del pedido #$ORDER_ID" 200 GET "/api/audit?entity=PEDIDO&entityId=$ORDER_ID" "$TOKEN_ADMIN"
note "$(json "d.map(a=>a.summary).join(' | ')")"

section "Consumer groups: miembros, offsets y lag"
check "Grupos" 200 GET /api/kafka/consumer-groups "$TOKEN_ADMIN"
note "$(json "d.map(g=>g.groupId+'='+g.state).join(', ')")"
check "Reportería: 1 consumidor por partición y lag" 200 GET /api/kafka/consumer-groups/pedidos360-reporteria "$TOKEN_ADMIN"
note "miembros=$(json d.members.length) lag total=$(json d.totalLag) asignador=$(json d.assignor)"
check "Auditoría (grupo independiente, mismos tópicos)" 200 GET /api/kafka/consumer-groups/pedidos360-auditoria "$TOKEN_ADMIN"
note "miembros=$(json d.members.length) lag total=$(json d.totalLag)"
check "No se mueven offsets de un grupo activo" 409 POST /api/kafka/consumer-groups/pedidos360-reporteria/reset-offsets "$TOKEN_ADMIN" \
  '{"topic":"pedidos360.pedidos.eventos","to":"EARLIEST"}'

section "Manejo de errores: evento inválido → DLT → auditoría"
check "Publica un evento que no cumple el contrato" 201 POST /api/kafka/topics/pedidos360.pedidos.eventos/messages "$TOKEN_ADMIN" \
  "{\"key\":\"evidencia-$RUN\",\"value\":\"{\\\"eventType\\\":\\\"PEDIDO_CREADO\\\",\\\"orderId\\\":\\\"no-es-numero\\\"}\"}"
sleep 4
check "El evento quedó en el DLT con el motivo en los headers" 200 GET "/api/kafka/topics/pedidos360.pedidos.eventos.DLT/messages?limit=4" "$TOKEN_ADMIN"
note "$(json "d.filter(m=>m.key==='evidencia-$RUN').map(m=>m.headers['kafka_dlt-original-consumer-group']+': '+m.headers['kafka_dlt-exception-fqcn'].split('.').pop()).join(' | ')")"
check "Auditoría de eventos rechazados" 200 GET "/api/audit?outcome=RECHAZADO&limit=2" "$TOKEN_ADMIN"
note "$(json "d.map(a=>a.summary).join(' | ')")"
check "Resumen de auditoría (24 h)" 200 GET /api/audit/summary "$TOKEN_ADMIN"

echo | tee -a "$OUT/resumen.txt"
echo "Resultado: $PASS OK, $FAIL con diferencias. Respuestas en $OUT" | tee -a "$OUT/resumen.txt"
[ "$FAIL" -eq 0 ]
