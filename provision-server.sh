#!/usr/bin/env bash
# provision-server.sh: yeni Debian sunucusu için SSH anahtarı, sudo yetkili kullanıcı,
# SSH sıkılaştırma (root girişi kapalı) ve güvenlik duvarı. İsterse post-install.sh ve aliasları da kurar.
# Kendi Linux bilgisayarında çalışır.
set -euo pipefail
# Türkçe yerelde regex'teki [a-z] "i" harfini kapsamaz, "yonetici" bile geçersiz sayılır.
export LC_ALL=C.UTF-8

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly SCRIPT_DIR
readonly ROLLBACK_SECONDS=180
readonly AUTO_REBOOT_TIME=04:00
# Aliasların durduğu repo. Bu bilgisayarda indirilir, sunucuya sadece dosyalar gider.
# Kendi reponu kullanmak için: DOTFILES_REPO=https://github.com/<kullanıcı>/dotfiles.git ./provision-server.sh
readonly DOTFILES_REPO=${DOTFILES_REPO:-https://github.com/umityatarkalkmaz/dotfiles.git}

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

validate_username() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$1" != root ]]
}

# Kısa addan geçerli bir makine adı türetir: "Oyun_1" -> "oyun-1".
# Harf kalmazsa boş döner; sadece rakamdan oluşan ad IP adresi sanılabilir.
build_hostname() {
  local name
  name=$(printf '%s' "$1" | tr 'A-Z_' 'a-z-' | cut -c1-63 | sed -E 's/^-+//; s/-+$//')
  [[ "$name" == *[a-z]* ]] || return 0
  printf '%s' "$name"
}

# Virgüllü port listelerini birleştirir, tekrarları atar: "22,80" "80" -> "22,80"
build_port_set() {
  printf '%s\n' "$@" | tr ',' '\n' | sed '/^$/d' | sort -un | paste -sd, -
}

can_login() {
  local login=$1 port=$2
  ssh "${SSH_OPTIONS[@]}" -o BatchMode=yes -o ConnectTimeout=10 -p "$port" "$login" true 2>/dev/null
}

# Anahtarın şifresi varsa bir kez sorulur ve ssh-agent'a yüklenir.
# Böylece sonraki ssh adımları (BatchMode ile yapılan testler dahil) şifre sormaz.
load_key_into_agent() {
  local agent_status=0 fingerprint
  ssh-keygen -y -P '' -f "$KEY_PATH" >/dev/null 2>&1 && return 0
  ssh-add -l >/dev/null 2>&1 || agent_status=$?
  if (( agent_status == 2 )); then
    # Çalışan agent yok: sadece bu script için başlatılır, çıkışta kapatılır.
    eval "$(ssh-agent -s)" >/dev/null
    trap 'ssh-agent -k >/dev/null 2>&1' EXIT
  fi
  fingerprint=$(ssh-keygen -lf "${KEY_PATH}.pub" | awk '{print $2}')
  ssh-add -l 2>/dev/null | grep -qF "$fingerprint" && return 0
  echo "==> ANAHTAR ŞİFRESİ soruluyor (anahtarı oluştururken koyduğun şifre, root şifresi değil). Vazgeçmek için boş bırakıp Enter."
  ssh-add "$KEY_PATH" || exit_with_error "Anahtar şifresi kabul edilmedi. Sunucuya hiçbir şey yapılmadı; scripti tekrar çalıştır."
  # Sunucuya dokunmadan önce anahtarın gerçekten agent'ta olduğundan emin ol.
  ssh-add -l 2>/dev/null | grep -qF "$fingerprint" \
    || exit_with_error "Anahtar ssh-agent'a yüklenemedi. Sunucuya hiçbir şey yapılmadı."
}

format_known_host() {
  local port=$1
  if (( port == 22 )); then
    printf '%s' "$SERVER_IP"
  else
    printf '[%s]:%s' "$SERVER_IP" "$port"
  fi
}

print_host_key_hint() {
  local host_entry=$1
  printf '%s
'     "Hata: ${host_entry} için known_hosts'taki kayıt sunucunun şu anki kimlik anahtarıyla uyuşmuyor."     "Sunucuyu yeniden kurduysan bu normal. Kurmadıysan devam etme, sağlayıcına sor."     "Eski kaydı silip scripti tekrar çalıştırmak için:"     "  ssh-keygen -R '${host_entry}'" >&2
}

