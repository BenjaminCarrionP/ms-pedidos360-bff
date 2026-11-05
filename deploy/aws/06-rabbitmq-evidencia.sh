#!/usr/bin/env bash
# Evidencia de RabbitMQ en la nube (EP4): ejecuta en la EC2, vía AWS Systems Manager, los comandos que
# muestran docker compose con los servicios arriba, el clúster de 2 nodos, las colas con sus DLQ y los
# exchanges direct/topic. No requiere abrir SSH.
#
# Si el Learner Lab no permite Systems Manager, conéctate con "EC2 > Instancias > pedidos360-backend >
# Conectar > EC2 Instance Connect" y ejecuta los mismos comandos (están en COMMANDS, más abajo).
source "$(dirname "$0")/common.sh"

INSTANCE_ID="$(env_get INSTANCE_ID)"
[ -n "$INSTANCE_ID" ] || { echo "Falta INSTANCE_ID: ejecuta primero 03-backend.sh"; exit 1; }

CTL='rabbitmqctl --erlang-cookie "$ERLANG_COOKIE"'
COMMANDS=(
  "cd /opt/pedidos360"
  "echo '=== docker compose ps' && docker compose ps --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}'"
  "echo '=== Clúster RabbitMQ' && docker compose exec -T rabbitmq1 sh -c '$CTL cluster_status'"
  "echo '=== Colas (mensajes, consumidores, DLX)' && docker compose exec -T rabbitmq1 sh -c '$CTL list_queues name messages consumers arguments'"
  "echo '=== Exchanges' && docker compose exec -T rabbitmq1 sh -c '$CTL list_exchanges name type' | grep -v amq"
  "echo '=== Bindings' && docker compose exec -T rabbitmq1 sh -c '$CTL list_bindings source_name routing_key destination_name' | grep pedidos360"
  "echo '=== Últimos registros de la mensajería' && docker compose logs --tail 200 notifications orders catalog | grep -E 'PUBLICADO|REINTENTO|DLQ|CORREO|DOCUMENTO|ALERTA' | tail -25"
)

PARAMS="$(mktemp)"
python -c 'import json,sys; print(json.dumps({"commands": sys.argv[1:]}))' "${COMMANDS[@]}" > "$PARAMS"

log "Enviando comandos a $INSTANCE_ID (AWS Systems Manager)"
COMMAND_ID="$(aws ssm send-command --instance-ids "$INSTANCE_ID" --document-name AWS-RunShellScript \
  --comment "Evidencia RabbitMQ Pedidos360" --parameters "file://$(wp "$PARAMS")" \
  --query Command.CommandId --output text)"
rm -f "$PARAMS"

for _ in $(seq 1 30); do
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
