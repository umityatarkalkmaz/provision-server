#!/usr/bin/env bash
# provision-server.sh: yeni Debian sunucusu için SSH anahtarı, SSH sıkılaştırma ve güvenlik duvarı.
# Kendi Linux bilgisayarında çalışır, sunucuya root olarak bağlanır.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly SCRIPT_DIR
readonly ROLLBACK_SECONDS=180
# Aliasların durduğu gizli repo. Bu bilgisayarın GitHub erişimiyle indirilir,
# sunucuya sadece dosyalar gider. HTTPS için: DOTFILES_REPO=https://... ./provision-server.sh
readonly DOTFILES_REPO=${DOTFILES_REPO:-git@github.com:umityatarkalkmaz/dotfiles.git}

prompt_value() {
  local prompt=$1 default=${2:-} value
  read -rp "${prompt}${default:+ [$default]}: " value
  printf '%s' "${value:-$default}"
}

exit_with_error() { printf 'Hata: %s\n' "$1" >&2; exit 1; }

validate_ipv4() {
  local ip=$1 octet
  local -a octets
  [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  IFS='.' read -ra octets <<< "$ip"
  for octet in "${octets[@]}"; do
    # Baştaki sıfır reddedilir: bazı araçlar 010'u sekizlik (8) okur.
    [[ "$octet" =~ ^(0|[1-9][0-9]{0,2})$ ]] && (( octet <= 255 )) || return 1
  done
}

validate_port() {
  [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 ))
}

validate_port_list() {
  local list=$1 port
  local -a ports
  [[ -z "$list" ]] && return 0
  IFS=',' read -ra ports <<< "$list"
  for port in "${ports[@]}"; do
    validate_port "$port" || return 1
  done
}

# Virgüllü port listelerini birleştirir, tekrarları atar: "22,80" "80" -> "22,80"
build_port_set() {
  printf '%s\n' "$@" | tr ',' '\n' | sed '/^$/d' | sort -un | paste -sd, -
}

append_ssh_host() {
  local config_path="$HOME/.ssh/config"
  if grep -qx "Host ${SERVER_ALIAS}" "$config_path" 2>/dev/null; then
    echo "Uyarı: ~/.ssh/config içinde 'Host ${SERVER_ALIAS}' zaten var, dokunmadım. Gerekirse vim ile düzelt."
    return 0
  fi
  cat >> "$config_path" <<CFG

Host ${SERVER_ALIAS}
    HostName ${SERVER_IP}
    Port ${NEW_SSH_PORT}
    User root
    IdentityFile ${KEY_PATH}
    IdentitiesOnly yes
CFG
  chmod 600 "$config_path"
}

run_post_install() {
  local post_install_path="${SCRIPT_DIR}/post-install.sh"
  echo "==> Kurulum sonrası script çalıştırılıyor"
  ssh "${SSH_OPTIONS[@]}" -p "$NEW_SSH_PORT" "root@${SERVER_IP}" \
    'umask 077 && cat > /root/post-install.sh' < "$post_install_path"
  ssh "${SSH_OPTIONS[@]}" -p "$NEW_SSH_PORT" "root@${SERVER_IP}" \
    'bash /root/post-install.sh; status=$?; rm -f /root/post-install.sh; exit $status'
}