# Sunucu yeniden kurulduysa eski kayıt bağlantıyı engeller. Kayıt kendiliğinden silinmez, komut gösterilir.
# Kimlik kontrolü girişten önce olduğu için kullanıcı adı önemli değil.
check_host_key() {
  local login=$1 port=$2 output
  output=$(ssh "${SSH_OPTIONS[@]}" -o BatchMode=yes -o ConnectTimeout=10 -p "$port" "$login" true 2>&1 >/dev/null) || true
  if [[ "$output" == *"REMOTE HOST IDENTIFICATION HAS CHANGED"* ]]; then
    print_host_key_hint "$(format_known_host "$port")"
    return 1
  fi
}

# Yeni port için eski bir kayıt varsa ve şu anki portun anahtarlarıyla uyuşmuyorsa
# yeni port testi başarısız olup geri almayı tetiklerdi. Sunucuya dokunmadan önce durur.
check_new_port_host_key() {
  local current_entry new_entry current_keys new_keys key
  (( NEW_SSH_PORT == CURRENT_SSH_PORT )) && return 0
  current_entry=$(format_known_host "$CURRENT_SSH_PORT")
  new_entry=$(format_known_host "$NEW_SSH_PORT")
  new_keys=$(ssh-keygen -F "$new_entry" 2>/dev/null | awk '!/^#/ {print $2, $3}') || true
  [[ -z "$new_keys" ]] && return 0
  current_keys=$(ssh-keygen -F "$current_entry" 2>/dev/null | awk '!/^#/ {print $2, $3}') || true
  # Şu anki portun kaydı yoksa karşılaştırılacak bir şey yok.
  [[ -z "$current_keys" ]] && return 0
  while IFS= read -r key; do
    if ! grep -qxF "$key" <<< "$current_keys"; then
      print_host_key_hint "$new_entry"
      return 1
    fi
  done <<< "$new_keys"
}

# Dosyaları sunucuda ~/.provision klasörüne koyar (önceki içerik silinir).
copy_files_to_server() {
  local login=$1 port=$2 file
  shift 2
  local -a tar_args=()
  for file in "$@"; do
    tar_args+=(-C "$(dirname -- "$file")" "$(basename -- "$file")")
  done
  tar -czf - "${tar_args[@]}" | ssh "${SSH_OPTIONS[@]}" -p "$port" "$login" \
    'rm -rf ~/.provision && mkdir -m 700 ~/.provision && tar -xzf - -C ~/.provision'
}

# ~/.provision içinde komut çalıştırır, sonra klasörü siler. Şifre sorulabileceği için terminal açar.
# Komuta giren her değer önceden doğrulanmış olmalı.
run_on_server() {
  local login=$1 port=$2 command=$3
  ssh -t "${SSH_OPTIONS[@]}" -p "$port" "$login" \
    "cd ~/.provision && ${command}; status=\$?; rm -rf ~/.provision; exit \$status"
}

harden_server() {
  local login=$1 port=$2 sudo_prefix=$3 key_name
  key_name=$(basename -- "${KEY_PATH}.pub")
  echo "==> Sunucu sıkılaştırılıyor"
  copy_files_to_server "$login" "$port" "${SCRIPT_DIR}/harden-server.sh" "${KEY_PATH}.pub"
  run_on_server "$login" "$port" \
    "${sudo_prefix}bash harden-server.sh ${ADMIN_USER} ${NEW_SSH_PORT} ${TCP_PORTS} ${UDP_PORTS:-none} ${key_name} ${ROLLBACK_SECONDS}"
}

verify_new_login() {
  echo "==> Yeni portla '${ADMIN_USER}' olarak bağlanılıyor"
  sleep 3
  if ssh "${SSH_OPTIONS[@]}" -o BatchMode=yes -o ConnectTimeout=10 -p "$NEW_SSH_PORT" "$ADMIN_LOGIN" \
       'sudo -n /usr/bin/systemctl stop harden-rollback.timer'; then
    echo "==> Bağlantı tamam, geri alma iptal edildi"
  else
    exit_with_error "Yeni portla giremedim. ${ROLLBACK_SECONDS} saniye içinde sunucu önceki ayarlarına dönecek; sonra ${CURRENT_SSH_PORT}. porttan '${INITIAL_LOGIN%@*}' ile anahtarla girebilirsin."
  fi
}

