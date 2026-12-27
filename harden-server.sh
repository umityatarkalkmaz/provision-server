#!/usr/bin/env bash
# harden-server.sh: yönetici kullanıcı, SSH sıkılaştırma, güvenlik duvarı ve geri alma zamanlayıcısı.
# Sunucuda root olarak çalışır. provision-server.sh bunu yükleyip çalıştırır; elle çalıştırmak gerekmez.
# Kullanım: harden-server.sh <kullanıcı> <ssh_portu> <tcp_portları> <udp_portları|none> <anahtar.pub> <geri_alma_saniyesi>
set -euo pipefail

readonly HARDENING_CONF=/etc/ssh/sshd_config.d/10-hardening.conf
# .conf ile bitmediği için sshd bu yedeği okumaz.
readonly HARDENING_BACKUP=${HARDENING_CONF}.previous
readonly SUDOERS_RULE=/etc/sudoers.d/90-provision-rollback
readonly NFT_CONF=/etc/nftables.conf
readonly NFT_OVERRIDE=/etc/systemd/system/nftables.service.d/10-keep-other-tables.conf

exit_with_error() { printf 'Hata: %s\n' "$1" >&2; exit 1; }
log_step() { printf '==> %s\n' "$1"; }

validate_port_list() {
  [[ "$1" =~ ^[1-9][0-9]{0,4}(,[1-9][0-9]{0,4})*$ ]]
}

