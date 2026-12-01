# Kafka en Pedidos360 (EP5/EP6)

Guía de la arquitectura de streaming y de su presentación. El código está en `ms-pedidos360-orders` y
`ms-pedidos360-catalog` (productores), `ms-pedidos360-reporting` y `ms-pedidos360-audit` (consumidores),
`ms-pedidos360-kafka-admin` (administración) y este repositorio (BFF, docker compose, scripts).

## 1. Arquitectura (docker compose)

```
              ┌──────────── ensamble Zookeeper (quórum 2 de 3) ────────────┐
              │ zookeeper1          zookeeper2          zookeeper3          │   metadata: brokers vivos,
              └──────────────┬────────────────────────────┬───────────────┘   controlador, config. de tópicos
                             │                            │
     kafka1 (id 1)     kafka2 (id 2)      kafka3 (id 3)       Kafka UI :8090
     líder p0 / réplica   líder p1 / réplica   líder p2 / réplica
```

| Componente | Rol | Tolerancia a fallos |
|---|---|---|
| 3 nodos Zookeeper | Guardan la metadata y eligen al **controlador** (el broker que asigna líderes). Deciden por mayoría. | Con 3 nodos el quórum es 2: si cae 1, el ensamble sigue. Con 2 nodos, la caída de 1 lo detendría. |
| 3 brokers | Guardan las particiones. Cada partición tiene 1 líder (recibe lecturas y escrituras) y 2 seguidores que copian. | Si cae un broker, el controlador promueve a líder a un seguidor en sincronía (ISR). |
| Kafka UI | Consola web: brokers, tópicos, particiones, mensajes y consumer groups. | — |

Configuración del clúster (en `docker-compose.yml` y `local/docker-compose.kafka.yml`):
`default.replication.factor=3`, `min.insync.replicas=2`, `offsets.topic.replication.factor=3` (los offsets de
los grupos también están replicados), `auto.create.topics.enable=false` (un tópico se crea explícitamente, con su
configuración) y `unclean.leader.election.enable=false` (nunca es líder una réplica atrasada, porque perdería
datos).

## 2. Tópicos: 3 particiones y 3 réplicas

| | `pedidos360.pedidos.eventos` | `pedidos360.inventario.stock` |
|---|---|---|
| Productor | orders | catalog |
| Key | `orderId` | `productId` |
| Eventos | `PEDIDO_CREADO`, `PEDIDO_ESTADO_CAMBIADO`, `PEDIDO_ELIMINADO` | `VENTA`, `REPOSICION`, `AJUSTE_MANUAL`, `PRODUCTO_CREADO/ACTUALIZADO`, `SINCRONIZACION`, tombstone al eliminar |
| `cleanup.policy` | `delete`, `retention.ms` = 7 días | `compact` (se conserva el último evento de cada producto) |
| Por qué | Son **hechos**: interesa la secuencia completa. La retención da margen para reprocesar una semana. | Es **estado**: interesa el stock actual de cada producto. El tópico es la foto del inventario, y un consumidor nuevo la reconstruye leyendo desde el inicio. |
| Consumidores | reporteria y auditoria | reporteria y auditoria |

- **3 particiones**: hasta 3 consumidores de un mismo grupo procesan en paralelo (1 partición cada uno). La key
  garantiza el orden por pedido y por producto, y las 3 particiones reparten la carga entre los 3 brokers (cada
  uno es líder de una).
- **3 réplicas** + `min.insync.replicas=2` + `acks=all`: una escritura se confirma cuando está en 2 brokers. Si cae
  uno, se sigue escribiendo y leyendo sin perder datos. Si caen dos, Kafka rechaza la escritura antes que arriesgar
  datos (consistencia sobre disponibilidad).
- **DLT** (`<tópico>.DLT`, 3 particiones, 14 días): eventos que un consumidor no pudo procesar.

## 3. Flujo de eventos

