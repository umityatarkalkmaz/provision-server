#!/usr/bin/env bash
# post-install.sh: makine adı, sistem güncellemesi, RAM'e göre zram ya da swap dosyası,
# vim (varsayılan editör), sudo, fastfetch, otomatik güvenlik güncellemeleri ve saat dilimi.
# Sunucuda root olarak çalışır. Tekrar çalıştırmak güvenlidir.
# Kullanım: post-install.sh [--hostname <ad>] [--auto-reboot <SS:DD|off>]
# Verilmeyen seçeneğin ayarına dokunulmaz.
set -euo pipefail
# Türkçe yerelde regex'teki [a-z] "i" harfini kapsamaz, "yonetici" bile geçersiz sayılır.
export LC_ALL=C.UTF-8

readonly ZRAM_MIN_RAM_MIB=3500   # Bunun altı "düşük RAM" sayılır (4 GB'lık VDS zram alır)
readonly ZRAM_MAX_MIB=8192       # zram boyutu: RAM'in yarısı, en fazla 8 GiB
readonly SWAPFILE_MIN_MIB=2048   # swap dosyası: RAM kadar, en az 2 GiB
readonly SWAPFILE_PATH=/swapfile
readonly ZRAM_CONF=/etc/systemd/zram-generator.conf
readonly SYSCTL_CONF=/etc/sysctl.d/90-memory.conf
readonly AUTO_UPGRADES_CONF=/etc/apt/apt.conf.d/20auto-upgrades
readonly AUTO_REBOOT_CONF=/etc/apt/apt.conf.d/52provision-auto-reboot
readonly CLOUD_CONF_DIR=/etc/cloud/cloud.cfg.d
readonly CLOUD_HOSTS_TEMPLATE=/etc/cloud/templates/hosts.debian.tmpl
readonly TIMEZONE=Europe/Istanbul
readonly BASE_PACKAGES=(vim sudo fastfetch)
readonly VIM_PATH=/usr/bin/vim.basic
readonly EDITOR_PROFILE=/etc/profile.d/10-editor.sh

