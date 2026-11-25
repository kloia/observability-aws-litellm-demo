#!/bin/bash
# First-boot setup: Docker, Compose v2, AWS CLI, and the deploy directory.
set -e

export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y docker.io docker-compose-v2 jq curl unzip

snap install aws-cli --classic

systemctl enable --now docker
usermod -aG docker ubuntu

mkdir -p /opt/llm-demo
chown ubuntu:ubuntu /opt/llm-demo

echo "bootstrap done $(date -u +%Y-%m-%dT%H:%M:%SZ)" > /var/log/llm-demo-bootstrap.done
