#!/bin/bash
# User data de la EC2 (Amazon Linux 2023). Instala Docker y deja un script que se ejecuta
# en CADA arranque: descarga la última versión desde S3 y levanta los contenedores.
# Así, al reiniciar el Learner Lab o la instancia, el backend vuelve solo y actualizado.
set -euxo pipefail

dnf install -y docker
systemctl enable --now docker
usermod -aG docker ec2-user

mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/latest/download/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

cat > /usr/local/bin/pedidos360-deploy <<'SCRIPT'
#!/bin/bash
set -euxo pipefail
mkdir -p /opt/pedidos360
aws s3 sync "s3://__ARTIFACTS_BUCKET__/backend/" /opt/pedidos360/ --delete --exact-timestamps
cd /opt/pedidos360
docker compose pull --quiet || true
docker compose up -d --force-recreate --remove-orphans
SCRIPT
chmod +x /usr/local/bin/pedidos360-deploy

# cloud-init ejecuta todo lo que esté en per-boot en cada inicio de la instancia.
cat > /var/lib/cloud/scripts/per-boot/pedidos360.sh <<'BOOT'
#!/bin/bash
/usr/local/bin/pedidos360-deploy >> /var/log/pedidos360-deploy.log 2>&1
BOOT
chmod +x /var/lib/cloud/scripts/per-boot/pedidos360.sh

/usr/local/bin/pedidos360-deploy >> /var/log/pedidos360-deploy.log 2>&1
