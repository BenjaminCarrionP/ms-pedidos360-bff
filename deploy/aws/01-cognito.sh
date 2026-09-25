#!/usr/bin/env bash
# Paso 1: Amazon Cognito (IDaaS) para Pedidos360.
#
#  User Pool "pedidos360-users"
#    - Registro abierto (sign-up) con email verificado; atributo "name" obligatorio.
#    - Grupos = roles: ADMINISTRADOR, OPERADOR, CLIENTE → claim "cognito:groups" del access token.
#    - Resource server "pedidos360" con scopes pedidos.read y pedidos.write.
#    - Lambda de triggers: CLIENTE por defecto al registrarse + email/name en el access token.
#  App client "pedidos360-spa": cliente público (sin secreto), Authorization Code + PKCE.
#  Dominio del login administrado (Hosted UI).
#
# Es idempotente. Se vuelve a ejecutar al final para registrar la URL del frontend (Amplify) en callback/logout.
source "$(dirname "$0")/common.sh"

POOL_NAME="$PREFIX-users"
FUNCTION="$PREFIX-cognito-triggers"
FRONTEND_URL="${FRONTEND_URL:-$(env_get FRONTEND_ORIGIN)}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

log "Lambda de triggers ($FUNCTION, rol LabRole)"
python -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.write(sys.argv[2],'index.mjs'); z.close()" \
  "$(wp "$TMP/lambda.zip")" "$(wp "$DEPLOY_DIR/cognito/lambda/index.mjs")"
if aws lambda get-function --function-name "$FUNCTION" >/dev/null 2>&1; then
  aws lambda update-function-code --function-name "$FUNCTION" --zip-file "fileb://$(wp "$TMP/lambda.zip")" >/dev/null
else
  aws lambda create-function --function-name "$FUNCTION" --runtime nodejs22.x --handler index.handler \
    --role "$LAB_ROLE_ARN" --zip-file "fileb://$(wp "$TMP/lambda.zip")" --timeout 10 \
    --environment "Variables={DEFAULT_GROUP=CLIENTE}" >/dev/null
  aws lambda wait function-active-v2 --function-name "$FUNCTION"
fi
LAMBDA_ARN="$(aws lambda get-function --function-name "$FUNCTION" --query Configuration.FunctionArn --output text)"

POOL_ID="$(aws cognito-idp list-user-pools --max-results 60 --query "UserPools[?Name=='$POOL_NAME'].Id | [0]" --output text)"
if [ "$POOL_ID" = "None" ]; then
  log "Creando User Pool $POOL_NAME"
  POOL_ID="$(aws cognito-idp create-user-pool --pool-name "$POOL_NAME" \
    --user-pool-tier ESSENTIALS \
    --username-attributes email \
    --auto-verified-attributes email \
    --schema Name=name,AttributeDataType=String,Required=true,Mutable=true \
    --policies 'PasswordPolicy={MinimumLength=8,RequireUppercase=true,RequireLowercase=true,RequireNumbers=true,RequireSymbols=false,TemporaryPasswordValidityDays=7}' \
    --admin-create-user-config AllowAdminCreateUserOnly=false \
    --account-recovery-setting 'RecoveryMechanisms=[{Priority=1,Name=verified_email}]' \
    --verification-message-template '{"DefaultEmailOption":"CONFIRM_WITH_CODE","EmailSubject":"Pedidos360 - código de verificación","EmailMessage":"Tu código de verificación de Pedidos360 es {####}"}' \
    --lambda-config "PostConfirmation=$LAMBDA_ARN,PreTokenGenerationConfig={LambdaVersion=V2_0,LambdaArn=$LAMBDA_ARN}" \
    --query UserPool.Id --output text)"
fi
POOL_ARN="$(aws cognito-idp describe-user-pool --user-pool-id "$POOL_ID" --query UserPool.Arn --output text)"
aws lambda add-permission --function-name "$FUNCTION" --statement-id cognito-invoke \
  --action lambda:InvokeFunction --principal cognito-idp.amazonaws.com --source-arn "$POOL_ARN" >/dev/null 2>&1 || true