append_ssh_host() {
  local config_path="$HOME/.ssh/config"
  if grep -qx "Host ${SERVER_ALIAS}" "$config_path" 2>/dev/null; then
    echo "Uyarı: ~/.ssh/config içinde 'Host ${SERVER_ALIAS}' zaten var, dokunmadım. Port ${NEW_SSH_PORT} ve User ${ADMIN_USER} olmalı; gerekirse vim ile düzelt."
    return 0
  fi
  cat >> "$config_path" <<CFG

Host ${SERVER_ALIAS}
    HostName ${SERVER_IP}
    Port ${NEW_SSH_PORT}
    User ${ADMIN_USER}
    IdentityFile ${KEY_PATH}
    IdentitiesOnly yes
CFG
  chmod 600 "$config_path"
}

run_post_install() {
  local auto_reboot=off arguments
  if confirm_step "Güncelleme gerektirirse sunucu gece (${AUTO_REBOOT_TIME}) kendiliğinden yeniden başlasın mı? Oyun sunucusunda oyuncuları düşürür" "h"; then
    auto_reboot=$AUTO_REBOOT_TIME
  fi
  arguments="--auto-reboot ${auto_reboot}"
  if [[ -n "$SERVER_HOSTNAME" ]]; then
    arguments+=" --hostname ${SERVER_HOSTNAME}"
  else
    echo "Uyarı: '${SERVER_ALIAS}' kısa adından geçerli bir makine adı çıkmıyor, sunucunun adı değiştirilmeyecek." >&2
  fi
  echo "==> Kurulum sonrası script çalıştırılıyor. SUDO ŞİFRESİ sorulabilir (yönetici kullanıcının şifresi)."
  copy_files_to_server "$ADMIN_LOGIN" "$NEW_SSH_PORT" "${SCRIPT_DIR}/post-install.sh"
  run_on_server "$ADMIN_LOGIN" "$NEW_SSH_PORT" "sudo bash post-install.sh ${arguments}"
}

install_dotfiles() {
  local temp_dir
  temp_dir=$(mktemp -d)
  echo "==> Aliaslar dotfiles reposundan indiriliyor"
  if ! git clone --quiet --depth 1 -- "$DOTFILES_REPO" "${temp_dir}/dotfiles"; then
    rm -rf -- "${temp_dir:?}"
    echo "Uyarı: dotfiles indirilemedi (${DOTFILES_REPO}), aliaslar atlandı." >&2
    return 0
  fi
  # .git sunucuya gitmez; sadece dosyalar kopyalanır ve yönetici kullanıcıya kurulur.
  if ! tar -C "${temp_dir}/dotfiles" --exclude=.git -czf - . \
      | ssh "${SSH_OPTIONS[@]}" -p "$NEW_SSH_PORT" "$ADMIN_LOGIN" \
        'rm -rf ~/.dotfiles && mkdir -m 700 ~/.dotfiles && tar -xzf - -C ~/.dotfiles && bash ~/.dotfiles/install.sh'; then
    rm -rf -- "${temp_dir:?}"
    exit_with_error "Aliaslar sunucuya kurulamadı."
  fi
  rm -rf -- "${temp_dir:?}"
}

install_docker() {
  echo "==> Docker kuruluyor. SUDO ŞİFRESİ sorulabilir (yönetici kullanıcının şifresi)."
  copy_files_to_server "$ADMIN_LOGIN" "$NEW_SSH_PORT" "${SCRIPT_DIR}/install-docker.sh"
  run_on_server "$ADMIN_LOGIN" "$NEW_SSH_PORT" "sudo bash install-docker.sh ${ADMIN_USER}"
}

confirm_step() {
  local question=$1 default=${2:-e} answer
  answer=$(prompt_value "${question} (e/h)" "$default")
  [[ "${answer,,}" == e* ]]
}

