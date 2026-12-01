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
     │         ├──▶ catalog (descuenta/repone stock al aceptar/cancelar)
     │         └──publica──▶ pedidos360.eventos (topic) · pedidos360.documentos (direct)
     ├──▶ ms-pedidos360-catalog :8082 ──▶ RDS PostgreSQL (esquema catalog)
     │         └──publica──▶ pedidos360.eventos (topic): catalogo.stock.bajo
     ├──▶ ms-pedidos360-rabbit-admin :8083 ──▶ administra colas, exchanges y bindings (solo Administrador)
     ├──▶ ms-pedidos360-kafka-admin :8085 ──▶ administra tópicos, configuraciones y consumer groups (solo Administrador)
     ├──▶ ms-pedidos360-reporting :8086 ──▶ métricas en tiempo real (Operador y Administrador)
     └──▶ ms-pedidos360-audit :8087 ──▶ auditoría de eventos (solo Administrador)

RabbitMQ (clúster rabbitmq1 + rabbitmq2) ──▶ ms-pedidos360-notifications :8084 ──▶ RDS (esquema notifications)
     3 colas con DLQ: notificaciones de pedido · generación de documentos · alertas de stock bajo

Kafka (zookeeper1..3 + kafka1..3, Kafka UI :8090)
     orders  ──▶ pedidos360.pedidos.eventos   (3 particiones · 3 réplicas · retención 7 días)   ─┬─▶ grupo pedidos360-reporteria ──▶ reporting
     catalog ──▶ pedidos360.inventario.stock  (3 particiones · 3 réplicas · compactado)         ─┴─▶ grupo pedidos360-auditoria  ──▶ audit
                 *.DLT (eventos que no se pudieron procesar) ───────────────────────────────────────▶ audit (rechazados)
