#!/usr/bin/env bash
# Ночная шифрованная копия Vaultwarden. Работает на сервере хранилища от root
# (таймер systemd). Результат: /var/backups/vault/vault-<UTC>.tar.gz.age,
# читать его может пользователь vaultbak.
set -euo pipefail
umask 077

APP_DIR=/opt/vault
OUT_DIR=/var/backups/vault
RECIPIENT_FILE=$APP_DIR/backup/age-recipient.txt
KEEP_DAYS=7

ts=$(date -u +%Y%m%dT%H%M%SZ)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Согласованный снимок SQLite, сервер при этом продолжает работать.
sqlite3 "$APP_DIR/data/db.sqlite3" ".backup '$work/db.sqlite3'"
[ "$(sqlite3 "$work/db.sqlite3" 'PRAGMA integrity_check;')" = "ok" ]

# Ключи подписи сессий, вложения, файлы Send, настройки из панели администратора, .env.
cp -a "$APP_DIR"/data/rsa_key* "$work/"
for d in attachments sends; do
  if [ -d "$APP_DIR/data/$d" ]; then cp -a "$APP_DIR/data/$d" "$work/"; fi
done
if [ -f "$APP_DIR/data/config.json" ]; then cp -a "$APP_DIR/data/config.json" "$work/"; fi
cp -a "$APP_DIR/.env" "$work/env"

# Шифруем открытым ключом age. Закрытого ключа на этом сервере нет:
# расшифровать копию здесь нельзя, даже с правами root.
out="$OUT_DIR/vault-$ts.tar.gz.age"
tar -C "$work" -czf - . | age -R "$RECIPIENT_FILE" -o "$out.part"
mv "$out.part" "$out"
chgrp vaultbak "$out"
chmod 640 "$out"

find "$OUT_DIR" -name 'vault-*.tar.gz.age' -mtime +"$KEEP_DAYS" -delete

# Номер работающей версии — для проверки обновлений на сервере копий.
sed -n 's#.*vaultwarden/server:\([0-9.]*\).*#\1#p' "$APP_DIR/compose.yaml" | head -1 > "$OUT_DIR/version.txt"
chgrp vaultbak "$OUT_DIR/version.txt"
chmod 640 "$OUT_DIR/version.txt"
echo "backup ok: $out ($(stat -c %s "$out") bytes)"