export DEBIAN_FRONTEND=noninteractive
readonly APT_OPTIONS=(-y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

log_step() { printf '==> %s\n' "$1"; }
exit_with_error() { printf 'Hata: %s\n' "$1" >&2; exit 1; }

# stdin'deki içeriği dosyaya yazar; dosya zaten aynıysa dokunmaz ve 1 döner.
write_file_if_changed() {
  local path=$1 temp_file
  temp_file=$(mktemp)
  cat > "$temp_file"
  if [[ -f "$path" ]] && cmp -s "$temp_file" "$path"; then
    rm -f "$temp_file"
    return 1
  fi
  install -m 644 "$temp_file" "$path"
  rm -f "$temp_file"
}

parse_arguments() {
  NEW_HOSTNAME="" AUTO_REBOOT=""
  while (( $# > 0 )); do
    case $1 in
      --hostname)
        NEW_HOSTNAME=${2:-}
        if ! [[ "$NEW_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ && "$NEW_HOSTNAME" == *[a-z]* ]]; then
          exit_with_error "Makine adı küçük harf, rakam ve - içerebilir; en az bir harf olmalı, - ile başlayıp bitemez."
        fi
        ;;
      --auto-reboot)
        AUTO_REBOOT=${2:-}
        [[ "$AUTO_REBOOT" =~ ^(off|([01][0-9]|2[0-3]):[0-5][0-9])$ ]] || exit_with_error "--auto-reboot için saat (ör. 04:00) ya da off ver."
        ;;
      *) exit_with_error "Bilinmeyen seçenek: $1" ;;
    esac
    shift 2
  done
}

check_environment() {
  (( EUID == 0 )) || exit_with_error "Root olarak çalıştır."
  [[ -r /etc/os-release ]] || exit_with_error "/etc/os-release okunamadı."
  local os_id
  # shellcheck source=/dev/null
  os_id=$(. /etc/os-release && printf '%s' "${ID:-}")
  [[ "$os_id" == debian ]] || exit_with_error "Sadece Debian destekleniyor (bulunan: ${os_id:-bilinmiyor})."
}

get_ram_mib() {
  awk '/^MemTotal:/ { printf "%d", $2 / 1024 }' /proc/meminfo
}

is_swapfile_active() {
  grep -q "^${SWAPFILE_PATH}[[:space:]]" /proc/swaps
}

apply_sysctl() {
  sysctl -q -p "$SYSCTL_CONF" >/dev/null
}

remove_swapfile() {
  if is_swapfile_active; then
    swapoff "$SWAPFILE_PATH"
  fi
  sed -i "\|^${SWAPFILE_PATH}[[:space:]]|d" /etc/fstab
  rm -f "$SWAPFILE_PATH"
}

remove_zram() {
  [[ -f "$ZRAM_CONF" ]] || return 0
  systemctl stop systemd-zram-setup@zram0.service 2>/dev/null || true
  rm -f "$ZRAM_CONF"
  systemctl daemon-reload
}

setup_zram() {
  log_step "RAM yeterli: zram swap kuruluyor (zstd, RAM'in yarısı, en fazla ${ZRAM_MAX_MIB} MiB)"
  remove_swapfile
  apt-get install "${APT_OPTIONS[@]}" systemd-zram-generator </dev/null

  if write_file_if_changed "$ZRAM_CONF" <<EOF
[zram0]
zram-size = min(ram / 2, ${ZRAM_MAX_MIB})
compression-algorithm = zstd
swap-priority = 100
EOF
  then
    systemctl daemon-reload
    systemctl restart systemd-zram-setup@zram0.service
  else
    systemctl start systemd-zram-setup@zram0.service
  fi

  # zram RAM'de durduğu için swap'a erken geçmek ucuzdur; page-cluster=0 tek sayfa okur.
  write_file_if_changed "$SYSCTL_CONF" <<'EOF' || true
vm.swappiness = 100
vm.page-cluster = 0
EOF
  apply_sysctl
}

create_swapfile() {
  local size_mib=$1 fs_type available_mib
  fs_type=$(stat -f -c %T /)
  [[ "$fs_type" != btrfs ]] || exit_with_error "Kök dosya sistemi btrfs; swap dosyası elle kurulmalı."

  available_mib=$(df --output=avail -BM / | tail -n 1 | tr -dc '0-9')
  (( available_mib > size_mib + 1024 )) || exit_with_error "Diskte ${size_mib} MiB swap için yer yok (boş: ${available_mib} MiB)."

  remove_swapfile
  if ! fallocate -l "${size_mib}M" "$SWAPFILE_PATH" 2>/dev/null; then
    dd if=/dev/zero of="$SWAPFILE_PATH" bs=1M count="$size_mib" status=none
  fi
  chmod 600 "$SWAPFILE_PATH"
  mkswap "$SWAPFILE_PATH" >/dev/null
  swapon "$SWAPFILE_PATH"
}

setup_swapfile() {
  local ram_mib=$1 size_mib current_mib=0
  size_mib=$(( ram_mib > SWAPFILE_MIN_MIB ? ram_mib : SWAPFILE_MIN_MIB ))
  log_step "RAM düşük: ${size_mib} MiB swap dosyası kuruluyor"
  remove_zram

  if [[ -f "$SWAPFILE_PATH" ]]; then
    current_mib=$(( $(stat -c %s "$SWAPFILE_PATH") / 1048576 ))
  fi
  if (( current_mib == size_mib )) && is_swapfile_active; then
    echo "    Swap dosyası zaten doğru boyutta, atlanıyor."
  else
    create_swapfile "$size_mib"
  fi

  if ! grep -q "^${SWAPFILE_PATH}[[:space:]]" /etc/fstab; then
    printf '%s none swap sw 0 0\n' "$SWAPFILE_PATH" >> /etc/fstab
  fi

  # Disk swap yavaş: sadece gerçekten gerektiğinde kullanılsın.
  write_file_if_changed "$SYSCTL_CONF" <<'EOF' || true
vm.swappiness = 10
EOF
  apply_sysctl
}

configure_memory() {
  local ram_mib
  ram_mib=$(get_ram_mib)
  log_step "Toplam RAM: ${ram_mib} MiB (zram eşiği: ${ZRAM_MIN_RAM_MIB} MiB)"
  if (( ram_mib >= ZRAM_MIN_RAM_MIB )); then
    setup_zram
  else
    setup_swapfile "$ram_mib"
  fi
}

set_server_hostname() {
  local current_name
  [[ -n "$NEW_HOSTNAME" ]] || return 0
  # cloud-init olan imajlarda ad, sağlayıcı panelindeki ada geri dönmesin.
  if [[ -d "$CLOUD_CONF_DIR" ]]; then
    write_file_if_changed "${CLOUD_CONF_DIR}/99-provision-hostname.cfg" <<<'preserve_hostname: true' || true
  fi
  # Ad zaten "sunucum" ya da "sunucum.ornek.com" ise dokunma.
  current_name=$(hostnamectl hostname --static)
  [[ "${current_name%%.*}" == "$NEW_HOSTNAME" ]] && return 0
  log_step "Makine adı '${NEW_HOSTNAME}' yapılıyor (önceki: ${current_name:-yok})"
  hostnamectl hostname "$NEW_HOSTNAME"
}

# Bazı sağlayıcı imajlarında /etc/hosts makine adını içermez; sudo her seferinde
# "unable to resolve host" der. Ad çözülemiyorsa Debian'ın 127.0.1.1 satırı eklenir.
add_hostname_to_hosts() {
  local full_name short_name entry
  full_name=$(hostname)
  if [[ ! "$full_name" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]]; then
    log_step "Makine adı beklenmedik karakterler içeriyor, /etc/hosts'a dokunulmadı"
    return 0
  fi
  getent hosts "$full_name" >/dev/null && return 0
  short_name=${full_name%%.*}
  entry="127.0.1.1 ${full_name}"
  [[ "$short_name" != "$full_name" ]] && entry+=" ${short_name}"
  log_step "Makine adı /etc/hosts'a ekleniyor (${full_name})"
  printf '%s\n' "$entry" >> /etc/hosts
  # cloud-init bazı sağlayıcılarda /etc/hosts'u her açılışta bu şablondan yeniden yazar.
  if [[ -f "$CLOUD_HOSTS_TEMPLATE" ]] && ! grep -qxF "$entry" "$CLOUD_HOSTS_TEMPLATE"; then
    printf '%s\n' "$entry" >> "$CLOUD_HOSTS_TEMPLATE"
  fi
}

update_package_lists() {
  log_step "Paket listesi güncelleniyor"
  apt-get update -q </dev/null
}

upgrade_packages() {
  log_step "Sistem güncelleniyor"
  apt-get full-upgrade "${APT_OPTIONS[@]}" </dev/null
  apt-get autoremove "${APT_OPTIONS[@]}" --purge </dev/null
}

install_base_tools() {
  log_step "Temel araçlar kuruluyor: ${BASE_PACKAGES[*]}"
  apt-get install "${APT_OPTIONS[@]}" "${BASE_PACKAGES[@]}" </dev/null
}

# nano kaldırılmaz; sadece hiçbir şey onu varsayılan olarak açmaz.
set_default_editor() {
  log_step "Varsayılan editör vim yapılıyor"
  update-alternatives --set editor "$VIM_PATH" >/dev/null
  write_file_if_changed "$EDITOR_PROFILE" <<'EOF' || true
export EDITOR=vim
export VISUAL=vim
EOF
  # sensible-editor (crontab -e vb.) root için de vim seçsin.
  printf 'SELECTED_EDITOR="%s"\n' "$VIM_PATH" > /root/.selected_editor
}

configure_security_updates() {
  log_step "Otomatik güvenlik güncellemeleri açılıyor"
  apt-get install "${APT_OPTIONS[@]}" unattended-upgrades </dev/null
  write_file_if_changed "$AUTO_UPGRADES_CONF" <<'EOF' || true
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
}

# Kapalıyken çekirdek yaması kurulur ama sunucu yeniden başlatılana kadar etkili olmaz.
configure_auto_reboot() {
  case $AUTO_REBOOT in
    "") return 0 ;;
    off)
      log_step "Otomatik yeniden başlatma kapalı"
      if [[ -f "$AUTO_REBOOT_CONF" ]]; then
        rm -f "$AUTO_REBOOT_CONF"
        # Açıkken planlanmış ve henüz olmamış yeniden başlatma da iptal edilir.
        shutdown -c
      fi
      ;;
    *)
      log_step "Otomatik yeniden başlatma açık: güncelleme gerektirirse saat ${AUTO_REBOOT}"
      write_file_if_changed "$AUTO_REBOOT_CONF" <<EOF || true
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "${AUTO_REBOOT}";
EOF
      ;;
  esac
}

set_timezone() {
  if [[ "$(timedatectl show -p Timezone --value)" != "$TIMEZONE" ]]; then
    log_step "Saat dilimi ${TIMEZONE} yapılıyor"
    timedatectl set-timezone "$TIMEZONE"
  fi
}

show_summary() {
  log_step "Özet"
  free -h
  swapon --show
  if [[ -f /var/run/reboot-required ]]; then
    echo "Not: güncellemeler yeniden başlatma istiyor. Uygun bir anda 'reboot' çalıştır."
  fi
}

main() {
  parse_arguments "$@"
  check_environment
  set_server_hostname
  add_hostname_to_hosts
  update_package_lists
  configure_memory
  # Yükseltmeden önce: "yeniden başlatma gerekli" işaretini çekirdek kurulurken bu paket koyar.
  configure_security_updates
  upgrade_packages
  install_base_tools
  set_default_editor
  configure_auto_reboot
  set_timezone
  show_summary
  echo "Bitti."
}

main "$@"