```

RabbitMQ y Kafka conviven sin pisarse: RabbitMQ entrega **trabajo** (cada mensaje lo procesa un consumidor y se
borra) y Kafka guarda el **historial de eventos de negocio** que varios grupos leen por separado. La guía de la
arquitectura Kafka y de la presentación está en [deploy/kafka/README.md](deploy/kafka/README.md).

Solo el puerto 8080 del BFF es alcanzable desde fuera de la EC2; los demás microservicios viven en la red
interna de Docker y la base de datos solo acepta conexiones desde el security group del backend. La consola
web de RabbitMQ (15672 y 15673) se abre únicamente a la IP de quien ejecuta el despliegue.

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
| `GET /api/rabbitmq/{queues,exchanges,bindings}` | 403 | 403 | ✔ (scope read) |
| `POST/DELETE /api/rabbitmq/...` y `POST /api/rabbitmq/messages` | 403 | 403 | ✔ (scope write) |
| `GET /api/kafka/{cluster,topics,consumer-groups}[/...]` | 403 | 403 | ✔ (scope read) |
| `POST/PATCH/DELETE /api/kafka/...` (tópicos, mensajes, offsets) | 403 | 403 | ✔ (scope write) |
| `GET /api/reports/metrics` | 403 | ✔ | ✔ |
| `GET /api/audit[/summary]` | 403 | 403 | ✔ |

El dueño de un pedido siempre sale del `sub` del token, nunca del cuerpo de la petición.

Las rutas `/api/rabbitmq/**` (`web/RabbitMqController.java`) reenvían a `ms-pedidos360-rabbit-admin`, que
valida los datos y responde con el mismo estado (201, 204, 400, 404, 409, 503).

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
| `RABBIT_ADMIN_URL` | administrador de RabbitMQ | `http://localhost:8083` |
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
- `DownstreamHttpMethodsTests` (6): el cliente HTTP hacia los microservicios envía GET, POST, PUT, PATCH y
  DELETE contra un servidor real (usa `JdkClientHttpRequestFactory`: `HttpURLConnection` no admite PATCH) e
  informa 503 si el microservicio no responde.
- `KafkaAuthorizationTests` (6): administración de Kafka solo del Administrador (401/403, scope read vs write), errores del administrador reenviados tal cual, reportería para Operador y Administrador, auditoría solo para el Administrador y filtros codificados al reenviar.
- `RabbitMqAuthorizationTests` (5): la administración de RabbitMQ es solo del Administrador (401/403), el
  scope de lectura no permite escribir, la respuesta del administrador se reenvía tal cual y los comodines
  de la clave (`#`) se codifican al reenviar.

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
| `03-backend.sh` | Compila los 8 microservicios, genera las credenciales de RabbitMQ y Kafka UI, sube a S3, EC2 t3.large con IP elástica (agranda una t3.medium existente) y docker compose (clúster RabbitMQ de 2 nodos, 3 Zookeeper + 3 brokers Kafka y Kafka UI) |
| `04-api-gateway.sh` | HTTP API, JWT Authorizer, 41 rutas con scope (13 de negocio + 12 de RabbitMQ + 13 de Kafka + 3 de reportería/auditoría), CORS (el Gateway responde el preflight OPTIONS), throttling y logs de acceso |
| `05-frontend.sh` | Build de Angular y publicación en AWS Amplify Hosting (HTTPS; CloudFront está bloqueado en el Learner Lab) |
| `06-rabbitmq-evidencia.sh` | (EP4) Ejecuta en la EC2, vía Systems Manager, `docker compose ps`, el estado del clúster, las colas, exchanges y bindings |
| `07-kafka-evidencia.sh` | (EP5/EP6) Ejecuta en la EC2 el estado de Zookeeper, los brokers, los tópicos (líder, réplicas, ISR) y los consumer groups con su lag |

### RabbitMQ en la EC2 (`deploy/docker-compose.yml`)

- **Clúster de 2 nodos**: `rabbitmq1` y `rabbitmq2` comparten la Erlang cookie y se descubren por
  configuración estática (`deploy/rabbitmq/rabbitmq.conf`); `rabbitmq2` arranca cuando `rabbitmq1` está
  sano y se une a su clúster. Los microservicios se conectan a `rabbitmq1:5672,rabbitmq2:5672`.
- **Consola**: `http://<BACKEND_IP>:15672` (nodo 1) y `:15673` (nodo 2), usuario `RABBITMQ_USERNAME` y
  contraseña `RABBITMQ_PASSWORD` de `deploy/.env`.
- **En la instancia** (EC2 Instance Connect o Session Manager):

  ```bash
  cd /opt/pedidos360
  sudo docker compose ps
  sudo docker compose exec rabbitmq1 sh -c 'rabbitmqctl --erlang-cookie "$ERLANG_COOKIE" cluster_status'
  sudo docker compose exec rabbitmq1 sh -c 'rabbitmqctl --erlang-cookie "$ERLANG_COOKIE" list_queues name messages consumers'
  ```

## Evidencia de rutas (EP2)

En `deploy/evidencia/` hay dos formas de probar las 13 rutas del API Gateway con y sin token, por rol:

- **Postman**: importar `Pedidos360.postman_collection.json`, pegar en las variables de la colección los
  access tokens de los 3 roles (frontend → Mi sesión → Copiar access token) y ejecutar la colección
  completa. Son 36 requests con pruebas que verifican 200/201/204/400/401/403/404/409.
- **Script**: `TOKEN_CLIENTE=... TOKEN_OPERADOR=... TOKEN_ADMIN=... ./probar-rutas.sh` guarda cada
  respuesta en `evidencia-<fecha>/` e incluye las pruebas de CORS.

## Evidencia de mensajería (EP3/EP4)

`TOKEN_ADMIN=... ./deploy/evidencia/probar-rabbitmq.sh` recorre la API de administración por el API Gateway:
topología del sistema, creación de exchange/cola con DLQ/binding, publicación con y sin enrutamiento,
validaciones (400/404/409), un mensaje mal formado que termina en la DLQ de documentos, un evento cuyo
correo falla 3 veces y termina en la DLQ de notificaciones, y la limpieza (204). Guarda cada respuesta en
`evidencia-rabbitmq-<fecha>/`.

Los scripts son idempotentes: si el Learner Lab se reinicia, basta volver a ejecutarlos. La EC2 descarga
la última versión desde S3 en cada arranque.

## Evidencia de streaming (EP5/EP6)

- `TOKEN_ADMIN=... [TOKEN_OPERADOR=... TOKEN_CLIENTE=...] ./deploy/evidencia/probar-kafka.sh` recorre por el API
  Gateway la seguridad, el clúster y los tópicos, el ciclo completo de un tópico de prueba, un pedido nuevo que llega
  a reportería y auditoría en segundos, los consumer groups con su lag, y un evento inválido que termina en el DLT
  y queda auditado como rechazado. Guarda cada respuesta en `evidencia-kafka-<fecha>/`.
- `./deploy/aws/07-kafka-evidencia.sh` muestra el clúster en la EC2 (Zookeeper, brokers, tópicos, grupos y lag).
- `deploy/kafka/kafka-cli.sh [--local|--nube] <comando>` ofrece las mismas operaciones con las herramientas de línea
  de comandos de Kafka.