log "Grupos (roles)"
for entry in "ADMINISTRADOR|1|Administra productos, stock y la operación global" \
             "OPERADOR|2|Gestiona pedidos, cambios de estado y stock" \
             "CLIENTE|3|Crea y sigue sus propios pedidos"; do
  IFS='|' read -r GROUP PRECEDENCE DESC <<< "$entry"
  aws cognito-idp get-group --user-pool-id "$POOL_ID" --group-name "$GROUP" >/dev/null 2>&1 \
    || aws cognito-idp create-group --user-pool-id "$POOL_ID" --group-name "$GROUP" \
         --precedence "$PRECEDENCE" --description "$DESC" >/dev/null
  echo "  $GROUP"
done

log "Resource server de la API (scopes)"
aws cognito-idp describe-resource-server --user-pool-id "$POOL_ID" --identifier "$PREFIX" >/dev/null 2>&1 \
  || aws cognito-idp create-resource-server --user-pool-id "$POOL_ID" --identifier "$PREFIX" --name "Pedidos360 API" \
       --scopes 'ScopeName=pedidos.read,ScopeDescription=Leer pedidos y catálogo' \
                'ScopeName=pedidos.write,ScopeDescription=Crear y modificar pedidos y catálogo' >/dev/null

CALLBACKS=("http://localhost:4200/callback")
LOGOUTS=("http://localhost:4200/login")
if [ -n "$FRONTEND_URL" ]; then
  CALLBACKS+=("$FRONTEND_URL/callback")
  LOGOUTS+=("$FRONTEND_URL/login")
fi
CLIENT_ARGS=(--allowed-o-auth-flows code --allowed-o-auth-flows-user-pool-client
  --allowed-o-auth-scopes openid email profile "$PREFIX/pedidos.read" "$PREFIX/pedidos.write"
  --callback-urls "${CALLBACKS[@]}" --logout-urls "${LOGOUTS[@]}"
  --supported-identity-providers COGNITO
  --explicit-auth-flows ALLOW_REFRESH_TOKEN_AUTH ALLOW_USER_SRP_AUTH
  --prevent-user-existence-errors ENABLED --enable-token-revocation
  --access-token-validity 60 --id-token-validity 60 --refresh-token-validity 12
  --token-validity-units AccessToken=minutes,IdToken=minutes,RefreshToken=hours)

CLIENT_ID="$(aws cognito-idp list-user-pool-clients --user-pool-id "$POOL_ID" \
  --query "UserPoolClients[?ClientName=='$PREFIX-spa'].ClientId | [0]" --output text)"
if [ "$CLIENT_ID" = "None" ]; then
  log "Creando app client $PREFIX-spa (público, Authorization Code + PKCE)"
  CLIENT_ID="$(aws cognito-idp create-user-pool-client --user-pool-id "$POOL_ID" --client-name "$PREFIX-spa" \
    --no-generate-secret "${CLIENT_ARGS[@]}" --query UserPoolClient.ClientId --output text)"
else
  log "Actualizando app client $CLIENT_ID (callback/logout URLs)"
  aws cognito-idp update-user-pool-client --user-pool-id "$POOL_ID" --client-id "$CLIENT_ID" \
    --client-name "$PREFIX-spa" "${CLIENT_ARGS[@]}" >/dev/null
fi

log "Dominio del login administrado"
DOMAIN_PREFIX="$PREFIX-$ACCOUNT_ID"
if [ "$(aws cognito-idp describe-user-pool-domain --domain "$DOMAIN_PREFIX" --query 'DomainDescription.UserPoolId' --output text)" != "$POOL_ID" ]; then
  aws cognito-idp create-user-pool-domain --domain "$DOMAIN_PREFIX" --user-pool-id "$POOL_ID" \
    --managed-login-version 1 >/dev/null
fi
DOMAIN_URL="https://$DOMAIN_PREFIX.auth.$AWS_REGION.amazoncognito.com"

env_set COGNITO_REGION "$AWS_REGION"
env_set COGNITO_USER_POOL_ID "$POOL_ID"
env_set COGNITO_CLIENT_ID "$CLIENT_ID"
env_set COGNITO_DOMAIN "$DOMAIN_URL"

log "Cognito listo"
echo "  User Pool:   $POOL_ID"
echo "  App client:  $CLIENT_ID"
echo "  Issuer:      https://cognito-idp.$AWS_REGION.amazonaws.com/$POOL_ID"
echo "  Login:       $DOMAIN_URL"