```
Angular ─▶ API Gateway ─▶ BFF ─▶ orders ──(commit)──▶ OrderChangedEvent ─┬─▶ RabbitMQ (notificar, documentos)  [sin cambios]
                                                                        └─▶ Kafka pedidos360.pedidos.eventos
                               catalog ─(commit)─▶ StockChangedEvent ───────▶ Kafka pedidos360.inventario.stock
                                                                                    │
                     ┌──────────────── grupo pedidos360-reporteria ────────────────┤──────── grupo pedidos360-auditoria ────────┐
                     ▼                                                                                                           ▼
       reporting: proyecciones + métricas ──▶ GET /api/reports/metrics                audit: quién hizo qué ──▶ GET /api/audit
                     ▲                                                                                                           ▲
       Angular "Tiempo real" (cada 3 s)                                                                  Angular "Auditoría"
```

**Por qué Kafka y no solo RabbitMQ.** RabbitMQ entrega trabajo: cada mensaje lo consume una cola y desaparece.
Para reportería y auditoría se necesita lo contrario:

1. Varios consumidores independientes leen **todos** los eventos (dos grupos, cada uno con sus offsets).
2. El historial se puede **releer**: un servicio nuevo o corregido reprocesa desde el inicio (reset de offsets).
3. El orden se mantiene por entidad (key → partición).
4. El rendimiento escala con particiones.

RabbitMQ sigue a cargo de notificaciones y documentos: no se tocó.

## 4. Diseño de los eventos

Cada evento trae lo necesario para su caso de uso, sin consultar otro servicio:

| Campo | Para qué |
|---|---|
| `eventId` (UUID) | Idempotencia: Kafka entrega "al menos una vez" y los consumidores ignoran un `eventId` repetido. |
| `eventType` | Qué pasó; los consumidores deciden qué hacer. Los tipos desconocidos se ignoran (compatibilidad hacia adelante). |
| `schemaVersion` | Evolución del contrato: agregar campos es compatible; un cambio incompatible sube la versión. |
| `orderId` / `productId` (también es la key) | Entidad afectada; define la partición y el orden. |
| `previousStatus` → `status`, `previousStock` → `stock`, `delta` | El cambio completo: auditoría lo explica y reportería no necesita el estado anterior. |
| `total`, `units`, `items[]` | Métricas de ventas y ranking de productos. |
| `lowStock`, `lowStockThreshold` | Alertas de stock bajo en tiempo real. |
| `actor` | Auditoría (quién). Viene del JWT validado por el BFF. |
| `occurredAt` (ISO-8601, UTC) | Orden temporal y latencia de punta a punta. |
| `source` | Microservicio de origen. |
| *(omitido)* `customerEmail` | Minimización de datos: ningún consumidor lo necesita. |

Headers `pedidos360-event-id/-event-type/-actor/-source/-schema-version`: permiten filtrar sin deserializar y, en
un tombstone (valor `null`), son la única fuente de información.

## 5. Manejo de errores

| Situación | Qué pasa |
|---|---|
| JSON inválido | `ErrorHandlingDeserializer` lo convierte en `DeserializationException` y va al **DLT sin reintentar**. El consumidor sigue con el siguiente. |
| Evento que no cumple el contrato | Bean Validation lo rechaza con `InvalidEventException` y va al **DLT sin reintentar**. |
| Error transitorio (base de datos caída) | **Reintentos** 1 s → 2 s → 4 s y luego DLT. |
| Evento repetido | Se ignora (`eventId` ya procesado). |
| Evento atrasado | No retrocede el estado (`occurredAt` menor que el último aplicado). |
| Kafka caído al publicar | El pedido o stock se guarda igual; el productor lo registra (`max.block.ms=5s`). |

El DLT guarda el evento original con headers que explican la falla (tópico, partición y offset de origen, grupo
y excepción). Auditoría lo registra como **RECHAZADO**.

## 6. Guion de demo (EP6, 5 a 10 minutos)