validate_arguments() {
  (( $# == 6 )) || exit_with_error "6 argüman gerekli."
  ADMIN_USER=$1 SSH_PORT=$2 TCP_PORTS=$3 UDP_PORTS=$4 KEY_FILE=$5 ROLLBACK_SECONDS=$6
  [[ "$UDP_PORTS" == none ]] && UDP_PORTS=""

  (( EUID == 0 )) || exit_with_error "Root olarak çalıştır."
  [[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$ADMIN_USER" != root ]] || exit_with_error "Kullanıcı adı geçersiz."
  if ! [[ "$SSH_PORT" =~ ^[1-9][0-9]{3,4}$ ]] || (( SSH_PORT > 65535 )); then
    exit_with_error "SSH portu geçersiz."
  fi
  validate_port_list "$TCP_PORTS" || exit_with_error "TCP port listesi geçersiz."
  [[ -z "$UDP_PORTS" ]] || validate_port_list "$UDP_PORTS" || exit_with_error "UDP port listesi geçersiz."
  [[ "$ROLLBACK_SECONDS" =~ ^[1-9][0-9]{1,3}$ ]] || exit_with_error "Geri alma süresi geçersiz."
  [[ -f "$KEY_FILE" ]] || exit_with_error "Anahtar dosyası yok."
  ADMIN_KEY=$(head -n 1 "$KEY_FILE")
  [[ "$ADMIN_KEY" =~ ^ssh-ed25519\ [A-Za-z0-9+/]+=*(\ [A-Za-z0-9_.@-]+)?$ ]] || exit_with_error "Anahtar ed25519 açık anahtarı değil."
}

install_packages() {
  log_step "sudo ve nftables kuruluyor"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq </dev/null
  apt-get install -y -qq sudo nftables </dev/null
}

create_admin_user() {
  if id -u "$ADMIN_USER" >/dev/null 2>&1; then
    (( $(id -u "$ADMIN_USER") >= 1000 )) || exit_with_error "'${ADMIN_USER}' bir sistem kullanıcısı, başka ad seç."
  else
    log_step "'${ADMIN_USER}' kullanıcısı oluşturuluyor"
    useradd --create-home --user-group --shell /bin/bash "$ADMIN_USER"
  fi
  usermod -aG sudo "$ADMIN_USER"
}

install_admin_key() {
  local home_dir auth_file
  home_dir=$(getent passwd "$ADMIN_USER" | cut -d: -f6)
  auth_file="${home_dir}/.ssh/authorized_keys"
  install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "${home_dir}/.ssh"
  touch "$auth_file"
  grep -qxF "$ADMIN_KEY" "$auth_file" || printf '%s\n' "$ADMIN_KEY" >> "$auth_file"
  chown "$ADMIN_USER": "$auth_file"
  chmod 600 "$auth_file"
}

# sudo şifre ister; şifre sadece burada, senin klavyenden girilir, hiçbir yere yazılmaz.
set_admin_password() {
  local status
  status=$(passwd -S "$ADMIN_USER" | awk '{print $2}')
  [[ "$status" == P ]] && return 0
  [[ -t 0 ]] || exit_with_error "Şifre belirlemek için etkileşimli terminal gerekli."
  log_step "'${ADMIN_USER}' için yeni bir SUDO ŞİFRESİ belirle (root ya da anahtar şifresi değil, iki kez sorulur)"
  until passwd "$ADMIN_USER"; do
    echo "Tekrar dene."
  done
}

# Tek istisna: yeni kullanıcı şifresiz sadece geri alma zamanlayıcısını durdurabilir.
allow_rollback_cancel() {
  local temp_file
  temp_file=$(mktemp)
  printf '%s ALL=(root) NOPASSWD: /usr/bin/systemctl stop harden-rollback.timer\n' "$ADMIN_USER" > "$temp_file"
  visudo -cqf "$temp_file" || { rm -f "$temp_file"; exit_with_error "sudoers kuralı geçersiz."; }
  install -m 440 "$temp_file" "$SUDOERS_RULE"
  rm -f "$temp_file"
}

# Çalışan ayar yedeklenir. Kurulu sunucuda dosyayı silmek yetmez: SSH 22'ye döner,
# güvenlik duvarı ise eski portu açık tuttuğu için sunucuya girilemez.
back_up_ssh_hardening() {
  rm -f "$HARDENING_BACKUP"
  [[ ! -f "$HARDENING_CONF" ]] || cp -p "$HARDENING_CONF" "$HARDENING_BACKUP"
}

# Önceki ayarı geri koyar; ilk kurulumda önceki ayar olmadığı için dosyayı siler.
restore_ssh_hardening() {
  if [[ -f "$HARDENING_BACKUP" ]]; then
    mv -f "$HARDENING_BACKUP" "$HARDENING_CONF"
    log_step "Önceki SSH ayarı geri kondu"
  else
    rm -f "$HARDENING_CONF"
  fi
}

write_ssh_hardening() {
  local effective_config
  mkdir -p /etc/ssh/sshd_config.d
  back_up_ssh_hardening
  # Kontroller bitmeden script hangi nedenle durursa dursun denenmemiş ayar yerinde kalmasın.
  trap restore_ssh_hardening EXIT
  cat > "$HARDENING_CONF" <<CONF
Port ${SSH_PORT}
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
MaxAuthTries 3
CONF
  sshd -t || exit_with_error "sshd ayarı geçersiz."
  effective_config=$(sshd -T)
  grep -qx "port ${SSH_PORT}" <<< "$effective_config" || exit_with_error "sshd yeni portu almadı."
  grep -qx "passwordauthentication no" <<< "$effective_config" || exit_with_error "Şifreli giriş kapanmadı (başka bir ayar dosyası eziyor)."
  grep -qx "kbdinteractiveauthentication no" <<< "$effective_config" || exit_with_error "Soru-cevaplı şifre girişi kapanmadı (başka bir ayar dosyası eziyor)."
  grep -qx "permitrootlogin no" <<< "$effective_config" || exit_with_error "Root girişi kapanmadı (başka bir ayar dosyası eziyor)."
  trap - EXIT
  rm -f "$HARDENING_BACKUP"
}

# flush ruleset yok: sadece kendi tablomuz yeniden kurulur, Docker'ın kuralları kalır.
write_firewall() {
  local udp_rule=""
  if [[ -n "$UDP_PORTS" ]]; then
    udp_rule="udp dport { ${UDP_PORTS} } accept"
  fi
  cat > "$NFT_CONF" <<NFT
#!/usr/sbin/nft -f
# provision-server tarafından yazıldı.
table inet host_filter
delete table inet host_filter
table inet host_filter {
  chain input {
    type filter hook input priority 0; policy drop;
    iif lo accept
    ct state established,related accept
    ct state invalid drop
    meta l4proto { icmp, ipv6-icmp } accept
    tcp dport { ${TCP_PORTS} } accept
    ${udp_rule}
  }
}
NFT
  nft -c -f "$NFT_CONF"

  # Debian'ın nftables servisi durunca tüm kuralları siler; sadece kendi tablomuzu silsin.
  mkdir -p "$(dirname "$NFT_OVERRIDE")"
  cat > "$NFT_OVERRIDE" <<'UNIT'
[Service]
ExecStop=
ExecStop=-/usr/sbin/nft delete table inet host_filter
UNIT
  systemctl daemon-reload
}

# Soket aktivasyonu açıksa sshd_config'teki Port yok sayılır; klasik servise geç.
use_ssh_service() {
  if systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
    systemctl disable --now ssh.socket
    systemctl enable ssh.service
  fi
}

# Geri alma: Debian varsayılanına döner (22. port, root anahtarla girebilir).
schedule_rollback() {
  systemctl stop harden-rollback.timer 2>/dev/null || true
  systemctl reset-failed harden-rollback.service harden-rollback.timer 2>/dev/null || true
  systemd-run --quiet --collect --unit=harden-rollback --on-active="$ROLLBACK_SECONDS" /bin/sh -c \
    "rm -f ${HARDENING_CONF}; nft delete table inet host_filter; systemctl disable nftables; systemctl restart ssh"
}

apply_changes() {
  systemctl enable --quiet nftables
  nft -f "$NFT_CONF"
  systemctl restart ssh
}

main() {
  validate_arguments "$@"
  install_packages
  create_admin_user
  install_admin_key
  set_admin_password
  allow_rollback_cancel
  write_ssh_hardening
  write_firewall
  use_ssh_service
  schedule_rollback
  apply_changes
  log_step "Ayarlar uygulandı; ${ROLLBACK_SECONDS} saniye içinde doğrulanmazsa geri alınacak"
}

main "$@"
