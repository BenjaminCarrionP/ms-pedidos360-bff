# ms-pedidos360-bff

Backend for Frontend de **Pedidos360** (DSY1107 · Desarrollo Cloud Native I). Es la única puerta del
frontend hacia los microservicios: valida de nuevo el JWT que ya revisó el API Gateway (defensa en
profundidad), aplica la autorización por rol y llama a `orders` y `catalog`. **No se conecta a la base
de datos.**

## Arquitectura

```
Angular (Amplify Hosting) ──login OIDC──▶ Amazon Cognito (User Pool: grupos + scopes)
     │  Authorization: Bearer <access token>
     ▼
API Gateway HTTP API ── JWT Authorizer: firma, issuer, client_id, exp + scope por ruta
     │
     ▼  (EC2, docker compose)
ms-pedidos360-bff :8080 ── valida el JWT otra vez + autorización por rol
     ├──▶ ms-pedidos360-orders  :8081 ──▶ RDS PostgreSQL (esquema orders)
     │         └──▶ catalog (descuenta/repone stock al aceptar/cancelar)
     └──▶ ms-pedidos360-catalog :8082 ──▶ RDS PostgreSQL (esquema catalog)
```

Solo el puerto 8080 del BFF es alcanzable desde fuera de la EC2; `orders` y `catalog` viven en la red
interna de Docker y la base de datos solo acepta conexiones desde el security group del backend.

## Validación del JWT (`config/JwtConfig.java`)

| Qué se valida | Cómo |
|---|---|
| Firma | RS256 contra el JWKS del User Pool (descubierto en `{issuer}/.well-known/openid-configuration`) |
| Issuer | `iss` = `https://cognito-idp.{region}.amazonaws.com/{userPoolId}` |
| Audiencia | `client_id` = App Client de Pedidos360 (los access tokens de Cognito no traen `aud`) |
| Tipo de token | `token_use` = `access` (un ID token enviado como Bearer se rechaza) |
| Vigencia | `exp` / `nbf` con 60 s de tolerancia de reloj |

Respuestas de error en JSON (`security/JsonSecurityHandlers.java`):

- **401**: sin token, token mal formado, firma inválida, expirado, issuer o client_id incorrectos. Incluye
  el header `WWW-Authenticate` (RFC 6750).
- **403**: token válido, pero sin el grupo o scope que exige el endpoint, o acceso a datos de otro cliente.

`RequestAuditFilter` registra cada petición: `GET /api/orders -> 403 (12 ms) usuario=... roles=[CLIENTE]`.

## Autorización

Los roles son los **grupos de Cognito** (claim `cognito:groups`) y los permisos de la aplicación son los
**scopes** (`pedidos360/pedidos.read`, `pedidos360/pedidos.write`). Cada endpoint exige ambos.

| Endpoint | Cliente | Operador | Administrador |
|---|---|---|---|
| `GET /api/me` | ✔ (basta un token válido) | ✔ | ✔ |
| `GET /api/dashboard` | resumen de sus pedidos | pedidos + stock bajo | todo |
| `GET /api/catalog/products[/{id}]` | ✔ (solo activos) | ✔ | ✔ |
| `POST/PUT/DELETE /api/catalog/products` | 403 | 403 | ✔ |
| `PATCH /api/catalog/products/{id}/stock` | 403 | ✔ | ✔ |
| `GET /api/orders[/{id}]` | solo los propios | todos | todos |
| `POST /api/orders` | ✔ (a su nombre, según el token) | ✔ | ✔ |
| `PATCH /api/orders/{id}/status` | solo cancelar los propios en CREADO | ✔ | ✔ |
| `DELETE /api/orders/{id}` | 403 | 403 | ✔ |

El dueño de un pedido siempre sale del `sub` del token, nunca del cuerpo de la petición.

## Ejecutar en local

Requiere JDK 21. Primero levantar `ms-pedidos360-catalog` (8082) y `ms-pedidos360-orders` (8081).

```bash
COGNITO_USER_POOL_ID=us-east-1_XXXXXXXXX COGNITO_CLIENT_ID=xxxxxxxx ./mvnw spring-boot:run
```

| Variable | Uso | Por defecto |
|---|---|---|
| `COGNITO_REGION` | región del User Pool | `us-east-1` |
| `COGNITO_USER_POOL_ID` | define el issuer esperado | — |
| `COGNITO_CLIENT_ID` | client_id aceptado | — |
| `ORDERS_URL` / `CATALOG_URL` | microservicios internos | `http://localhost:8081` / `:8082` |
| `CORS_ALLOWED_ORIGINS` | CORS para desarrollo local | `http://localhost:4200` |

## Pruebas

```bash
./mvnw test
```

- `JwtValidationTests` (8): tokens RS256 firmados de verdad. Acepta el válido y rechaza firma de otra
  llave, payload alterado, otro User Pool, otro app client, ID token como Bearer y token expirado.
- `AuthorizationTests` (15): 401 sin token y con token inválido, 403 por rol o scope (el mensaje indica
  qué roles y scopes trae el token), reglas por actor (el Cliente solo ve y cancela lo suyo), 409 de
  negocio propagado y dashboard por rol.

Lambda de Cognito (`deploy/cognito/lambda`, requiere Node.js):

```bash
node --test deploy/cognito/lambda/
```

Verifica que el trigger Pre Token Generation V2 conserva `cognito:groups`: si la respuesta no incluye
`groupOverrideDetails`, Cognito elimina los grupos del token y todos los usuarios quedan sin rol.

## Despliegue en AWS (Learner Lab)

Todo está automatizado en `deploy/aws` (Git Bash + AWS CLI, credenciales del Learner Lab en
`~/.aws/credentials`):

```bash
cd deploy/aws
./deploy-all.sh
```

| Script | Crea |
|---|---|
| `01-cognito.sh` | User Pool, grupos, resource server/scopes, app client (Auth Code + PKCE), dominio, Lambda de triggers |
| `02-database.sh` | RDS PostgreSQL privado + security group (5432 solo desde el backend) |
| `03-backend.sh` | Compila, sube a S3, EC2 t3.medium con IP elástica y docker compose |
| `04-api-gateway.sh` | HTTP API, JWT Authorizer, 13 rutas con scope, CORS (el Gateway responde el preflight OPTIONS), throttling y logs de acceso |
| `05-frontend.sh` | Build de Angular y publicación en AWS Amplify Hosting (HTTPS; CloudFront está bloqueado en el Learner Lab) |

## Evidencia de rutas (EP2)

En `deploy/evidencia/` hay dos formas de probar las 13 rutas del API Gateway con y sin token, por rol:

- **Postman**: importar `Pedidos360.postman_collection.json`, pegar en las variables de la colección los
  access tokens de los 3 roles (frontend → Mi sesión → Copiar access token) y ejecutar la colección
  completa. Son 36 requests con pruebas que verifican 200/201/204/400/401/403/404/409.
- **Script**: `TOKEN_CLIENTE=... TOKEN_OPERADOR=... TOKEN_ADMIN=... ./probar-rutas.sh` guarda cada
  respuesta en `evidencia-<fecha>/` e incluye las pruebas de CORS.

Los scripts son idempotentes: si el Learner Lab se reinicia, basta volver a ejecutarlos. La EC2 descarga
la última versión desde S3 en cada arranque.