Antes: `./deploy/aws/deploy-all.sh` (o `03-backend.sh` + `04-api-gateway.sh`) y abrir:
- frontend (Amplify) con el Administrador en una pestaña y el Operador en otra;
- Kafka UI `http://<BACKEND_IP>:8090` (usuario y contraseña en `deploy/.env`);
- terminal en la EC2 (EC2 Instance Connect → `cd /opt/pedidos360`).

| # | Mostrar | Dónde | Pauta |
|---|---|---|---|
| 1 | `docker compose ps`: 3 zookeeper, 3 kafka, kafka-ui, microservicios (healthy) | EC2 | Arquitectura (10 %) |
| 2 | `./kafka-cli.sh --nube brokers` y el rol de cada Zookeeper (`07-kafka-evidencia.sh`) | EC2 / local | Arquitectura |
| 3 | Kafka UI → Brokers (3, controlador) → Topics → `pedidos360.pedidos.eventos`: 3 particiones, réplicas e ISR, un líder distinto por partición | Kafka UI | Tópicos (10 %), Kafka UI (5 %) |
| 4 | Settings del tópico: `retention.ms`, `cleanup.policy=delete` vs `compact` en inventario | Kafka UI | Administración (15 %) |
| 5 | Pestaña Tiempo real. En otra pestaña crear un pedido y aceptarlo: los números cambian solos y aparece el evento con partición y offset | Frontend | Reacción en tiempo real (12 %), flujo (12 %) |
| 6 | Kafka UI → Messages del tópico: el JSON del evento, la key y los headers. Explicar cada campo | Kafka UI | Diseño de eventos (6 %) |
| 7 | Kafka UI → Consumers: `pedidos360-reporteria` y `pedidos360-auditoria`, 3 miembros por tópico, offsets, **lag 0**. Explicar que dos grupos = cada uno recibe todo; un grupo = se reparten las particiones | Kafka UI / `kafka-cli.sh grupos` | Métricas (15 %) |
| 8 | Lag: `docker compose stop audit`, crear 2-3 pedidos → el lag de auditoría sube (reportería sigue en 0). `docker compose start audit` → el lag vuelve a 0 y auditoría registra lo pendiente | EC2 + Kafka UI | Métricas, anticipar problemas |
| 9 | Tolerancia a fallos: `docker compose stop kafka2` → las particiones quedan sub-replicadas (ISR de 2), se crea un pedido y todo funciona → `start kafka2` → ISR vuelve a 3 | EC2 + Kafka UI | Arquitectura |
| 10 | Error: publicar un evento inválido (Kafka UI → Produce Message, o `probar-kafka.sh`) → va al DLT → Auditoría muestra "Evento rechazado" con el motivo | Kafka UI + frontend | Manejo de errores |
| 11 | API de kafka-admin por el API Gateway: crear tópico, cambiar configuración, ver grupos (`probar-kafka.sh`) | Terminal | Administración |
| 12 | Cierre: casos de uso → configuración (tabla de la sección 2) | — | Casos de uso (15 %) |

**Lag (qué significa).** Lag = fin del log − offset confirmado del grupo: eventos publicados que el grupo todavía
no procesa.
- Lag que **sube y baja** es normal (ráfagas).
- Lag que **crece sostenido** indica un consumidor caído o lento: se agregan instancias (hasta 3, una por
  partición), se revisan errores o se aumentan las particiones.
- Una distribución **desigual** entre particiones indica una key "caliente".
- Lag en el **DLT** indica eventos rechazados que alguien debe revisar.

## 7. Operación local

```bash
cd deploy/local && docker compose -f docker-compose.kafka.yml up -d     # 3 ZK + 3 brokers + Kafka UI (localhost:8090)
# microservicios con ./mvnw spring-boot:run (kafka-admin primero: crea los tópicos)
../kafka/kafka-cli.sh topicos | grupos | sub-replicadas | mensajes <tópico> | crear-topicos
```
