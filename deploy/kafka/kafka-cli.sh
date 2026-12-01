#!/usr/bin/env bash
# Administración y supervisión de Kafka por línea de comandos (las herramientas oficiales de Kafka, ejecutadas
# dentro del contenedor kafka1). Es la alternativa replicable a Kafka UI y al microservicio kafka-admin.
#
# Uso:
#   ./kafka-cli.sh [--local | --nube] <comando> [argumentos]
#
#   --local   (por defecto) clúster de deploy/local/docker-compose.kafka.yml, en tu PC
#   --nube    clúster de la EC2 (ejecutar dentro de /opt/pedidos360, p. ej. con EC2 Instance Connect)
#
# Comandos:
#   brokers                     brokers vivos y versión de API (comprueba que los 3 responden)
#   topicos                     describe los tópicos de Pedidos360: particiones, líder, réplicas e ISR
#   config <tópico>             configuración del tópico (retention, cleanup.policy, min.insync.replicas...)
#   grupos                      consumer groups con offset, fin del log y LAG por partición, y su consumidor
#   miembros <grupo>            consumidores del grupo y particiones asignadas
#   mensajes <tópico> [n]       lee los primeros n mensajes (por defecto 5) con key, partición y offset
#   crear-topicos               crea los tópicos del sistema si no existen (mismo diseño que kafka-admin)
#   sub-replicadas              particiones con menos réplicas en sincronía que las asignadas (algún broker caído)
#   reprocesar <grupo> <tópico> mueve los offsets del grupo al inicio (el grupo debe estar detenido)
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
MODE="local"
case "${1:-}" in
  --local) MODE="local"; shift ;;
  --nube) MODE="nube"; shift ;;
esac

if [ "$MODE" = "local" ]; then
  COMPOSE=(docker compose -f "$DIR/../local/docker-compose.kafka.yml")
  BOOTSTRAP="kafka1:29092,kafka2:29092,kafka3:29092"
else
  COMPOSE=(docker compose)
  BOOTSTRAP="kafka1:9092,kafka2:9092,kafka3:9092"
fi

# Sin TTY (-T) para poder usarlo en scripts y vía AWS Systems Manager.
k() { "${COMPOSE[@]}" exec -T kafka1 "$@"; }

TOPICS="pedidos360.pedidos.eventos,pedidos360.inventario.stock,pedidos360.pedidos.eventos.DLT,pedidos360.inventario.stock.DLT"

cmd="${1:-}"
shift || true
case "$cmd" in
  brokers)
    k kafka-broker-api-versions --bootstrap-server "$BOOTSTRAP" | grep -E '^[a-z0-9]+:[0-9]+ \(id' ;;
  topicos)
    for t in ${TOPICS//,/ }; do
      k kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --topic "$t"
      echo
    done ;;
  config)
    k kafka-configs --bootstrap-server "$BOOTSTRAP" --entity-type topics --entity-name "${1:?Falta el tópico}" --describe ;;
  grupos)
    k kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --all-groups ;;
  miembros)
    k kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --describe --group "${1:?Falta el grupo}" --members --verbose ;;
  mensajes)
    k kafka-console-consumer --bootstrap-server "$BOOTSTRAP" --topic "${1:?Falta el tópico}" --from-beginning \
      --max-messages "${2:-5}" --timeout-ms 10000 \
      --property print.key=true --property print.partition=true --property print.offset=true \
      --property print.headers=true || true ;;
  crear-topicos)
    create() {
      k kafka-topics --bootstrap-server "$BOOTSTRAP" --create --if-not-exists --topic "$1" \
        --partitions 3 --replication-factor 3 "${@:2}"
    }
    create pedidos360.pedidos.eventos --config cleanup.policy=delete --config retention.ms=604800000 \
      --config min.insync.replicas=2 --config compression.type=producer --config segment.ms=86400000
    create pedidos360.inventario.stock --config cleanup.policy=compact --config min.compaction.lag.ms=3600000 \
      --config delete.retention.ms=86400000 --config segment.ms=3600000 --config min.cleanable.dirty.ratio=0.1 \
      --config min.insync.replicas=2 --config compression.type=producer
    create pedidos360.pedidos.eventos.DLT --config cleanup.policy=delete --config retention.ms=1209600000 \
      --config min.insync.replicas=2
    create pedidos360.inventario.stock.DLT --config cleanup.policy=delete --config retention.ms=1209600000 \
      --config min.insync.replicas=2 ;;
  sub-replicadas)
    k kafka-topics --bootstrap-server "$BOOTSTRAP" --describe --under-replicated-partitions ;;
  reprocesar)
    k kafka-consumer-groups --bootstrap-server "$BOOTSTRAP" --group "${1:?Falta el grupo}" \
      --topic "${2:?Falta el tópico}" --reset-offsets --to-earliest --execute ;;
  *)
    sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
    exit 1 ;;
esac
