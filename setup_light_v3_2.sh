#!/usr/bin/env bash
# setup_light_v3_2.sh — базовая настройка чистого Ubuntu VPS.
# Поддержка: Ubuntu 22.04 / 24.04 / 26.04 LTS.
# Режим existing оставлен для осторожной базовой настройки существующего сервера.
set -Eeuo pipefail
IFS=$'\n\t'
umask 027

SCRIPT_VERSION='3.2.0'
LOG_FILE='/var/log/vps-setup.log'
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="/var/backups/vps-setup-${STAMP}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

mkdir -p /var/log
exec > >(tee -a "$LOG_FILE") 2>&1

log()  { printf '%b[%s] %s%b\n' "$CYAN" "$(date '+%F %T')" "$*" "$NC"; }
ok()   { printf '%b[OK] %s%b\n' "$GREEN" "$*" "$NC"; }
warn() { printf '%b[ВНИМАНИЕ] %s%b\n' "$YELLOW" "$*" "$NC"; }
die()  { printf '%b[ОШИБКА] %s%b\n' "$RED" "$*" "$NC" >&2; exit 1; }
on_error() { local rc=$? line=${1:-?}; printf '[ОШИБКА] Строка %s, код %s. Журнал: %s\n' "$line" "$rc" "$LOG_FILE" >&2; exit "$rc"; }
trap 'on_error $LINENO' ERR

ask_yes_no() {
  local prompt="$1" default="${2:-N}" answer
  while true; do
    if [[ "$default" == Y ]]; then read -r -p "$prompt [Y/n]: " answer || true; answer=${answer:-Y}
    else read -r -p "$prompt [y/N]: " answer || true; answer=${answer:-N}; fi
    case "$answer" in Y|y|YES|yes|Д|д|ДА|да) return 0;; N|n|NO|no|Н|н|НЕТ|нет) return 1;; *) printf 'Введите y или n.\n';; esac
  done
}

[[ $EUID -eq 0 ]] || die 'Запустите от root: sudo bash setup_light_v3_2.sh'
[[ -t 0 ]] || die 'Нужен интерактивный терминал.'
[[ -r /etc/os-release ]] || die 'Не найден /etc/os-release'
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == ubuntu ]] || die "Поддерживается Ubuntu; обнаружено: ${PRETTY_NAME:-unknown}"
case "${VERSION_ID:-}" in 22.04|24.04|26.04) ;; *) die "Поддерживаются Ubuntu 22.04/24.04/26.04; обнаружено ${VERSION_ID:-unknown}";; esac

install -d -m 0750 "$BACKUP_DIR"
log "setup_light_v${SCRIPT_VERSION}; ${PRETTY_NAME}; backup=${BACKUP_DIR}"

printf '\nРежим работы:\n  1) Чистый VPS (рекомендуется для новой установки)\n  2) Уже работающий VPS (бережный режим)\n'
read -r -p 'Выберите режим [1]: ' MODE
MODE=${MODE:-1}
case "$MODE" in 1) MODE_NAME=clean;; 2) MODE_NAME=existing;; *) die 'Выберите 1 или 2';; esac

read -r -p 'Имя административного пользователя [ruser]: ' NEW_USER
NEW_USER=${NEW_USER:-ruser}
[[ "$NEW_USER" =~ ^[a-z_][a-z0-9_-]*[$]?$ ]] || die "Некорректное имя пользователя: $NEW_USER"