SERVER_IP=$(prompt_value "Sunucu IP")
SERVER_ALIAS=$(prompt_value "Kısa ad (sonra 'ssh <ad>' ile gireceksin)")
ADMIN_USER=$(prompt_value "Yönetici kullanıcı adı (sudo yetkili)" "${USER:-}")
CURRENT_SSH_PORT=$(prompt_value "Şu anki SSH portu" "22")
NEW_SSH_PORT=$(prompt_value "Yeni SSH portu" "2222")
OPEN_TCP=$(prompt_value "Ek TCP portları, virgülle (boş geçilebilir)")
OPEN_UDP=$(prompt_value "Ek UDP portları, virgülle (boş geçilebilir)")
OPEN_TCP=${OPEN_TCP// /}
OPEN_UDP=${OPEN_UDP// /}

validate_ipv4 "$SERVER_IP" || exit_with_error "IP geçersiz."
[[ "$SERVER_ALIAS" =~ ^[A-Za-z0-9_-]+$ ]] || exit_with_error "Kısa ad sadece harf, rakam, - ve _ içerebilir."
validate_username "$ADMIN_USER" || exit_with_error "Kullanıcı adı küçük harf, rakam, _ ve - içerebilir, harf ya da _ ile başlamalı, root olamaz."
validate_port "$CURRENT_SSH_PORT" || exit_with_error "Şu anki SSH portu geçersiz."
if ! validate_port "$NEW_SSH_PORT" || (( NEW_SSH_PORT < 1024 )); then
  exit_with_error "Yeni SSH portu 1024-65535 arasında olmalı."
fi
validate_port_list "$OPEN_TCP" || exit_with_error "TCP port listesi geçersiz."
validate_port_list "$OPEN_UDP" || exit_with_error "UDP port listesi geçersiz."

KEY_PATH="$HOME/.ssh/${SERVER_ALIAS}_ed25519"
SERVER_HOSTNAME=$(build_hostname "$SERVER_ALIAS")
TCP_PORTS=$(build_port_set "$NEW_SSH_PORT" "$OPEN_TCP")
UDP_PORTS=$(build_port_set "$OPEN_UDP")
ADMIN_LOGIN="${ADMIN_USER}@${SERVER_IP}"
# Sadece kendi anahtarımızı dene: agent'taki başka anahtarlar MaxAuthTries 3'ü doldurmasın.
SSH_OPTIONS=(-i "$KEY_PATH" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new)

echo "==> Anahtar hazırlanıyor"
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
if [[ ! -f "$KEY_PATH" ]]; then
  echo "==> Yeni anahtar oluşturuluyor. İstersen ANAHTAR ŞİFRESİ (passphrase) koy, boş da bırakabilirsin. Bu root şifresi değil."
  ssh-keygen -t ed25519 -a 100 -f "$KEY_PATH" -C "$SERVER_ALIAS"
fi
load_key_into_agent
check_host_key "root@${SERVER_IP}" "$CURRENT_SSH_PORT" || exit 1
check_new_port_host_key || exit 1

# İlk kurulumda root ile girilir; root girişi zaten kapalıysa yönetici kullanıcı ve sudo ile.
INITIAL_LOGIN="root@${SERVER_IP}"
if can_login "$INITIAL_LOGIN" "$CURRENT_SSH_PORT"; then
  harden_server "$INITIAL_LOGIN" "$CURRENT_SSH_PORT" ""
elif can_login "$ADMIN_LOGIN" "$CURRENT_SSH_PORT"; then
  echo "==> Root girişi kapalı, '${ADMIN_USER}' ile devam ediliyor. SUDO ŞİFRESİ soruluyor (yönetici kullanıcının şifresi)."
  INITIAL_LOGIN=$ADMIN_LOGIN
  harden_server "$INITIAL_LOGIN" "$CURRENT_SSH_PORT" "sudo "
else
  echo "==> Anahtar root'a kopyalanıyor. ROOT ŞİFRESİ soruluyor (sağlayıcının verdiği sunucu şifresi, anahtar şifresi değil)."
  # -f: anahtarı denemeden doğrudan kopyalar, anahtar şifresi sorulmaz. Sadece şifreyle bağlanılır.
  ssh-copy-id -f -i "${KEY_PATH}.pub" -p "$CURRENT_SSH_PORT" \
    -o StrictHostKeyChecking=accept-new -o PubkeyAuthentication=no \
    -o PreferredAuthentications=password,keyboard-interactive "$INITIAL_LOGIN"
  harden_server "$INITIAL_LOGIN" "$CURRENT_SSH_PORT" ""
fi

verify_new_login
append_ssh_host

if confirm_step "Kurulum sonrası script (güncelleme, zram/swap, vim) şimdi çalışsın mı?"; then
  run_post_install
fi
if confirm_step "Docker kurulsun mu?"; then
  install_docker
fi
if confirm_step "Aliaslar (dotfiles reposu) kurulsun mu?"; then
  install_dotfiles
fi

echo "Bitti. Artık 'ssh ${SERVER_ALIAS}' ile '${ADMIN_USER}' olarak girebilirsin."
