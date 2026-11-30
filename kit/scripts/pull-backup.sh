#!/usr/bin/env bash
# Работает на сервере копий (cron обычного пользователя). Сам забирает шифрованные
# копии с сервера хранилища: взломанное хранилище не может стереть то, что лежит
# здесь, а здесь лежит только шифротекст — закрытого ключа age нет ни на одном сервере.
# Хранение: все ежедневные копии 30 дней, первая копия каждого месяца — 365 дней.
# Оповещения: копию не удалось забрать; свежей копии нет больше 36 часов;
# вышла новая версия Vaultwarden (один раз на версию).
# Ключ сервера хранилища запоминается при первом подключении (accept-new); если он
# потом изменится, ssh откажет и придёт оповещение «не удалось забрать».
# Каталоги DEST и STATE_DIR создаются заранее и принадлежат пользователю cron.
set -uo pipefail

VAULT_HOST_IP=${VAULT_HOST_IP:?укажите VAULT_HOST_IP}
VAULT_NAME=${VAULT_NAME:-vault.example.ru}
DEST=/srv/backups/vault
STATE_DIR=/opt/vault-backup
KEY=$HOME/.ssh/vaultbak_pull_ed25519
# Файл с TG_BOT_TOKEN=... и TG_CHAT_ID=..., права 600.
# Другой канал оповещений — перепишите notify().
NOTIFY_ENV=${NOTIFY_ENV:-$STATE_DIR/notify.env}

notify() {
  local token chat
  token=$(sed -n 's/^TG_BOT_TOKEN=//p' "$NOTIFY_ENV" 2>/dev/null | tr -d "'\"")
  chat=$(sed -n 's/^TG_CHAT_ID=//p' "$NOTIFY_ENV" 2>/dev/null | tr -d "'\"")
  echo "$1" >&2
  [ -n "$token" ] && [ -n "$chat" ] || return 0
  curl -s -m 15 -o /dev/null "https://api.telegram.org/bot$token/sendMessage" \
    --data-urlencode "chat_id=$chat" --data-urlencode "text=$1" || true
}

mkdir -p "$DEST" "$STATE_DIR"
if ! rsync -a --exclude '*.part' \
    -e "ssh -i $KEY -o ConnectTimeout=10 -o ServerAliveInterval=5 -o BatchMode=yes -o StrictHostKeyChecking=accept-new" \
    "vaultbak@$VAULT_HOST_IP:./" "$DEST/"; then
  notify "$VAULT_NAME: не удалось забрать резервную копию с сервера хранилища"
fi

now=$(date -u +%s)
for f in "$DEST"/vault-*.tar.gz.age; do
  [ -e "$f" ] || continue
  age_days=$(( (now - $(stat -c %Y "$f")) / 86400 ))
  name=$(basename "$f")          # vault-YYYYMMDDTHHMMSSZ.tar.gz.age
  day=${name:12:2}
  if [ "$age_days" -gt 365 ] || { [ "$age_days" -gt 30 ] && [ "$day" != "01" ]; }; then
    rm -f "$f"
  fi
done

newest=$(ls -1t "$DEST"/vault-*.tar.gz.age 2>/dev/null | head -1 || true)
if [ -z "$newest" ] || [ $(( now - $(stat -c %Y "$newest") )) -gt $(( 36 * 3600 )) ]; then
  notify "$VAULT_NAME: свежей резервной копии нет больше 36 часов (последняя: ${newest:-нет})"
  exit 1
fi
echo "pull ok: $newest"

# Проверка обновлений: номер работающей версии приезжает вместе с копиями (version.txt).
current=$(cat "$DEST/version.txt" 2>/dev/null || true)
latest=$(curl -fsS -m 20 https://api.github.com/repos/dani-garcia/vaultwarden/releases/latest \
  | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
if [ -n "$latest" ] && [ -n "$current" ] && [ "$latest" != "$current" ] \
    && [ "$latest" != "$(cat "$STATE_DIR/notified-version" 2>/dev/null)" ]; then
  notify "$VAULT_NAME: вышел Vaultwarden $latest (у нас $current) — обновить в течение пары дней"
  echo "$latest" > "$STATE_DIR/notified-version"
fi
