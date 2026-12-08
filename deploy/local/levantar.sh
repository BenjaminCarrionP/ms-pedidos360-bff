#!/usr/bin/env bash
# Levanta Pedidos360 COMPLETO en este PC, sin AWS (demo local de la EFT):
#   Keycloak (IDaaS) · Kong (API Manager) · frontend Angular · BFF + 7 microservicios · PostgreSQL ·
#   clúster RabbitMQ de 2 nodos · Kafka con 3 Zookeeper y 3 brokers · Kafka UI.
#
# Uso, desde Git Bash con Docker Desktop abierto:
#   ./levantar.sh                 compila todo y levanta (primera vez ~10 min; RAM recomendada para Docker: 8 GB)
#   SKIP_BUILD=1 ./levantar.sh    levanta sin recompilar jars ni frontend
#   ./levantar.sh --bajar         detiene y borra los contenedores (los datos de PostgreSQL se conservan)
#
# Cuentas de prueba (solo para esta demo local, contraseña en DEMO_PASSWORD):
#   emanuel@pedidos360.local → CLIENTE · pedro@pedidos360.local → OPERADOR · anuel@pedidos360.local → ADMINISTRADOR
#   Consola de Keycloak: http://localhost:8180/admin con admin / admin
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/../../.." && pwd)"          # carpeta que contiene los 9 proyectos
COMPOSE=(docker compose -f "$DIR/docker-compose.completo.yml")
DEMO_PASSWORD="${DEMO_PASSWORD:-Pedidos360.Demo}"
SERVICES=(catalog orders notifications rabbit-admin kafka-admin reporting audit bff)

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

if [ "${1:-}" = "--bajar" ]; then
  "${COMPOSE[@]}" down
  exit 0
fi

docker info >/dev/null 2>&1 || { echo "Docker no responde: abre Docker Desktop y vuelve a intentar."; exit 1; }

# Los proyectos piden JDK 21. En este PC JAVA_HOME y el java del PATH apuntan a un JRE 17 (sin javac).
if [ -d "/c/Program Files/Java/jdk-21" ] && ! "${JAVA_HOME:-/nada}/bin/javac" -version 2>&1 | grep -q ' 21'; then
  export JAVA_HOME="/c/Program Files/Java/jdk-21"
fi

# ------------------------------------------------------------------ 1. Jars de los 8 servicios Spring Boot
if [ "${SKIP_BUILD:-}" != "1" ]; then
  mkdir -p "$DIR/jars"
  for svc in "${SERVICES[@]}"; do
    log "Compilando ms-pedidos360-$svc"
    (cd "$ROOT/ms-pedidos360-$svc" && env -u MSYS_NO_PATHCONV ./mvnw -q -B clean package -DskipTests)
    jar="$(ls "$ROOT"/ms-pedidos360-$svc/target/ms-pedidos360-$svc-*.jar | grep -v plain | head -1)"
    cp "$jar" "$DIR/jars/ms-pedidos360-$svc.jar"
  done
fi

# ------------------------------------------------------------------ 2. Llave RSA del IDaaS y configuraciones
# Keycloak firma los tokens con esta llave privada; Kong verifica la firma con la pública. Se genera una sola
# vez y queda en generado/ (fuera de git).
GEN="$DIR/generado"
mkdir -p "$GEN"
if [ ! -f "$GEN/idaas-privada.pem" ]; then
  log "Generando la llave RSA del IDaaS"
  # Rutas relativas y MSYS_NO_PATHCONV: Git Bash no debe convertir "/CN=..." en una ruta de Windows.
  (cd "$GEN" &&
    MSYS_NO_PATHCONV=1 openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out idaas-privada.pem &&
    MSYS_NO_PATHCONV=1 openssl req -x509 -new -key idaas-privada.pem -subj "/CN=pedidos360" -days 3650 \
      -out idaas-certificado.pem &&
    openssl pkey -in idaas-privada.pem -pubout -out idaas-publica.pem)
fi
pem_body() { grep -v -- '-----' "$1" | tr -d '\r\n'; }
PRIV="$(pem_body "$GEN/idaas-privada.pem")"
CERT="$(pem_body "$GEN/idaas-certificado.pem")"
sed -e "s|__PRIVATE_KEY__|$PRIV|" -e "s|__CERTIFICATE__|$CERT|" -e "s|__DEMO_PASSWORD__|$DEMO_PASSWORD|g" \
  "$DIR/keycloak/realm-pedidos360.template.json" > "$GEN/realm-pedidos360.json"
awk -v keyfile="$GEN/idaas-publica.pem" '
  /^__PUBLIC_KEY__$/ { while ((getline line < keyfile) > 0) { sub(/\r$/, "", line); print "          " line }; next }
  { print }' "$DIR/kong/kong.template.yml" > "$GEN/kong.yml"

# ------------------------------------------------------------------ 3. Frontend (build "local": Keycloak + Kong)
if [ "${SKIP_BUILD:-}" != "1" ]; then
  log "Compilando el frontend (configuración local)"
  (cd "$ROOT/frontend-pedidos360" && { [ -d node_modules ] || npm ci; } && npx ng build --configuration local)
fi

# ------------------------------------------------------------------ 4. Contenedores
log "Levantando los contenedores"
"${COMPOSE[@]}" up -d --wait --wait-timeout 600

log "Pedidos360 está arriba"
cat <<URLS
  Frontend ............ http://localhost:4200
  API Manager (Kong) .. http://localhost:8000      consola: http://localhost:8002
  IDaaS (Keycloak) .... http://localhost:8180/admin   (admin / admin, realm "pedidos360")
  RabbitMQ ............ http://localhost:15672 y http://localhost:15673   (guest / guest)
  Kafka UI ............ http://localhost:8090
  Pruebas JWT ......... ./probar-jwt.sh
URLS
