# provision-server

Yeni Debian 13 VDS'leri tek seferde hazırlamak için scriptler. Her yeni sunucuda tekrar kullanılır; yeni işler için yeni scriptler buraya eklenir.

| Script | Nerede çalışır | Ne yapar |
| --- | --- | --- |
| `provision-server.sh` | Kendi Linux bilgisayarında | SSH anahtarı, SSH sıkılaştırma, güvenlik duvarı, `~/.ssh/config` kaydı. Sonunda istersen `post-install.sh`'yi çalıştırır ve aliasları kurar. |
| `post-install.sh` | Sunucuda, root olarak | Sistem güncellemesi, RAM'e göre zram ya da swap dosyası, vim (varsayılan editör), sudo, fastfetch, otomatik güvenlik güncellemeleri, saat dilimi. |

## Kullanım sırası

1. Sağlayıcıdan sunucuyu al (root şifresiyle 22. porttan girilebilir olmalı).
2. Kendi bilgisayarında repoyu klonla ve ilk scripti çalıştır:

```bash
git clone https://github.com/umityatarkalkmaz/provision-server.git
cd provision-server
chmod +x provision-server.sh post-install.sh
./provision-server.sh
```

3. Script sonunda iki soru sorar:
   - "Kurulum sonrası script çalışsın mı?": `e` dersen `post-install.sh` sunucuya kopyalanır, çalıştırılır ve silinir.
   - "Aliaslar kurulsun mu?": `e` dersen aliaslar [dotfiles](https://github.com/umityatarkalkmaz/dotfiles) reposundan kurulur (aşağıda).

`post-install.sh`'yi sonradan ayrıca çalıştırmak istersen iki yol var:

```bash
# Kendi bilgisayarından
scp post-install.sh conan:/root/ && ssh conan 'bash /root/post-install.sh && rm /root/post-install.sh'

# Ya da sunucunun içindeyken
bash post-install.sh
```

## provision-server.sh

### Sorular

| Soru | Açıklama |
| --- | --- |
| Sunucu IP | IPv4 adresi |
| Kısa ad | Sonra `ssh <ad>` ile gireceğin isim. Anahtar `~/.ssh/<ad>_ed25519` olur. |
| Şu anki SSH portu | Yeni sunucuda `22`. Daha önce kurulmuş bir sunucuda tekrar çalıştırıyorsan o anki port. |
| Yeni SSH portu | 1024-65535 arası, varsayılan `2222` |
| Ek TCP portları | Virgülle, boş geçilebilir |
| Ek UDP portları | Virgülle, boş geçilebilir |

### Conan Exiles sunucusu için örnek cevaplar

| Soru | Cevap |
| --- | --- |
| Kısa ad | `conan` |
| Yeni SSH portu | `2222` (Enter) |
| Ek TCP portları | boş |
| Ek UDP portları | `7777,7778,27015` |

### Ne yapıyor

1. Bilgisayarında ed25519 anahtarı oluşturur (varsa yenisini yapmaz) ve `ssh-copy-id` ile sunucuya koyar. Root şifresini sadece burada bir kez girersin.
2. Sunucuda:
   - SSH'ı yeni porta taşır, şifreyle girişi kapatır, root'a sadece anahtarla izin verir (`/etc/ssh/sshd_config.d/10-hardening.conf`). Ayarın gerçekten geçerli olduğunu `sshd -T` ile kontrol eder.
   - nftables ile kendi tablosunu (`inet host_filter`) kurar: gelen her şey kapalı, sadece SSH portu, verdiğin portlar, ping ve kurulu bağlantılar açık.
   - `flush ruleset` kullanmaz ve nftables servisi durdurulunca sadece kendi tablosunu siler. Böylece Docker'ın kuralları bozulmaz.
3. Yeni portla anahtarla girebildiğini doğrular, `~/.ssh/config`'e `Host <ad>` bloğu ekler. Aynı isimde blok varsa dokunmaz, uyarır.

### Kilitlenmeye karşı geri alma

Sunucu ayarları değiştirdikten sonra 180 saniyelik bir geri alma zamanlayıcısı kurulur. Script yeni portla anahtarla girebilirse zamanlayıcıyı iptal eder. Giremezse sunucu 3 dakika sonra kendiliğinden:

- SSH sıkılaştırma dosyasını siler,
- güvenlik duvarı tablosunu kaldırır,
- SSH'ı yeniden başlatır.

Sonra eskisi gibi şifreyle 22'den girebilirsin.

### Sonradan port açmak

Scripti aynı kısa adla tekrar çalıştır: "Şu anki SSH portu"na mevcut portu (ör. `2222`), "Yeni SSH portu"na da aynı portu ver, port listelerini güncel haliyle yaz. Geri alma güvencesi yine çalışır.

### Docker notu

Docker'da `-p 7777:7777/udp` gibi yayınlanan portlar bu güvenlik duvarının `input` zincirinden geçmez; Docker kendi kurallarıyla açar. Yani yayınladığın her port dışarıya açık olur. Container `network_mode: host` ile çalışıyorsa portları scriptte vermen gerekir.

## post-install.sh

Tekrar çalıştırmak güvenlidir: aynı ayar zaten varsa dokunmaz.

### Bellek: zram mı swap dosyası mı

| Toplam RAM | Kurulan | Boyut | swappiness |
| --- | --- | --- | --- |
| 3500 MiB ve üstü (4 GB'lık VDS dahil) | zram (zstd, `systemd-zram-generator`) | RAM'in yarısı, en fazla 8 GiB | 100 |
| 3500 MiB altı | `/swapfile` disk swap | RAM kadar, en az 2 GiB | 10 |

Neden böyle: RAM boldaysa sıkıştırılmış RAM swap'ı (zram) diskten çok daha hızlıdır. RAM azsa zram'ın kendisi de RAM yediği için gerçek ek alan veren disk swap'ı daha güvenlidir.

Örnek: 12 GB'lık Conan sunucusu yaklaşık 5,9 GiB zram alır. zstd ile genelde 2-3 kat sıkıştığı için bu, daha önce önerilen 4 GB swap'tan fazla pay bırakır.

RAM değişip script tekrar çalışırsa yöntem de değişir: eski zram ya da swap dosyası kaldırılır, yenisi kurulur.

Eşik ve boyutlar scriptin başındaki sabitlerde; değiştirmek için:

```bash
vim post-install.sh
```

### Diğer adımlar

- `vim`, `sudo` ve `fastfetch` kurulur. `sudo` aliaslardaki `up` için, `fastfetch` de `cls` için gerekli; root olarak `sudo` şifre sormaz.
- Varsayılan editör vim olur: `editor` alternatifi `vim.basic`'e ayarlanır, `/etc/profile.d/10-editor.sh` ile `EDITOR` ve `VISUAL` vim olur, `crontab -e` gibi komutlar için `/root/.selected_editor` yazılır. nano silinmez ama hiçbir şey onu varsayılan olarak açmaz.

- `apt-get update`, `full-upgrade`, `autoremove` (mevcut ayar dosyaları korunur).
- `unattended-upgrades` kurulur ve açılır: Debian güvenlik güncellemeleri her gün kendiliğinden gelir. Otomatik yeniden başlatma yok.
- Saat dilimi `Europe/Istanbul` yapılır.
- Sonunda `free -h` ve `swapon --show` özetini gösterir. Güncellemeler yeniden başlatma isterse haber verir, kendisi yeniden başlatmaz.

## Aliaslar (dotfiles)

Aliaslar ayrı [dotfiles](https://github.com/umityatarkalkmaz/dotfiles) reposunda durur. `provision-server.sh` repoyu kendi bilgisayarında `git clone` eder ve `.git` klasörü olmadan SSH üzerinden sunucunun `/root/.dotfiles` klasörüne kopyalayıp oradaki `install.sh`'yi çalıştırır. Sunucuya hiçbir GitHub anahtarı ya da token gitmez.

Varsayılan adres `https://github.com/umityatarkalkmaz/dotfiles.git`. Kendi aliaslarını kullanmak istersen kendi dotfiles reponu ver; repo `install.sh` ile kurulabilir olmalı:

```bash
DOTFILES_REPO=https://github.com/<kullanıcı>/dotfiles.git ./provision-server.sh
```

İndirme başarısız olursa script uyarı verip aliasları atlar, sunucu kurulumu bozulmaz.

## Gereksinimler

- Bilgisayarında: bash, OpenSSH istemcisi (`ssh`, `ssh-keygen`, `ssh-copy-id`), `git`, `tar`.
- Sunucuda: Debian 13 (trixie). `post-install.sh` Debian dışında çalışmayı reddeder.
- Kök dosya sistemi btrfs ise swap dosyası adımı durur; elle kurulmalı.

## Test durumu

- İki script de `bash -n` ve `shellcheck` ile temiz.
- IP ve port doğrulamaları, port listesi birleştirme, nftables kural dosyası (`nft -c`) ve "dosya değiştiyse yaz" mantığı ayrı ayrı denendi.
- Aliasların indirilip `tar` ile aktarılıp kurulması, SSH yerine yerel kabukla denendi.
- Gerçek bir sunucuda uçtan uca henüz çalıştırılmadı. İlk kullanımı geri alma güvencesi açıkken yap ve sağlayıcının web konsolunu yedek olarak açık tut.
