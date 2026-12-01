#!/usr/bin/env bash
# Evidencia de Kafka en la nube (EP5/EP6): ejecuta en la EC2, vía AWS Systems Manager, docker compose con los
# servicios arriba, los 3 brokers, los tópicos (particiones, líder, réplicas, ISR, configuración) y los
# consumer groups con su lag. No requiere abrir SSH.
#
# Si el Learner Lab no permite Systems Manager: "EC2 > Instancias > pedidos360-backend > Conectar > EC2 Instance
# Connect", y en /opt/pedidos360 ejecutar los mismos comandos (o deploy/kafka/kafka-cli.sh --nube <comando>).
source "$(dirname "$0")/common.sh"

INSTANCE_ID="$(env_get INSTANCE_ID)"
[ -n "$INSTANCE_ID" ] || { echo "Falta INSTANCE_ID: ejecuta primero 03-backend.sh"; exit 1; }

K='docker compose exec -T kafka1'
B='--bootstrap-server kafka1:9092,kafka2:9092,kafka3:9092'
COMMANDS=(
  "cd /opt/pedidos360"
  "echo '=== docker compose ps' && docker compose ps --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}'"
  "echo '=== Zookeeper (rol de cada nodo en el ensamble)' && for z in zookeeper1 zookeeper2 zookeeper3; do printf \"\$z: \"; docker compose exec -T \$z bash -c 'exec 3<>/dev/tcp/localhost/2181; echo srvr >&3; cat <&3' | grep Mode; done"
  "echo '=== Brokers' && $K kafka-broker-api-versions $B | grep -E '^kafka[0-9]'"
  "echo '=== Tópicos' && for t in pedidos360.pedidos.eventos pedidos360.inventario.stock pedidos360.pedidos.eventos.DLT pedidos360.inventario.stock.DLT; do $K kafka-topics $B --describe --topic \$t; done"
  "echo '=== Particiones sub-replicadas (vacío = todas las réplicas en sincronía)' && $K kafka-topics $B --describe --under-replicated-partitions"
  "echo '=== Consumer groups (offset, fin del log, lag y consumidor por partición)' && $K kafka-consumer-groups $B --describe --all-groups"
  "echo '=== Últimos registros del streaming' && docker compose logs --tail 300 orders catalog reporting audit | grep -E 'KAFKA|REPORTERIA|AUDITORIA|DLT|FALLO' | tail -25"
)

PARAMS="$(mktemp)"
python -c 'import json,sys; print(json.dumps({"commands": sys.argv[1:]}))' "${COMMANDS[@]}" > "$PARAMS"

log "Enviando comandos a $INSTANCE_ID (AWS Systems Manager)"
COMMAND_ID="$(aws ssm send-command --instance-ids "$INSTANCE_ID" --document-name AWS-RunShellScript \
  --comment "Evidencia Kafka Pedidos360" --parameters "file://$(wp "$PARAMS")" \
  --query Command.CommandId --output text)"
rm -f "$PARAMS"

for _ in $(seq 1 45); do
  STATUS="$(aws ssm get-command-invocation --command-id "$COMMAND_ID" --instance-id "$INSTANCE_ID" \
    --query Status --output text 2>/dev/null || echo Pending)"
  case "$STATUS" in
    Success|Failed|Cancelled|TimedOut) break ;;
  esac
  sleep 2
done

aws ssm get-command-invocation --command-id "$COMMAND_ID" --instance-id "$INSTANCE_ID" \
  --query StandardOutputContent --output text
echo "Estado: $STATUS"
echo
echo "Kafka UI: http://$(env_get BACKEND_IP):8090  (usuario $(env_get KAFKA_UI_USERNAME), contraseña KAFKA_UI_PASSWORD de deploy/.env)"
