#!/bin/bash

# Проверка на права root
if [[ $EUID -ne 0 ]]; then
   echo -e "\033[0;31mОшибка: Этот скрипт должен быть запущен от имени root (через sudo)\033[0m" 
   exit 1
fi

# ===== ЦВЕТА =====
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

# Переменные для тихой установки в скриптах
export DEBIAN_FRONTEND=noninteractive
APT_FLAGS="-y -qq -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold'"

print_status() {
    echo -e "${CYAN}===[ $1 ]===${NC}"
}

# ===== НАСТРОЙКИ (ИНТЕРАКТИВ) =====
echo -e "${YELLOW}Конфигурация сервера:${NC}"
read -p "Введите имя пользователя [default: ruser]: " NEW_USER
NEW_USER=${NEW_USER:-ruser}

read -p "Введите порт SSH [default: 2222]: " SSH_PORT
SSH_PORT=${SSH_PORT:-2222}

MY_IP=$(curl -s ifconfig.me)

# ===== ПРОЦЕСС =====

print_status "Обновление системы (может занять время)"
apt-get update > /dev/null
apt-get upgrade $APT_FLAGS > /dev/null

print_status "Установка базовых пакетов"
apt-get install $APT_FLAGS sudo curl ufw jq ca-certificates gnupg lsb-release > /dev/null

print_status "Создание пользователя: $NEW_USER"
# Проверка, существует ли пользователь
if id "$NEW_USER" &>/dev/null; then
    echo -e "${YELLOW}Пользователь $NEW_USER уже существует, пропускаю создание${NC}"
else
    adduser $NEW_USER --gecos "" --disabled-password
    usermod -aG sudo $NEW_USER
    echo -e "${YELLOW}Установите пароль для $NEW_USER:${NC}"
    passwd $NEW_USER
fi

print_status "Настройка SSH ключей"
mkdir -p /home/$NEW_USER/.ssh
chmod 700 /home/$NEW_USER/.ssh
echo -e "${YELLOW}Вставь свой публичный SSH ключ (одним длинным текстом):${NC}"
read SSH_KEY
echo "$SSH_KEY" > /home/$NEW_USER/.ssh/authorized_keys
chmod 600 /home/$NEW_USER/.ssh/authorized_keys
chown -R $NEW_USER:$NEW_USER /home/$NEW_USER/.ssh

print_status "Настройка sudo без пароля"
echo "$NEW_USER ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/$NEW_USER

print_status "Защита SSH (Hardening)"
sed -i "s/^#*Port 22/Port $SSH_PORT/" /etc/ssh/sshd_config
sed -i "s/^#*PasswordAuthentication.*/PasswordAuthentication no/" /etc/ssh/sshd_config
sed -i "s/^#*PubkeyAuthentication.*/PubkeyAuthentication yes/" /etc/ssh/sshd_config
systemctl restart ssh

print_status "Ограничение размера логов"
sed -i 's/^#SystemMaxUse=.*/SystemMaxUse=100M/' /etc/systemd/journald.conf
sed -i 's/^SystemMaxUse=.*/SystemMaxUse=100M/' /etc/systemd/journald.conf
systemctl restart systemd-journald
journalctl --vacuum-size=100M > /dev/null

print_status "Настройка Firewall (UFW)"
ufw allow $SSH_PORT/tcp > /dev/null
ufw allow 80/tcp > /dev/null
ufw allow 443/tcp > /dev/null
echo "y" | ufw enable > /dev/null

print_status "Настройка Fail2ban"
apt-get install $APT_FLAGS fail2ban > /dev/null
cp /etc/fail2ban/jail.conf /etc/fail2ban/jail.local
cat <<EOF > /etc/fail2ban/jail.local
[DEFAULT]
banaction = ufw
maxretry = 3
findtime = 3600
bantime  = 86400

[sshd]
enabled = true
port = $SSH_PORT
filter = sshd
logpath = /var/log/auth.log
EOF
systemctl restart fail2ban

print_status "Установка Docker"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg --yes
chmod a+r /etc/apt/keyrings/docker.gpg

echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/ubuntu \
  $(lsb_release -cs) stable" | \
  tee /etc/apt/sources.list.d/docker.list > /dev/null

apt-get update > /dev/null
apt-get install $APT_FLAGS docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin > /dev/null

usermod -aG docker $NEW_USER
systemctl enable docker > /dev/null
systemctl start docker

# ===== ЗАВЕРШЕНИЕ =====
echo -e "\n${GREEN}=====================================================${NC}"
echo -e "${GREEN}СЕРВЕР ГОТОВ! (Ubuntu 24.04)${NC}"
echo ""
echo -e "Пользователь: ${CYAN}$NEW_USER${NC}"
echo -e "Порт SSH:     ${CYAN}$SSH_PORT${NC}"
echo -e "IP адрес:     ${CYAN}$MY_IP${NC}"
echo ""
echo -e "Команда для подключения:"
echo -e "${YELLOW}ssh -p $SSH_PORT $NEW_USER@$MY_IP${NC}"
echo -e "${GREEN}=====================================================${NC}\n"