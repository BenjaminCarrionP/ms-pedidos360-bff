#!/usr/bin/env bash
# Evidencia del funcionamiento de cada ruta del API Gateway, con y sin token, por rol.
#
# Uso:
#   1. Iniciar sesión en el frontend con cada usuario de prueba → "Mi sesión" → "Copiar access token".
#   2. export TOKEN_CLIENTE=...  TOKEN_OPERADOR=...  TOKEN_ADMIN=...
#   3. ./probar-rutas.sh                       (usa API_URL de deploy/.env)
#      API_URL=https://xxxx.execute-api.us-east-1.amazonaws.com ./probar-rutas.sh
#      Demo local (deploy/local): API_URL=http://localhost:8000 ./probar-rutas.sh
#
# Cada respuesta queda guardada en evidencia-<fecha>/ para adjuntarla o mostrarla.
set -uo pipefail
# En Windows "python" puede ser el alias de la Microsoft Store: se usa el lanzador "py" si existe.
python() { if command -v py >/dev/null 2>&1; then py "$@"; else command python "$@"; fi; }
wp() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else echo "$1"; fi; }

DIR="$(cd "$(dirname "$0")" && pwd)"
API_URL="${API_URL:-$(grep '^API_URL=' "$DIR/../.env" 2>/dev/null | cut -d= -f2-)}"
: "${API_URL:?Define API_URL}"
: "${TOKEN_CLIENTE:?Define TOKEN_CLIENTE}" "${TOKEN_OPERADOR:?Define TOKEN_OPERADOR}" "${TOKEN_ADMIN:?Define TOKEN_ADMIN}"
ORIGIN="${ORIGIN:-$(grep '^FRONTEND_ORIGIN=' "$DIR/../.env" 2>/dev/null | cut -d= -f2-)}"
ORIGIN="${ORIGIN:-http://localhost:4200}"

OUT="$DIR/evidencia-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
PASS=0; FAIL=0; N=0

# Token de Cliente con el payload modificado (se autoasigna ADMINISTRADOR) y la firma original.
TOKEN_ALTERADO="$(python - "$TOKEN_CLIENTE" <<'PY'
import base64, json, sys
h, p, s = sys.argv[1].split('.')
claims = json.loads(base64.urlsafe_b64decode(p + '=' * (-len(p) % 4)))
claims['cognito:groups'] = ['ADMINISTRADOR']
p2 = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip('=')
print(f"{h}.{p2}.{s}")
PY
)"

# check <descripción> <status esperado> <método> <ruta> [token] [body]
check() {
  local desc="$1" expected="$2" method="$3" path="$4" token="${5:-}" body="${6:-}"
  N=$((N + 1))
  local file="$OUT/$(printf '%02d' $N)-${method}-$(echo "$path" | tr '/{}?=&' '_____').json"
  local args=(-s -o "$(wp "$file")" -w '%{http_code}' -X "$method" "$API_URL$path")
  [ -n "$token" ] && args+=(-H "Authorization: Bearer $token")
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' -d "$body")
  local status
  status="$(curl "${args[@]}")"
  if [ "$status" = "$expected" ]; then PASS=$((PASS + 1)); mark="OK "; else FAIL=$((FAIL + 1)); mark="ERR"; fi
  printf '%s %3s (esperado %3s)  %-6s %-40s %s\n' "$mark" "$status" "$expected" "$method" "$path" "$desc" | tee -a "$OUT/resumen.txt"
  LAST="$file"
}

json_field() { python -c "import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$(wp "$1")" "$2"; }

echo "API: $API_URL" | tee "$OUT/resumen.txt"
echo "--- Autenticación (API Gateway + BFF)" | tee -a "$OUT/resumen.txt"
check "Sin token"                              401 GET  /api/orders
check "Token basura"                           401 GET  /api/orders "abc.def.ghi"
check "Token alterado (se pone ADMINISTRADOR)" 401 GET  /api/orders "$TOKEN_ALTERADO"
check "Token válido"                           200 GET  /api/me "$TOKEN_CLIENTE"

echo "--- Cliente" | tee -a "$OUT/resumen.txt"
check "Dashboard propio"                       200 GET  /api/dashboard "$TOKEN_CLIENTE"
check "Ver catálogo"                           200 GET  /api/catalog/products "$TOKEN_CLIENTE"
check "Ver un producto"                        200 GET  /api/catalog/products/1 "$TOKEN_CLIENTE"
check "Crear producto (no permitido)"          403 POST /api/catalog/products "$TOKEN_CLIENTE" '{"sku":"X-CLI","name":"X","price":100,"stock":1}'
check "Ajustar stock (no permitido)"           403 PATCH /api/catalog/products/1/stock "$TOKEN_CLIENTE" '{"delta":1}'
check "Crear pedido"                           201 POST /api/orders "$TOKEN_CLIENTE" '{"notes":"evidencia","items":[{"productId":1,"quantity":1},{"productId":2,"quantity":2}]}'
ORDER_ID="$(json_field "$LAST" id)"
check "Crear pedido sin items"                 400 POST /api/orders "$TOKEN_CLIENTE" '{"items":[]}'
check "Listar sus pedidos"                     200 GET  /api/orders "$TOKEN_CLIENTE"
check "Ver su pedido"                          200 GET  "/api/orders/$ORDER_ID" "$TOKEN_CLIENTE"
check "Aceptar su pedido (no permitido)"       403 PATCH "/api/orders/$ORDER_ID/status" "$TOKEN_CLIENTE" '{"status":"ACEPTADO"}'