install_dotfiles() {
  local temp_dir
  temp_dir=$(mktemp -d)
  echo "==> Aliaslar dotfiles reposundan indiriliyor"
  if ! git clone --quiet --depth 1 -- "$DOTFILES_REPO" "${temp_dir}/dotfiles"; then
    rm -rf -- "${temp_dir:?}"
    echo "Uyarı: dotfiles indirilemedi, aliaslar atlandı. HTTPS kullanıyorsan DOTFILES_REPO=https://github.com/umityatarkalkmaz/dotfiles.git ile tekrar çalıştır." >&2
    return 0
  fi
  # .git ve GitHub kimliği sunucuya gitmez; sadece dosyalar kopyalanır.
  if ! tar -C "${temp_dir}/dotfiles" --exclude=.git -czf - . \
      | ssh "${SSH_OPTIONS[@]}" -p "$NEW_SSH_PORT" "root@${SERVER_IP}" \
        'rm -rf /root/.dotfiles && mkdir -m 700 /root/.dotfiles && tar -xzf - -C /root/.dotfiles && bash /root/.dotfiles/install.sh'; then
    rm -rf -- "${temp_dir:?}"
    exit_with_error "Aliaslar sunucuya kurulamadı."
  fi
  rm -rf -- "${temp_dir:?}"
}

