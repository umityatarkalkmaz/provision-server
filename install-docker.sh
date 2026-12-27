#!/usr/bin/env bash
# install-docker.sh: Docker'ı resmi Docker apt deposundan kurar (Engine, CLI, containerd, Compose eklentisi)
# ve verilen kullanıcıyı docker grubuna ekler. Sunucuda root olarak çalışır. Tekrar çalıştırmak güvenlidir.
# Kullanım: install-docker.sh <kullanıcı>
set -euo pipefail

readonly DOCKER_REPO_URL=https://download.docker.com/linux/debian
readonly KEYRING_PATH=/etc/apt/keyrings/docker.asc
readonly SOURCES_PATH=/etc/apt/sources.list.d/docker.sources
# Docker'ın eski kurulum yönergelerindeki dosya; anahtarı yoksa apt update'i bozar.
readonly LEGACY_LIST_PATH=/etc/apt/sources.list.d/docker.list
# Docker'ın yayımladığı imza anahtarı parmak izi; indirilen anahtar bununla karşılaştırılır.
readonly DOCKER_KEY_FINGERPRINT=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
readonly DOCKER_PACKAGES=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
# Debian'ın kendi paketleri resmi paketlerle çakışır.
readonly CONFLICTING_PACKAGES=(docker.io docker-compose docker-doc podman-docker containerd runc)

export DEBIAN_FRONTEND=noninteractive
readonly APT_OPTIONS=(-y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

log_step() { printf '==> %s\n' "$1"; }
exit_with_error() { printf 'Hata: %s\n' "$1" >&2; exit 1; }

validate_arguments() {
  (( EUID == 0 )) || exit_with_error "Root olarak çalıştır."
  [[ $# -eq 1 ]] || exit_with_error "Kullanım: install-docker.sh <kullanıcı>"
  ADMIN_USER=$1
  [[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$ADMIN_USER" != root ]] \
    || exit_with_error "Kullanıcı adı geçersiz."
  id -u "$ADMIN_USER" >/dev/null 2>&1 || exit_with_error "'${ADMIN_USER}' kullanıcısı yok."
  [[ -r /etc/os-release ]] || exit_with_error "/etc/os-release okunamadı."
  # shellcheck source=/dev/null
  OS_CODENAME=$(. /etc/os-release && [[ "${ID:-}" == debian ]] && printf '%s' "${VERSION_CODENAME:-}") \
    || exit_with_error "Sadece Debian destekleniyor."
  [[ "$OS_CODENAME" =~ ^[a-z]+$ ]] || exit_with_error "Debian sürüm adı okunamadı."
}

remove_conflicting_packages() {
  local package
  local -a installed=()
  for package in "${CONFLICTING_PACKAGES[@]}"; do
    dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q 'install ok installed' && installed+=("$package")
  done
  (( ${#installed[@]} == 0 )) && return 0
  log_step "Çakışan paketler kaldırılıyor: ${installed[*]}"
  apt-get remove "${APT_OPTIONS[@]}" "${installed[@]}" </dev/null
}

# Elle yarım kalmış bir kurulumun docker.list dosyası .bak olarak kenara alınır, silinmez.
disable_legacy_docker_list() {
  [[ -f "$LEGACY_LIST_PATH" ]] || return 0
  grep -q 'download.docker.com' "$LEGACY_LIST_PATH" || return 0
  mv "$LEGACY_LIST_PATH" "${LEGACY_LIST_PATH}.bak"
  log_step "Eski ${LEGACY_LIST_PATH} dosyası ${LEGACY_LIST_PATH}.bak olarak kenara alındı"
}

# Bazı sağlayıcıların minimal Debian 13 imajında curl ve gnupg kurulu gelmez.
install_prerequisites() {
  apt-get update -q </dev/null
  apt-get install "${APT_OPTIONS[@]}" ca-certificates curl gnupg </dev/null
}

install_docker_key() {
  local temp_key fingerprint
  temp_key=$(mktemp)
  curl -fsSL --proto '=https' "${DOCKER_REPO_URL}/gpg" -o "$temp_key" \
    || { rm -f "$temp_key"; exit_with_error "Docker imza anahtarı indirilemedi."; }
  # Birincil anahtarın parmak izi: "pub" kaydından sonraki ilk "fpr" satırı.
  fingerprint=$(gpg --show-keys --with-colons "$temp_key" 2>/dev/null \
    | awk -F: '$1 == "pub" {take = 1} $1 == "fpr" && take {print $10; exit}')
  if [[ "$fingerprint" != "$DOCKER_KEY_FINGERPRINT" ]]; then
    rm -f "$temp_key"
    exit_with_error "Docker imza anahtarının parmak izi beklenenden farklı (${fingerprint:-boş}). Kurulum durduruldu."
  fi
  install -d -m 755 "$(dirname "$KEYRING_PATH")"
  install -m 644 "$temp_key" "$KEYRING_PATH"
  rm -f "$temp_key"
}

write_docker_sources() {
  local architecture
  architecture=$(dpkg --print-architecture)
  cat > "$SOURCES_PATH" <<SOURCES
Types: deb
URIs: ${DOCKER_REPO_URL}
Suites: ${OS_CODENAME}
Components: stable
Architectures: ${architecture}
Signed-By: ${KEYRING_PATH}
SOURCES
  chmod 644 "$SOURCES_PATH"
}

install_docker_packages() {
  [[ -s "$KEYRING_PATH" ]] || exit_with_error "${KEYRING_PATH} yok ya da boş; Docker deposu imzasız kalırdı. Kurulum durduruldu."
  log_step "Docker paketleri kuruluyor"
  apt-get update -q </dev/null
  apt-get install "${APT_OPTIONS[@]}" "${DOCKER_PACKAGES[@]}" </dev/null
  systemctl enable --now docker.service containerd.service
}

# docker grubu root'a denktir: bu grup üyesi sudo şifresi olmadan root yetkisi alabilir.
add_user_to_docker_group() {
  if id -nG "$ADMIN_USER" | tr ' ' '\n' | grep -qx docker; then
    return 0
  fi
  usermod -aG docker "$ADMIN_USER"
  log_step "'${ADMIN_USER}' docker grubuna eklendi; etkili olması için çıkıp tekrar gir"
}

show_summary() {
  docker --version
  docker compose version
}

main() {
  validate_arguments "$@"
  log_step "Docker kuruluyor (${OS_CODENAME})"
  disable_legacy_docker_list
  remove_conflicting_packages
  install_prerequisites
  install_docker_key
  write_docker_sources
  install_docker_packages
  add_user_to_docker_group
  show_summary
}

main "$@"
