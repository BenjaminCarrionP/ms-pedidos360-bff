#!/usr/bin/env bash
# Paso 5: publica el frontend Angular en AWS Amplify Hosting (HTTPS).
#
# Cognito exige HTTPS en las callback URLs (salvo localhost). En el Learner Lab CloudFront está bloqueado
# para el rol de estudiante, así que se usa Amplify Hosting con despliegue manual (zip del build):
# entrega una URL https://main.<appId>.amplifyapp.com con CDN y certificado incluidos.
#
# Uso:
#   ./05-frontend.sh                 genera environment.ts con los valores reales, compila y publica
#   SKIP_BUILD=1 ./05-frontend.sh    publica el dist/ existente sin recompilar
source "$(dirname "$0")/common.sh"

FRONT_DIR="$ROOT_DIR/frontend-pedidos360"
APP_NAME="$PREFIX-frontend"
BRANCH="main"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Rutas de la SPA (/dashboard, /orders, ...) sin archivo real → index.html con status 200.
SPA_RULES='[{"source":"</^[^.]+$|\\.(?!(css|gif|ico|jpg|jpeg|js|png|txt|svg|woff|woff2|ttf|map|json|webp)$)([^.]+$)/>","target":"/index.html","status":"200"}]'

APP_ID="$(aws amplify list-apps --query "apps[?name=='$APP_NAME'].appId | [0]" --output text)"
if [ "$APP_ID" = "None" ]; then
  log "Creando app de Amplify Hosting $APP_NAME"
  APP_ID="$(aws amplify create-app --name "$APP_NAME" --platform WEB \
    --description "Pedidos360 - frontend Angular" \
    --custom-rules "$SPA_RULES" --query app.appId --output text)"
else
  aws amplify update-app --app-id "$APP_ID" --custom-rules "$SPA_RULES" >/dev/null
fi
aws amplify get-branch --app-id "$APP_ID" --branch-name "$BRANCH" >/dev/null 2>&1 \
  || aws amplify create-branch --app-id "$APP_ID" --branch-name "$BRANCH" --stage PRODUCTION >/dev/null
FRONTEND_URL="https://$BRANCH.$APP_ID.amplifyapp.com"
env_set AMPLIFY_APP_ID "$APP_ID"
env_set FRONTEND_ORIGIN "$FRONTEND_URL"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  log "Generando environment.ts de producción con los valores reales"
  cat > "$FRONT_DIR/src/environments/environment.ts" <<EOF
// Generado por ms-pedidos360-bff/deploy/aws/05-frontend.sh (valores del despliegue en AWS).
// Angular llama al API Gateway, nunca directo al BFF.
export const environment = {
  production: true,
  auth: {
    region: '$(env_get COGNITO_REGION)',
    userPoolId: '$(env_get COGNITO_USER_POOL_ID)',
    clientId: '$(env_get COGNITO_CLIENT_ID)',
    domain: '$(env_get COGNITO_DOMAIN)',
    scope: 'openid email profile pedidos360/pedidos.read pedidos360/pedidos.write',
  },
  api: {
    baseUrl: '$(env_get API_URL)',
  },
};
EOF
  log "Compilando Angular (configuración production)"
  (cd "$FRONT_DIR" && npx ng build --configuration production)
fi

log "Empaquetando dist/ y subiendo a Amplify"
DIST_DIR="$FRONT_DIR/dist/frontend-pedidos360/browser"
python - "$(wp "$DIST_DIR")" "$(wp "$TMP/site.zip")" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for f in files:
            full = os.path.join(root, f)
            z.write(full, os.path.relpath(full, src).replace(os.sep, "/"))
PY
# Cancela despliegues que hayan quedado pendientes de una ejecución anterior.
for j in $(aws amplify list-jobs --app-id "$APP_ID" --branch-name "$BRANCH" \
    --query "jobSummaries[?status=='PENDING'||status=='RUNNING'].jobId" --output text); do
  aws amplify stop-job --app-id "$APP_ID" --branch-name "$BRANCH" --job-id "$j" >/dev/null
done
aws amplify create-deployment --app-id "$APP_ID" --branch-name "$BRANCH" --output json > "$TMP/deployment.json"
JOB_ID="$(python -c "import json,sys; print(json.load(open(sys.argv[1]))['jobId'])" "$(wp "$TMP/deployment.json")")"
UPLOAD_URL="$(python -c "import json,sys; print(json.load(open(sys.argv[1]))['zipUploadUrl'])" "$(wp "$TMP/deployment.json")")"
curl -fsS -X PUT -H "Content-Type: application/zip" --upload-file "$(wp "$TMP/site.zip")" "$UPLOAD_URL"
aws amplify start-deployment --app-id "$APP_ID" --branch-name "$BRANCH" --job-id "$JOB_ID" >/dev/null

for i in $(seq 1 60); do
  STATUS="$(aws amplify get-job --app-id "$APP_ID" --branch-name "$BRANCH" --job-id "$JOB_ID" --query job.summary.status --output text)"
  case "$STATUS" in
    SUCCEED) break ;;
    FAILED|CANCELLED) echo "Despliegue $STATUS"; exit 1 ;;
  esac
  sleep 5
done

log "Frontend publicado: $FRONTEND_URL"