if [[ "$MODE_NAME" == clean ]]; then SSH_DEFAULT=2222; else SSH_DEFAULT=22; fi
read -r -p "Новый SSH-порт [${SSH_DEFAULT}]: " SSH_PORT
SSH_PORT=${SSH_PORT:-$SSH_DEFAULT}
[[ "$SSH_PORT" =~ ^[0-9]{1,5}$ ]] || die 'SSH-порт должен быть числом'
(( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || die 'SSH-порт должен быть в диапазоне 1–65535'

read -r -p 'Публичный SSH-ключ (одной строкой; Enter — пропустить): ' SSH_KEY
if [[ -n "$SSH_KEY" ]]; then
  [[ "$SSH_KEY" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521)[[:space:]] ]] || die 'Не распознан формат публичного SSH-ключа'
fi

printf '\nДополнительные входящие TCP-порты через запятую (например 52051,8443).\n'
printf 'Оставьте пустым, если нужны только SSH, HTTP и HTTPS.\n'
read -r -p 'Дополнительные TCP-порты: ' EXTRA_TCP
EXTRA_TCP=${EXTRA_TCP//[[:space:]]/}
if [[ -n "$EXTRA_TCP" ]]; then
  IFS=',' read -r -a EXTRA_PORTS <<< "$EXTRA_TCP"
  for p in "${EXTRA_PORTS[@]}"; do [[ "$p" =~ ^[0-9]{1,5}$ ]] && (( 10#$p >= 1 && 10#$p <= 65535 )) || die "Некорректный дополнительный порт: $p"; done
fi

export DEBIAN_FRONTEND=noninteractive
log 'Обновление индексов APT'
apt-get update
if ask_yes_no 'Установить доступные обновления Ubuntu? (может потребоваться перезагрузка)' N; then apt-get upgrade -y; fi

log 'Установка базовых пакетов'
apt-get install -y sudo curl ca-certificates gnupg jq ufw fail2ban openssh-server openssh-client
if [[ -n "$SSH_KEY" ]]; then
  KEY_TMP=$(mktemp)
  printf '%s\n' "$SSH_KEY" > "$KEY_TMP"
  if ! ssh-keygen -lf "$KEY_TMP" >/dev/null 2>&1; then rm -f "$KEY_TMP"; die 'SSH-ключ не прошёл проверку ssh-keygen'; fi
  rm -f "$KEY_TMP"
fi

# Сохраняем конфигурации до изменений.
for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d /etc/sudoers.d /etc/ufw /etc/fail2ban /etc/systemd/journald.conf.d /etc/apt/sources.list.d; do
  [[ -e "$f" ]] && cp -a --parents "$f" "$BACKUP_DIR/"
done

log "Создание/проверка пользователя ${NEW_USER}"
if id "$NEW_USER" >/dev/null 2>&1; then
  ok 'Пользователь уже существует'
else
  adduser --disabled-password --gecos '' "$NEW_USER"
  printf 'Задайте пароль пользователю %s (для sudo):\n' "$NEW_USER"
  passwd "$NEW_USER"
fi
usermod -aG sudo "$NEW_USER"
USER_HOME="$(getent passwd "$NEW_USER" | cut -d: -f6)"
[[ -n "$USER_HOME" && -d "$USER_HOME" ]] || die 'Не удалось определить домашний каталог пользователя'
ok "Пользователь $NEW_USER добавлен в группу sudo"

if [[ -n "$SSH_KEY" ]]; then
  install -d -m 0700 -o "$NEW_USER" -g "$NEW_USER" "$USER_HOME/.ssh"
  AUTH_KEYS="$USER_HOME/.ssh/authorized_keys"
  touch "$AUTH_KEYS"
  chown "$NEW_USER:$NEW_USER" "$AUTH_KEYS"
  chmod 0600 "$AUTH_KEYS"
  if ! grep -Fqx -- "$SSH_KEY" "$AUTH_KEYS"; then printf '%s\n' "$SSH_KEY" >> "$AUTH_KEYS"; fi
  chown "$NEW_USER:$NEW_USER" "$AUTH_KEYS"
  ok 'SSH-ключ установлен; существующие ключи сохранены'
else
  warn 'SSH-ключ не предоставлен. Парольную авторизацию отключать нельзя.'
  if [[ "$MODE_NAME" == clean ]]; then warn 'Перед отключением пароля обязательно проверьте вход по ключу в отдельной SSH-сессии.'; fi
fi

# SSH: сохраняем порт 22 и добавляем выбранный порт, чтобы не отрезать текущий доступ.
SSH_DROPIN_DIR='/etc/ssh/sshd_config.d'
SSH_DROPIN="$SSH_DROPIN_DIR/00-vps-setup.conf"
if [[ "$MODE_NAME" == clean ]]; then
  install -d -m 0755 "$SSH_DROPIN_DIR"
  if [[ -e "$SSH_DROPIN" ]]; then cp -a "$SSH_DROPIN" "$BACKUP_DIR/00-vps-setup.conf.before"; fi
  {
    printf '# Managed by setup_light_v3_2.sh\n'
    printf 'Port 22\n'
    [[ "$SSH_PORT" == 22 ]] || printf 'Port %s\n' "$SSH_PORT"
    printf 'PubkeyAuthentication yes\n'
  } > "$SSH_DROPIN"
  chmod 0644 "$SSH_DROPIN"
  if sshd -t; then
    systemctl reload ssh || { [[ -f "$BACKUP_DIR/00-vps-setup.conf.before" ]] && cp -a "$BACKUP_DIR/00-vps-setup.conf.before" "$SSH_DROPIN" || rm -f "$SSH_DROPIN"; systemctl reload ssh || true; die 'Не удалось перечитать SSH; выполнен откат drop-in'; }
    ok "SSH настроен на порт(ы) 22${SSH_PORT:+ и $SSH_PORT}; старый порт 22 сохранён"
  else
    [[ -f "$BACKUP_DIR/00-vps-setup.conf.before" ]] && cp -a "$BACKUP_DIR/00-vps-setup.conf.before" "$SSH_DROPIN" || rm -f "$SSH_DROPIN"
    die 'sshd -t не прошёл; предыдущая конфигурация восстановлена'
  fi
else
  warn 'В бережном режиме конфигурация SSH не изменяется.'
fi

if [[ "$MODE_NAME" == clean ]]; then
  # Правила добавляются до включения UFW. Никакого ufw reset.
  log 'Настройка UFW для чистого VPS'
  ufw default deny incoming
  ufw default allow outgoing
  ufw allow 22/tcp
  [[ "$SSH_PORT" == 22 ]] || ufw allow "$SSH_PORT/tcp"
  ufw allow 80/tcp
  ufw allow 443/tcp
  for p in "${EXTRA_PORTS[@]:-}"; do [[ -n "$p" ]] && ufw allow "$p/tcp"; done
  if ufw status | grep -q '^Status: active'; then
    ok 'UFW уже активен; правила дополнены, существующие правила не сбрасывались'
  elif ask_yes_no 'Включить UFW? Сначала убедитесь, что SSH-порт разрешён также в firewall панели VPS-провайдера.' Y; then
    ufw --force enable
    ok 'UFW включён'
  else
    warn 'UFW оставлен выключенным; правила подготовлены'
  fi
else
  warn 'Бережный режим: правила UFW не меняются и firewall не включается.'
fi

log 'Настройка journald: лимит 100M'
install -d -m 0755 /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/90-vps-setup.conf <<'EOC'
[Journal]
SystemMaxUse=100M
EOC
systemctl restart systemd-journald
journalctl --vacuum-size=100M || warn 'Не удалось очистить старые журналы'

log 'Настройка Fail2ban SSH jail'
install -d -m 0755 /etc/fail2ban/jail.d
FAIL2BAN_FILE='/etc/fail2ban/jail.d/90-vps-setup-sshd.local'
if [[ "$MODE_NAME" == clean ]]; then
  if [[ -e "$FAIL2BAN_FILE" ]]; then cp -a "$FAIL2BAN_FILE" "$BACKUP_DIR/90-vps-setup-sshd.local.before"; fi
  cat > "$FAIL2BAN_FILE" <<EOC
[DEFAULT]
maxretry = 5
findtime = 10m
bantime = 1h

[sshd]
enabled = true
port = 22$( [[ "$SSH_PORT" == 22 ]] && printf '' || printf ',%s' "$SSH_PORT" )
backend = systemd
EOC
  fail2ban-client -t
  systemctl enable --now fail2ban
  systemctl restart fail2ban
  fail2ban-client status sshd
else
  if systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then
    ok 'Fail2ban и jail sshd уже активны; настройки не изменены'
  elif ask_yes_no 'Jail sshd не найден. Добавить отдельную конфигурацию SSH jail?' N; then
    cat > "$FAIL2BAN_FILE" <<EOC
[sshd]
enabled = true
port = 22
backend = systemd
EOC
    fail2ban-client -t
    systemctl enable --now fail2ban
    systemctl restart fail2ban
    fail2ban-client status sshd
  else
    warn 'Fail2ban оставлен без изменений'
  fi
fi

# Docker: если уже установлен, не обновляем его автоматически.
if command -v docker >/dev/null 2>&1; then
  ok "Docker уже установлен: $(docker --version 2>/dev/null || true)"
  if ask_yes_no 'Добавить пользователя в группу docker? (группа docker фактически даёт root-доступ)' Y; then
    getent group docker >/dev/null || groupadd docker
    usermod -aG docker "$NEW_USER"
    ok 'Пользователь добавлен в группу docker; требуется повторный вход'
  fi
elif [[ "$MODE_NAME" == clean ]] && ask_yes_no 'Установить Docker Engine и Docker Compose из официального репозитория?' Y; then
  log 'Подключение официального репозитория Docker'
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL --retry 3 --connect-timeout 15 https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
  [[ -n "$CODENAME" ]] || die 'Не удалось определить codename Ubuntu'
  ARCH="$(dpkg --print-architecture)"
  cat > /etc/apt/sources.list.d/docker.sources <<EOC
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $CODENAME
Components: stable
Architectures: $ARCH
Signed-By: /etc/apt/keyrings/docker.asc
EOC
  apt-get update
  # Не удаляем конфликтующие пакеты автоматически.
  if dpkg-query -W -f='${db:Status-Status}\n' docker.io docker-compose docker-compose-v2 podman-docker 2>/dev/null | grep -q '^installed$'; then
    die 'Обнаружены конфликтующие пакеты Docker из Ubuntu/Podman. Автоматически не удаляю их; требуется отдельная миграция.'
  fi
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
  getent group docker >/dev/null || groupadd docker
  usermod -aG docker "$NEW_USER"
  docker --version
  docker compose version
  ok 'Docker Engine установлен и запущен'
else
  warn 'Установка Docker пропущена'
fi

log 'Итоговые проверки'
sshd -t
systemctl is-active --quiet ssh || warn 'Служба SSH не активна'
systemctl is-active --quiet systemd-journald || warn 'systemd-journald не активен'
systemctl is-active --quiet fail2ban || warn 'Fail2ban не активен'
fail2ban-client -t || warn 'Проверка конфигурации Fail2ban не прошла'
ufw status verbose || true
if command -v docker >/dev/null 2>&1; then docker --version; docker compose version || warn 'Docker Compose plugin не отвечает'; fi

printf '\n%bНастройка завершена.%b\n' "$GREEN" "$NC"
printf 'ОС: %s\nПользователь: %s\nРежим: %s\nSSH-порт(ы): 22, %s\nБэкапы: %s\nЖурнал: %s\n' "$PRETTY_NAME" "$NEW_USER" "$MODE_NAME" "$SSH_PORT" "$BACKUP_DIR" "$LOG_FILE"
warn 'Не закрывайте текущую SSH-сессию. Проверьте вход по ключу и новый порт в отдельной сессии.'
if [[ -n "$SSH_KEY" ]] && ask_yes_no 'Отключить парольную SSH-аутентификацию сейчас? Делайте это только после успешной проверки входа по ключу в отдельной сессии.' N; then
  HARDEN_FILE='/etc/ssh/sshd_config.d/01-vps-auth-hardening.conf'
  [[ -e "$HARDEN_FILE" ]] && cp -a "$HARDEN_FILE" "$BACKUP_DIR/01-vps-auth-hardening.conf.before"
  cat > "$HARDEN_FILE" <<'EOC'
# Managed by setup_light_v3_2.sh
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
EOC
  chmod 0644 "$HARDEN_FILE"
  if sshd -t; then systemctl reload ssh && ok 'Парольная SSH-аутентификация отключена'; else
    [[ -f "$BACKUP_DIR/01-vps-auth-hardening.conf.before" ]] && cp -a "$BACKUP_DIR/01-vps-auth-hardening.conf.before" "$HARDEN_FILE" || rm -f "$HARDEN_FILE"
    systemctl reload ssh || true
    die 'Ошибка SSH-конфигурации; выполнен откат настройки авторизации'
  fi
fi