SERVER_IP=$(prompt_value "Sunucu IP")
SERVER_ALIAS=$(prompt_value "Kısa ad (sonra 'ssh <ad>' ile gireceksin)")
CURRENT_SSH_PORT=$(prompt_value "Şu anki SSH portu" "22")
NEW_SSH_PORT=$(prompt_value "Yeni SSH portu" "2222")
OPEN_TCP=$(prompt_value "Ek TCP portları, virgülle (boş geçilebilir)")
OPEN_UDP=$(prompt_value "Ek UDP portları, virgülle (boş geçilebilir)")
OPEN_TCP=${OPEN_TCP// /}
OPEN_UDP=${OPEN_UDP// /}

validate_ipv4 "$SERVER_IP" || exit_with_error "IP geçersiz."
[[ "$SERVER_ALIAS" =~ ^[A-Za-z0-9_-]+$ ]] || exit_with_error "Kısa ad sadece harf, rakam, - ve _ içerebilir."
validate_port "$CURRENT_SSH_PORT" || exit_with_error "Şu anki SSH portu geçersiz."
if ! validate_port "$NEW_SSH_PORT" || (( NEW_SSH_PORT < 1024 )); then
  exit_with_error "Yeni SSH portu 1024-65535 arasında olmalı."
fi
validate_port_list "$OPEN_TCP" || exit_with_error "TCP port listesi geçersiz."
validate_port_list "$OPEN_UDP" || exit_with_error "UDP port listesi geçersiz."

KEY_PATH="$HOME/.ssh/${SERVER_ALIAS}_ed25519"
TCP_PORTS=$(build_port_set "$NEW_SSH_PORT" "$OPEN_TCP")
UDP_PORTS=$(build_port_set "$OPEN_UDP")
# Sadece kendi anahtarımızı dene: agent'taki başka anahtarlar MaxAuthTries 3'ü doldurmasın.
SSH_OPTIONS=(-i "$KEY_PATH" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new)

echo "==> Anahtar hazırlanıyor"
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
[[ -f "$KEY_PATH" ]] || ssh-keygen -t ed25519 -a 100 -f "$KEY_PATH" -C "$SERVER_ALIAS"

echo "==> Anahtar sunucuya kopyalanıyor (gerekirse root şifresini bir kez gir)"
ssh-copy-id -i "${KEY_PATH}.pub" -p "$CURRENT_SSH_PORT" -o StrictHostKeyChecking=accept-new "root@${SERVER_IP}"

echo "==> Sunucu sıkılaştırılıyor"
# Değerler yukarıda doğrulandı (sadece rakam ve virgül); script tırnaklı heredoc ile gider,
# bu bilgisayarda hiçbir şey genişletilmez.
ssh "${SSH_OPTIONS[@]}" -p "$CURRENT_SSH_PORT" "root@${SERVER_IP}" \
  bash -s -- "$NEW_SSH_PORT" "$TCP_PORTS" "${UDP_PORTS:-none}" "$ROLLBACK_SECONDS" <<'REMOTE'
set -euo pipefail
ssh_port=$1 tcp_ports=$2 udp_ports=$3 rollback_seconds=$4
[[ "$udp_ports" == none ]] && udp_ports=""
export DEBIAN_FRONTEND=noninteractive

apt-get update -qq </dev/null
apt-get install -y -qq nftables </dev/null

mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-hardening.conf <<CONF
Port ${ssh_port}
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
MaxAuthTries 3
CONF
sshd -t
effective_config=$(sshd -T)
grep -qx "port ${ssh_port}" <<< "$effective_config" || { echo "sshd yeni portu almadı." >&2; exit 1; }
grep -qx "passwordauthentication no" <<< "$effective_config" || { echo "Şifreli giriş kapanmadı (başka bir ayar dosyası eziyor)." >&2; exit 1; }

udp_rule=""
if [[ -n "$udp_ports" ]]; then
  udp_rule="udp dport { ${udp_ports} } accept"
fi

# flush ruleset yok: sadece kendi tablomuzu yeniden kurarız, Docker'ın kuralları kalır.
cat > /etc/nftables.conf <<NFT
#!/usr/sbin/nft -f
# provision-server.sh tarafından yazıldı.
table inet host_filter
delete table inet host_filter
table inet host_filter {
  chain input {
    type filter hook input priority 0; policy drop;
    iif lo accept
    ct state established,related accept
    ct state invalid drop
    meta l4proto { icmp, ipv6-icmp } accept
    tcp dport { ${tcp_ports} } accept
    ${udp_rule}
  }
}
NFT
nft -c -f /etc/nftables.conf

# Debian'ın nftables servisi durunca tüm kuralları siler; Docker'ınkiler gitmesin diye
# durdurmada sadece kendi tablomuzu silsin.
mkdir -p /etc/systemd/system/nftables.service.d
cat > /etc/systemd/system/nftables.service.d/10-keep-other-tables.conf <<'UNIT'
[Service]
ExecStop=
ExecStop=-/usr/sbin/nft delete table inet host_filter
UNIT
systemctl daemon-reload

# Soket aktivasyonu açıksa sshd_config'teki Port yok sayılır; klasik servise geç.
if systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
  systemctl disable --now ssh.socket
  systemctl enable ssh.service
fi

systemctl stop harden-rollback.timer 2>/dev/null || true
systemctl reset-failed harden-rollback.service harden-rollback.timer 2>/dev/null || true
systemd-run --quiet --collect --unit=harden-rollback --on-active="${rollback_seconds}" /bin/sh -c \
  'rm -f /etc/ssh/sshd_config.d/10-hardening.conf; nft delete table inet host_filter; systemctl disable nftables; systemctl restart ssh'

systemctl enable --quiet nftables
nft -f /etc/nftables.conf
systemctl restart ssh
REMOTE

echo "==> Yeni portla bağlantı deneniyor"
sleep 3
if ssh "${SSH_OPTIONS[@]}" -p "$NEW_SSH_PORT" -o BatchMode=yes -o ConnectTimeout=10 \
     "root@${SERVER_IP}" 'systemctl stop harden-rollback.timer'; then
  echo "==> Bağlantı tamam, geri alma iptal edildi"
else
  exit_with_error "Yeni portla giremedim. ${ROLLBACK_SECONDS} saniye içinde sunucu kendini geri alacak, sonra ${CURRENT_SSH_PORT} portundan eskisi gibi girebilirsin."
fi

append_ssh_host

if [[ -f "${SCRIPT_DIR}/post-install.sh" ]]; then
  run_answer=$(prompt_value "Kurulum sonrası script (güncelleme, zram/swap) şimdi çalışsın mı? (e/h)" "e")
  if [[ "${run_answer,,}" == e* ]]; then
    run_post_install
  fi
fi

dotfiles_answer=$(prompt_value "Aliaslar (dotfiles reposu) kurulsun mu? (e/h)" "e")
if [[ "${dotfiles_answer,,}" == e* ]]; then
  install_dotfiles
fi

echo "Bitti. Artık 'ssh ${SERVER_ALIAS}' ile girebilirsin."
