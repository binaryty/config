#!/bin/bash

# ===== ЦВЕТА =====
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Функция для вывода заголовков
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

print_status "Обновление системы"
apt update > /dev/null
apt upgrade -y > /dev/null

print_status "Установка базовых пакетов"
apt install -y sudo curl ufw jq ca-certificates gnupg lsb-release > /dev/null

print_status "Создание пользователя: $NEW_USER"
adduser $NEW_USER --gecos "" --disabled-password
usermod -aG sudo $NEW_USER
passwd $NEW_USER

print_status "Настройка SSH ключей"
mkdir -p /home/$NEW_USER/.ssh
chmod 700 /home/$NEW_USER/.ssh
echo -e "${YELLOW}Вставь свой публичный SSH ключ:${NC}"
read SSH_KEY
echo $SSH_KEY > /home/$NEW_USER/.ssh/authorized_keys
chmod 600 /home/$NEW_USER/.ssh/authorized_keys
chown -R $NEW_USER:$NEW_USER /home/$NEW_USER/.ssh

print_status "Настройка sudo без пароля"
echo "$NEW_USER ALL=(ALL) NOPASSWD:ALL" | tee /etc/sudoers.d/$NEW_USER > /dev/null

print_status "Защита SSH (Hardening)"
sed -i "s/^#*Port 22/Port $SSH_PORT/" /etc/ssh/sshd_config
sed -i "s/^#*PasswordAuthentication.*/PasswordAuthentication no/" /etc/ssh/sshd_config
sed -i "s/^#*\s*PubkeyAuthentication.*/PubkeyAuthentication yes/" /etc/ssh/sshd_config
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
apt install fail2ban -y > /dev/null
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

apt update > /dev/null
apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin > /dev/null

usermod -aG docker $NEW_USER
systemctl enable docker > /dev/null
systemctl start docker

# ===== ЗАВЕРШЕНИЕ =====
echo -e "\n${GREEN}=====================================================${NC}"
echo -e "${GREEN}СЕРВЕР ГОТОВ!${NC}"
echo ""
echo -e "Пользователь: ${CYAN}$NEW_USER${NC}"
echo -e "Порт SSH:     ${CYAN}$SSH_PORT${NC}"
echo -e "IP адрес:     ${CYAN}$MY_IP${NC}"
echo ""
echo -e "Команда для подключения:"
echo -e "${YELLOW}ssh -p $SSH_PORT $NEW_USER@$MY_IP${NC}"
echo -e "${GREEN}=====================================================${NC}\n"