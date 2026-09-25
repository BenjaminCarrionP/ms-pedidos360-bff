#!/usr/bin/env bash
# Paso 5: publica el frontend Angular en S3 (privado) detrás de CloudFront (HTTPS).
# Cognito exige HTTPS en las callback URLs (salvo localhost), por eso CloudFront.
#
# Uso:
#   ./03-frontend.sh            crea la infraestructura (si no existe), compila y publica
#   SKIP_BUILD=1 ./03-frontend.sh   publica el dist/ existente sin recompilar
source "$(dirname "$0")/common.sh"

FRONT_DIR="$ROOT_DIR/frontend-pedidos360"

log "Bucket privado $FRONTEND_BUCKET"
aws s3api head-bucket --bucket "$FRONTEND_BUCKET" 2>/dev/null \
  || aws s3api create-bucket --bucket "$FRONTEND_BUCKET" >/dev/null
aws s3api put-public-access-block --bucket "$FRONTEND_BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

DIST_ID="$(env_get CLOUDFRONT_ID)"
if [ -z "$DIST_ID" ]; then
  log "Origin Access Control + distribución CloudFront"
  OAC_ID="$(aws cloudfront list-origin-access-controls \
    --query "OriginAccessControlList.Items[?Name=='$PREFIX-oac'].Id | [0]" --output text)"
  if [ "$OAC_ID" = "None" ]; then
    OAC_ID="$(aws cloudfront create-origin-access-control --origin-access-control-config \
      "Name=$PREFIX-oac,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3" \
      --query OriginAccessControl.Id --output text)"
  fi

  CONFIG="$(mktemp)"
  cat > "$CONFIG" <<EOF
{
  "CallerReference": "$PREFIX-$(date +%s)",
  "Comment": "Pedidos360 frontend (Angular)",
  "Enabled": true,
  "DefaultRootObject": "index.html",
  "PriceClass": "PriceClass_100",
  "Origins": { "Quantity": 1, "Items": [ {
    "Id": "s3-frontend",
    "DomainName": "$FRONTEND_BUCKET.s3.$AWS_REGION.amazonaws.com",
    "OriginAccessControlId": "$OAC_ID",
    "S3OriginConfig": { "OriginAccessIdentity": "" }
  } ] },
  "DefaultCacheBehavior": {
    "TargetOriginId": "s3-frontend",
    "ViewerProtocolPolicy": "redirect-to-https",
    "CachePolicyId": "658327ea-f89d-4fab-a63d-7e88639e58f6",
    "Compress": true,
    "AllowedMethods": { "Quantity": 2, "Items": ["GET", "HEAD"] }
  },
  "CustomErrorResponses": { "Quantity": 2, "Items": [
    { "ErrorCode": 403, "ResponsePagePath": "/index.html", "ResponseCode": "200", "ErrorCachingMinTTL": 0 },
    { "ErrorCode": 404, "ResponsePagePath": "/index.html", "ResponseCode": "200", "ErrorCachingMinTTL": 0 }
  ] }
}
EOF
  DIST_ID="$(aws cloudfront create-distribution --distribution-config "file://$(wp "$CONFIG")" --query Distribution.Id --output text)"
  rm -f "$CONFIG"
  env_set CLOUDFRONT_ID "$DIST_ID"

  # Solo CloudFront (esta distribución) puede leer el bucket.
  POLICY="$(mktemp)"
  cat > "$POLICY" <<EOF
{ "Version": "2012-10-17", "Statement": [ {
  "Sid": "AllowCloudFrontOnly",
  "Effect": "Allow",
  "Principal": { "Service": "cloudfront.amazonaws.com" },
  "Action": "s3:GetObject",
  "Resource": "arn:aws:s3:::$FRONTEND_BUCKET/*",
  "Condition": { "StringEquals": { "AWS:SourceArn": "arn:aws:cloudfront::$ACCOUNT_ID:distribution/$DIST_ID" } }
} ] }
EOF
  aws s3api put-bucket-policy --bucket "$FRONTEND_BUCKET" --policy "file://$(wp "$POLICY")"
  rm -f "$POLICY"
fi

DOMAIN="$(aws cloudfront get-distribution --id "$DIST_ID" --query Distribution.DomainName --output text)"
env_set FRONTEND_ORIGIN "https://$DOMAIN"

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

log "Publicando en S3"
DIST_DIR="$FRONT_DIR/dist/frontend-pedidos360/browser"
aws s3 sync "$(wp "$DIST_DIR")" "s3://$FRONTEND_BUCKET/" --delete --exclude index.html \
  --cache-control "public,max-age=31536000,immutable" --only-show-errors
aws s3 cp "$(wp "$DIST_DIR/index.html")" "s3://$FRONTEND_BUCKET/index.html" --cache-control "no-cache" --only-show-errors
aws cloudfront create-invalidation --distribution-id "$DIST_ID" --paths "/index.html" "/" >/dev/null

log "Frontend: https://$DOMAIN  (la primera vez CloudFront tarda ~5 min en propagarse)"
