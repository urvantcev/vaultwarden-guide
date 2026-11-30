#!/usr/bin/env bash
# Разовая подготовка чистого сервера Ubuntu 24.04 под хранилище. Запускать от root.
# Использование: bootstrap-host.sh '<открытый ключ, которым сервер копий забирает бэкапы>'
set -euo pipefail
PULL_PUBKEY=${1:?передайте открытый ключ сервера копий}

# Скрипт выключает вход по паролю. Без своего ключа на сервере вы останетесь снаружи.
if [ ! -s /root/.ssh/authorized_keys ]; then
  echo "сначала добавьте свой ключ в /root/.ssh/authorized_keys"
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get install -y docker.io docker-compose-v2 sqlite3 age rsync ufw fail2ban unattended-upgrades

# sshd: только ключи. У части хостеров в sshd_config.d уже лежат файлы
# с «PasswordAuthentication yes», а OpenSSH берёт первое встреченное значение,
# поэтому наш файл назван так, чтобы читаться раньше остальных.
cat >/etc/ssh/sshd_config.d/00-hardening.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
X11Forwarding no
EOF
sshd -t
systemctl reload ssh

# Наружу открыты только ssh и веб. Порты, которые публикует Docker, файрвол ufw
# не закрывает, поэтому панель администратора в compose.yaml привязана к 127.0.0.1.
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

systemctl enable --now fail2ban unattended-upgrades docker

# Пользователь, которым сервер копий забирает бэкапы: только чтение одного каталога.
id vaultbak >/dev/null 2>&1 || useradd --system --create-home --shell /bin/sh vaultbak
install -d -o root -g vaultbak -m 750 /var/backups/vault
install -d -o vaultbak -g vaultbak -m 700 /home/vaultbak/.ssh
echo "command=\"/usr/bin/rrsync -ro /var/backups/vault\",restrict $PULL_PUBKEY" \
  >/home/vaultbak/.ssh/authorized_keys
chown vaultbak:vaultbak /home/vaultbak/.ssh/authorized_keys
chmod 600 /home/vaultbak/.ssh/authorized_keys

# Ночная копия в 02:30 по Москве (таймер считает в UTC).
cat >/etc/systemd/system/vault-backup.service <<'EOF'
[Unit]
Description=Encrypted Vaultwarden backup

[Service]
Type=oneshot
ExecStart=/opt/vault/scripts/backup.sh
EOF
cat >/etc/systemd/system/vault-backup.timer <<'EOF'
[Unit]
Description=Nightly Vaultwarden backup

[Timer]
OnCalendar=*-*-* 23:30:00 UTC
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now vault-backup.timer
echo "bootstrap done"