echo "--- Operador" | tee -a "$OUT/resumen.txt"
check "Listar todos los pedidos"               200 GET  /api/orders "$TOKEN_OPERADOR"
check "Filtrar por estado"                     200 GET  "/api/orders?status=CREADO" "$TOKEN_OPERADOR"
check "Ver pedido de un cliente"               200 GET  "/api/orders/$ORDER_ID" "$TOKEN_OPERADOR"
check "Despachar sin aceptar (regla negocio)"  409 PATCH "/api/orders/$ORDER_ID/status" "$TOKEN_OPERADOR" '{"status":"DESPACHADO"}'
check "Aceptar (descuenta stock)"              200 PATCH "/api/orders/$ORDER_ID/status" "$TOKEN_OPERADOR" '{"status":"ACEPTADO"}'
check "Pasar a preparación"                    200 PATCH "/api/orders/$ORDER_ID/status" "$TOKEN_OPERADOR" '{"status":"EN_PREPARACION"}'
check "Ajustar stock"                          200 PATCH /api/catalog/products/1/stock "$TOKEN_OPERADOR" '{"delta":5}'
check "Crear producto (no permitido)"          403 POST /api/catalog/products "$TOKEN_OPERADOR" '{"sku":"X-OPE","name":"X","price":100,"stock":1}'
check "Eliminar pedido (no permitido)"         403 DELETE "/api/orders/$ORDER_ID" "$TOKEN_OPERADOR"
check "Dashboard de operación"                 200 GET  /api/dashboard "$TOKEN_OPERADOR"

echo "--- Administrador" | tee -a "$OUT/resumen.txt"
SKU="EVI-$(date +%H%M%S)"
check "Crear producto"                         201 POST /api/catalog/products "$TOKEN_ADMIN" "{\"sku\":\"$SKU\",\"name\":\"Producto evidencia\",\"price\":1990,\"stock\":10}"
PRODUCT_ID="$(json_field "$LAST" id)"
check "SKU duplicado (regla negocio)"          409 POST /api/catalog/products "$TOKEN_ADMIN" "{\"sku\":\"$SKU\",\"name\":\"Otro\",\"price\":1990,\"stock\":10}"
check "Editar producto"                        200 PUT  "/api/catalog/products/$PRODUCT_ID" "$TOKEN_ADMIN" "{\"sku\":\"$SKU\",\"name\":\"Producto evidencia (editado)\",\"price\":2490,\"stock\":8}"
check "Eliminar producto"                      204 DELETE "/api/catalog/products/$PRODUCT_ID" "$TOKEN_ADMIN"
check "Producto eliminado"                     404 GET  "/api/catalog/products/$PRODUCT_ID" "$TOKEN_ADMIN"
check "Despachar"                              200 PATCH "/api/orders/$ORDER_ID/status" "$TOKEN_ADMIN" '{"status":"DESPACHADO"}'
check "Entregar"                               200 PATCH "/api/orders/$ORDER_ID/status" "$TOKEN_ADMIN" '{"status":"ENTREGADO"}'
check "Eliminar pedido entregado (regla)"      409 DELETE "/api/orders/$ORDER_ID" "$TOKEN_ADMIN"
check "Dashboard global"                       200 GET  /api/dashboard "$TOKEN_ADMIN"

echo "--- CORS" | tee -a "$OUT/resumen.txt"
N=$((N + 1))
PREFLIGHT="$(curl -s -i -X OPTIONS "$API_URL/api/orders" -H "Origin: $ORIGIN" \
  -H 'Access-Control-Request-Method: POST' -H 'Access-Control-Request-Headers: authorization,content-type')"
echo "$PREFLIGHT" > "$OUT/$(printf '%02d' $N)-OPTIONS-preflight.txt"
if echo "$PREFLIGHT" | grep -qi "access-control-allow-origin: $ORIGIN"; then PASS=$((PASS + 1)); m="OK "; else FAIL=$((FAIL + 1)); m="ERR"; fi
printf '%s Preflight desde %s permitido\n' "$m" "$ORIGIN" | tee -a "$OUT/resumen.txt"
N=$((N + 1))
EVIL="$(curl -s -i -X OPTIONS "$API_URL/api/orders" -H "Origin: https://sitio-malicioso.example" -H 'Access-Control-Request-Method: GET')"
echo "$EVIL" > "$OUT/$(printf '%02d' $N)-OPTIONS-origen-no-permitido.txt"
# El API Gateway omite el header; Kong (demo local, un solo origen configurado) responde siempre con el origen
# permitido. En ambos casos el navegador bloquea al sitio ajeno: lo que no debe pasar es que se le autorice a él.
if echo "$EVIL" | grep -qi "access-control-allow-origin: \(https://sitio-malicioso.example\|\*\)"; then FAIL=$((FAIL + 1)); m="ERR"; else PASS=$((PASS + 1)); m="OK "; fi
printf '%s Origen no permitido: la respuesta no lo autoriza\n' "$m" | tee -a "$OUT/resumen.txt"

echo | tee -a "$OUT/resumen.txt"
echo "Resultado: $PASS OK, $FAIL con diferencias. Respuestas guardadas en $OUT" | tee -a "$OUT/resumen.txt"
[ "$FAIL" -eq 0 ]
