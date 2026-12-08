# Pedidos360 en localhost (demo de la EFT sin AWS)

Levanta el sistema completo en Docker, con un equivalente local para cada servicio cloud:

| En AWS | En local | URL |
|---|---|---|
| Amazon Cognito (IDaaS) | Keycloak 26, realm `pedidos360` | http://localhost:8180/admin (admin / admin) |
| API Gateway HTTP API + JWT authorizer | Kong 3.9 (plugin `jwt` + `cors`) | API: http://localhost:8000 · Kong Manager: http://localhost:8002 |
| Amplify (frontend) | nginx con el build `local` de Angular | http://localhost:4200 |
| RDS PostgreSQL | PostgreSQL 17 (un esquema por microservicio) | red interna |
| EC2 + docker compose | `docker-compose.completo.yml` | BFF directo: http://localhost:8080 |
| — | Clúster RabbitMQ de 2 nodos | http://localhost:15672 y :15673 (guest / guest) |
| — | Kafka: 3 Zookeeper + 3 brokers, Kafka UI | http://localhost:8090 |

## Uso (Git Bash, con Docker Desktop abierto)

```bash
cd ms-pedidos360-bff/deploy/local
./levantar.sh                 # compila los 8 jars y el frontend, y levanta los 21 contenedores (~5-10 min la 1.ª vez)
SKIP_BUILD=1 ./levantar.sh    # levanta sin recompilar
./probar-jwt.sh               # 401 sin token / token alterado, 200 válido, 403 por rol, BFF directo
./levantar.sh --bajar         # detiene todo (los datos de PostgreSQL se conservan en un volumen)
```

Las otras pruebas de evidencia también funcionan contra Kong:

```bash
API_URL=http://localhost:8000 ORIGIN=http://localhost:4200 TOKEN_CLIENTE=... TOKEN_OPERADOR=... TOKEN_ADMIN=... ../evidencia/probar-rutas.sh
API_URL=http://localhost:8000 TOKEN_ADMIN=... ../evidencia/probar-rabbitmq.sh    # incluye mensajes que terminan en DLQ
```

Los tokens se copian en el frontend, en **Mi sesión → Copiar access token**.

## Cuentas de prueba (solo para esta demo)

Están en `keycloak/realm-pedidos360.template.json`. La contraseña es `DEMO_PASSWORD` de `levantar.sh`.

| Usuario | Grupo (rol) |
|---|---|
| emanuel@pedidos360.local | CLIENTE |
| pedro@pedidos360.local | OPERADOR |
| anuel@pedidos360.local | ADMINISTRADOR |

Las cuentas nuevas creadas con **Crear una cuenta** quedan en el grupo CLIENTE (`defaultGroups` del realm).

## Cómo se mantiene el mismo contrato que en la nube

- **Tokens.** Los mappers del app client `pedidos360-spa` hacen que el access token de Keycloak tenga los mismos
  claims que el de Cognito: `cognito:groups` (grupos), `scope` (`pedidos360/pedidos.read` / `.write`), `client_id`
  y `token_use=access`. El BFF y el frontend no cambian la lógica de roles ni de scopes.
- **Login.** Authorization Code + PKCE (S256), cliente público sin secreto. El cierre de sesión usa el
  `end_session_endpoint` estándar de OIDC.
- **API Manager.** Kong valida la firma RS256 con la llave pública del realm, el issuer (`iss`) y el vencimiento
  (`exp`) **antes** de enrutar al BFF. Hay una ruta por recurso (`/api/orders`, `/api/catalog`, `/api/reports`,
  `/api/audit`, `/api/rabbitmq`, `/api/kafka`, `/api/me`, `/api/dashboard`). El CORS solo admite
  `http://localhost:4200`.
- **BFF.** Vuelve a validar el JWT (defensa en profundidad). `ISSUER_URI` es el issuer público
  (`http://localhost:8180/realms/pedidos360`) y `JWK_SET_URI` lee las llaves por la red interna de Docker.
- **Llave del IDaaS.** `levantar.sh` genera una sola vez el par RSA en `generado/` (fuera de git). Keycloak firma
  con la privada y Kong verifica con la pública.
