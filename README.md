# provision-server

Yeni bir Debian 13 sunucusunu (VDS/VPS) tek seferde hazırlayan scriptler. Soruları cevaplarsın; anahtar, kullanıcı, SSH, güvenlik duvarı, güncellemeler ve istersen Docker kurulur. Aynı sunucuda tekrar çalıştırılabilir. Scriptlerin soruları ve mesajları Türkçedir.

Örneklerde kısa ad `sunucum`, yönetici kullanıcı `yonetici`; komutlarda kendi değerlerini yaz. Saat dilimi, editör ve aliaslar gibi hazır gelen tercihler için [Varsayılanları değiştirmek](#varsayılanları-değiştirmek) bölümüne bak.

| Script | Nerede çalışır | Ne yapar |
| --- | --- | --- |
| `provision-server.sh` | Kendi Linux bilgisayarında | SSH anahtarı, sudo yetkili yönetici kullanıcı, SSH sıkılaştırma (root girişi kapalı), güvenlik duvarı, `~/.ssh/config` kaydı. Sonunda istersen `post-install.sh`'yi çalıştırır ve aliasları kurar. |
| `harden-server.sh` | Sunucuda, root olarak | `provision-server.sh` bunu sunucuya kopyalayıp çalıştırır, elle çalıştırman gerekmez. Kullanıcıyı, SSH ayarını, güvenlik duvarını ve geri alma zamanlayıcısını kurar. |
| `install-docker.sh` | Sunucuda, root olarak (`sudo` ile) | İstersen Docker'ı resmi Docker deposundan kurar (Engine, CLI, containerd, Buildx, Compose) ve yönetici kullanıcıyı `docker` grubuna ekler. |
| `post-install.sh` | Sunucuda, root olarak (`sudo` ile) | Makine adı, sistem güncellemesi, RAM'e göre zram ya da swap dosyası, vim (varsayılan editör), sudo, fastfetch, otomatik güvenlik güncellemeleri, saat dilimi. |

## Kullanım sırası

1. Sağlayıcıdan sunucuyu al (root şifresiyle 22. porttan girilebilir olmalı).
2. Kendi bilgisayarında repoyu klonla ve ilk scripti çalıştır:

```bash
git clone https://github.com/umityatarkalkmaz/provision-server.git
cd provision-server
chmod +x provision-server.sh harden-server.sh install-docker.sh post-install.sh
./provision-server.sh
```

3. Script sonunda üç soru sorar:
   - "Kurulum sonrası script çalışsın mı?": `e` dersen `post-install.sh` sunucuya kopyalanır, çalıştırılır ve silinir. Önce bir soru daha gelir:
     - "Güncelleme gerektirirse sunucu gece kendiliğinden yeniden başlasın mı?": Varsayılan `h`. Gece kesilmesini istemediğin sunucuda (ör. oyun sunucusu) `h` bırak (aşağıda).
   - "Docker kurulsun mu?": `e` dersen `install-docker.sh` aynı şekilde çalıştırılır (aşağıda).
   - "Aliaslar kurulsun mu?": `e` dersen aliaslar [dotfiles](https://github.com/umityatarkalkmaz/dotfiles) reposundan kurulur (aşağıda).

`post-install.sh`'yi sonradan ayrıca çalıştırmak istersen iki yol var:

```bash
# Kendi bilgisayarından (sudo şifreni sorar)
scp post-install.sh sunucum: && ssh -t sunucum 'sudo bash ~/post-install.sh; rm ~/post-install.sh'

# Ya da sunucunun içindeyken
sudo bash post-install.sh
```

Seçenek vermezsen makine adına ve otomatik yeniden başlatma ayarına dokunmaz. İstersen ikisini de ver:

```bash
sudo bash post-install.sh --hostname sunucum --auto-reboot 04:00
sudo bash post-install.sh --auto-reboot off
```

## provision-server.sh

### Sorular

| Soru | Açıklama |
| --- | --- |
| Sunucu IP | IPv4 adresi |
| Kısa ad | Sonra `ssh <ad>` ile gireceğin isim. Anahtar `~/.ssh/<ad>_ed25519` olur. `post-install.sh` çalışırsa sunucunun makine adı da bu olur; makine adında geçersiz olanlar düzeltilir (`Web_1` → `web-1`). |
| Yönetici kullanıcı adı | Sunucuda açılacak sudo yetkili kullanıcı. Varsayılan bilgisayarındaki kullanıcı adın. Küçük harf, rakam, `_` ve `-`; `root` olamaz. |
| Şu anki SSH portu | Yeni sunucuda `22`. Daha önce kurulmuş bir sunucuda tekrar çalıştırıyorsan o anki port. |
| Yeni SSH portu | 1024-65535 arası, varsayılan `2222` |
| Ek TCP portları | Virgülle, boş geçilebilir |
| Ek UDP portları | Virgülle, boş geçilebilir |

### Örnek cevaplar

| Soru | Web sunucusu | Oyun sunucusu |
| --- | --- | --- |
| Kısa ad | `web` | `oyun` |
| Yönetici kullanıcı adı | `yonetici` | `yonetici` |
| Yeni SSH portu | `2222` (Enter) | `2222` (Enter) |
| Ek TCP portları | `80,443` | boş |
| Ek UDP portları | boş | `7777,7778,27015` |

Oyun portları oyuna göre değişir, sunucu yazılımının belgesine bak.

### Sorulan şifreler

Üç ayrı şifre var, karıştırmamak için script her soruda hangisi olduğunu yazar:

| Şifre | Ne | Ne zaman |
| --- | --- | --- |
| Anahtar şifresi (passphrase) | Anahtarı oluştururken istersen koyduğun şifre | Anahtar oluşurken, sonra script başında bir kez (ssh-agent'a yüklenir) |
| Root şifresi | Sağlayıcının verdiği sunucu şifresi | Sadece ilk kurulumda, anahtar root'a kopyalanırken |
| Sudo şifresi | Yönetici kullanıcı için yeni belirlediğin şifre | İlk kurulumda belirlenir, sonra `sudo` her istediğinde |

Anahtar şifresi yanlışsa script sunucuya hiç dokunmadan durur.

### Ne yapıyor

1. Bilgisayarında ed25519 anahtarı oluşturur (varsa yenisini yapmaz) ve `ssh-copy-id` ile root'a koyar. Root şifresini sadece burada bir kez girersin.
   - Anahtara şifre (passphrase) koyduysan script onu bir kez sorar ve `ssh-agent`'a yükler; sonraki adımlar tekrar sormaz. Çalışan bir agent yoksa sadece script için açılır ve script bitince kapanır.
   - Sunucuyu yeniden kurduysan `~/.ssh/known_hosts`'taki eski kayıt uyuşmaz. Script kaydı kendiliğinden silmez, durur ve silme komutunu gösterir (ör. `ssh-keygen -R '[1.2.3.4]:2222'`). Yeni port için eski kayıt varsa bunu sunucuya dokunmadan önce yakalar.
2. Sunucuda:
   - Yönetici kullanıcıyı açar, `sudo` grubuna ekler ve anahtarını onun `~/.ssh/authorized_keys` dosyasına koyar (klasör 700, dosya 600).
   - Kullanıcının şifresi yoksa senden bir kez ister (`passwd`). Bu şifre sadece `sudo` içindir, SSH girişi yine anahtarla. Şifre hiçbir yere yazılmaz.
   - SSH'ı yeni porta taşır, şifreyle girişi (soru-cevaplı `KbdInteractive` dahil) kapatır ve root girişini tamamen kapatır (`PermitRootLogin no`, `/etc/ssh/sshd_config.d/10-hardening.conf`). Ayarın gerçekten geçerli olduğunu `sshd -T` ile kontrol eder.
   - Kontrol başarısız olursa ya da script kontrol bitmeden kesilirse SSH'a ve güvenlik duvarına dokunmadan durur, önceki ayar dosyalarını geri koyar. İlk kurulumda önceki ayar olmadığı için SSH dosyasını siler.
   - nftables ile kendi tablosunu (`inet host_filter`) kurar: gelen her şey kapalı, sadece SSH portu, verdiğin portlar, ping ve kurulu bağlantılar açık.
   - `flush ruleset` kullanmaz ve nftables servisi durdurulunca sadece kendi tablosunu siler. Böylece Docker'ın kuralları bozulmaz.
3. Yeni portla yönetici kullanıcı olarak girebildiğini doğrular, `~/.ssh/config`'e `Host <ad>` bloğu (`User <kullanıcı>`) ekler. Aynı isimde blok varsa dokunmaz, uyarır.

### Neden sudo şifre soruyor

Anahtarın çalınsa bile tek başına root yetkisi vermesin diye. Anahtar sunucuya girmeye yeter, root işleri için ayrıca şifren gerekir. Tek istisna `/etc/sudoers.d/90-provision-rollback`: kullanıcı sadece `systemctl stop harden-rollback.timer` komutunu şifresiz çalıştırabilir. Script geri alma zamanlayıcısını kendiliğinden iptal edebilsin diye bu kadar dar tutuldu.

Şifresiz sudo istersen sunucuda:

```bash
sudo visudo -f /etc/sudoers.d/90-admin-nopasswd
```

ve içine `yonetici ALL=(ALL) NOPASSWD: ALL` yaz. Önerilmez.

### Kilitlenmeye karşı geri alma

Sunucu ayarları değiştirdikten sonra 180 saniyelik bir geri alma zamanlayıcısı kurulur. Script yeni portla yönetici kullanıcı olarak girip zamanlayıcıyı `sudo` ile iptal eder. Giremezse sunucu 3 dakika sonra kendiliğinden script başlamadan önceki haline döner ve SSH'ı yeniden başlatır:

| | SSH | Güvenlik duvarı | Nasıl girersin |
| --- | --- | --- | --- |
| İlk kurulum | Debian varsayılanı: sıkılaştırma dosyası silinir, root ve şifreyle giriş geri açılır | Kaldırılır | 22. porttan root olarak anahtarla (`ssh -i ~/.ssh/<ad>_ed25519 root@<ip>`) |
| Daha önce kurulmuş sunucu | Önceki ayar, önceki port | Önceki kurallar | Her zamanki gibi (`ssh <ad>`) |

Yönetici kullanıcı silinmez. Önceki güvenlik duvarı kuralları yüklenemezse duvar kaldırılır ki dışarıda kalma; SSH yine sıkılaştırılmış kalır.

Süre dolmadan script tekrar çalıştırılırsa durur ve beklemeni ister: henüz doğrulanmamış ayar, geri dönülecek ayar olarak saklanmasın.

### Sonradan port açmak

Scripti aynı kısa adla ve aynı kullanıcı adıyla tekrar çalıştır: "Şu anki SSH portu"na mevcut portu (ör. `2222`), "Yeni SSH portu"na da aynı portu ver, port listelerini güncel haliyle yaz. Root girişi kapalı olduğu için script yönetici kullanıcıyla bağlanır ve `sudo` şifreni sorar. Geri alma güvencesi yine çalışır: giriş doğrulanmazsa önceki port ve kurallar geri gelir.

### Docker

`install-docker.sh` Docker'ı Debian'ın kendi paketinden değil, Docker'ın resmi apt deposundan kurar:

- Eksikse `curl`, `ca-certificates` ve `gnupg` kurulur (bazı sağlayıcıların Debian 13 imajında `curl` yok).
- Docker'ın imza anahtarı indirilir ve parmak izi Docker'ın yayımladığıyla karşılaştırılır. Uyuşmazsa ya da anahtar dosyası oluşmazsa kurulum durur.
- Depo `/etc/apt/sources.list.d/docker.sources` dosyasına yazılır. Elle yarım bırakılmış eski `docker.list` varsa silinmez, `.bak` olarak kenara alınır.
- Çakışan Debian paketleri (`docker.io`, `podman-docker` vb.) kuruluysa kaldırılır.
- Yönetici kullanıcı `docker` grubuna eklenir. Etkili olması için sunucudan çıkıp tekrar girmen gerekir.

Tekrar çalıştırmak güvenlidir. Sonradan ayrıca çalıştırmak için:

```bash
scp install-docker.sh sunucum: && ssh -t sunucum 'sudo bash ~/install-docker.sh yonetici; rm ~/install-docker.sh'
```

`docker` grubu root'a denktir: bu gruptaki kullanıcı sudo şifresi olmadan bir container üzerinden root yetkisi alabilir. Anahtarın çalınırsa bu, sudo şifresinin sağladığı korumayı aşar. İstemezsen grubu kaldırıp her komutta `sudo docker` kullanabilirsin:

```bash
sudo gpasswd -d yonetici docker
```

Docker'da `-p 7777:7777/udp` gibi yayınlanan portlar bu güvenlik duvarının `input` zincirinden geçmez; Docker kendi kurallarıyla açar. Yani yayınladığın her port dışarıya açık olur. Container `network_mode: host` ile çalışıyorsa portları scriptte vermen gerekir.

## post-install.sh

Tekrar çalıştırmak güvenlidir: aynı ayar zaten varsa dokunmaz.

### Bellek: zram mı swap dosyası mı

| Toplam RAM | Kurulan | Boyut | swappiness |
| --- | --- | --- | --- |
| 3500 MiB ve üstü (4 GB'lık VDS dahil) | zram (zstd, `systemd-zram-generator`) | RAM'in yarısı, en fazla 8 GiB | 100 |
| 3500 MiB altı | `/swapfile` disk swap | RAM kadar, en az 2 GiB | 10 |

Neden böyle: RAM boldaysa sıkıştırılmış RAM swap'ı (zram) diskten çok daha hızlıdır. RAM azsa zram'ın kendisi de RAM yediği için gerçek ek alan veren disk swap'ı daha güvenlidir.

Örnek: 12 GB RAM'li sunucu yaklaşık 5,9 GiB zram alır. zstd veriyi genelde 2-3 kat sıkıştırdığı için zram dolduğunda bile kapladığı gerçek RAM bunun altında kalır.

RAM değişip script tekrar çalışırsa yöntem de değişir: eski zram ya da swap dosyası kaldırılır, yenisi kurulur.

Eşik ve boyutlar scriptin başındaki sabitlerde; değiştirmek için:

```bash
vim post-install.sh
```

### Diğer adımlar

- `vim`, `sudo` ve `fastfetch` kurulur. `fastfetch` varsayılan aliaslardaki `cls` için gerekli. Yine oradaki `up` `sudo` kullandığı için şifreni sorar.
- Varsayılan editör vim olur: `editor` alternatifi `vim.basic`'e ayarlanır, `/etc/profile.d/10-editor.sh` ile tüm kullanıcılarda `EDITOR` ve `VISUAL` vim olur, root için `/root/.selected_editor` da yazılır. nano silinmez ama hiçbir şey onu varsayılan olarak açmaz.
- `apt-get update`, `full-upgrade`, `autoremove` (mevcut ayar dosyaları korunur).
- `unattended-upgrades` kurulur ve açılır: Debian güvenlik güncellemeleri her gün kendiliğinden gelir. Otomatik yeniden başlatma varsayılan olarak kapalıdır (aşağıda).
- Saat dilimi varsayılan olarak `Europe/Istanbul` yapılır (değiştirmek için aşağıya bak).
- `--hostname` verildiyse makine adı ayarlanır. Ad zaten `sunucum` ya da `sunucum.ornek.com` ise dokunulmaz. cloud-init olan imajlarda adın sağlayıcı panelindekine geri dönmemesi için `/etc/cloud/cloud.cfg.d/99-provision-hostname.cfg` yazılır.
- Makine adı `/etc/hosts`'ta yoksa `127.0.1.1` satırı eklenir. Yoksa `sudo` her seferinde "unable to resolve host" uyarısı verir (bazı sağlayıcıların Debian imajında böyle). cloud-init `/etc/hosts`'u açılışta yeniden yazabildiği için satır onun şablonuna da eklenir.
- Sonunda `free -h` ve `swapon --show` özetini gösterir. Güncellemeler yeniden başlatma isterse haber verir, script kendisi yeniden başlatmaz.

### Gece yeniden başlatma

Çekirdek yaması kurulsa bile sunucu yeniden başlayana kadar etkili olmaz. Soruya `e` dersen `/etc/apt/apt.conf.d/52provision-auto-reboot` yazılır: günlük güncelleme sabah çalışır, yeniden başlatma gerekiyorsa bir sonraki 04:00'e planlanır. Gerekmiyorsa sunucu yeniden başlamaz. O saatte SSH'la bağlı olman yeniden başlatmayı durdurmaz.

- Kesinti istemediğin sunucuda (ör. oyuncuları düşüreceği için oyun sunucusunda) kapalı bırak ve boş bir anda `sudo reboot` çalıştır.
- Scripti tekrar çalıştırıp `h` dersen (Enter da `h` sayılır) önceki `e` geri alınır, planlanmış yeniden başlatma varsa iptal edilir.
- Bekleyen bir yeniden başlatma var mı: `ls /var/run/reboot-required; shutdown --show`
- Saat `provision-server.sh` başındaki `AUTO_REBOOT_TIME` sabitinde.

### Kurulumu kontrol etmek

Sunucuya `ssh <ad>` ile girip:

```bash
whoami; sudo sshd -T | grep -E '^(port|permitrootlogin|passwordauthentication|kbdinteractiveauthentication) '; hostnamectl hostname; systemctl is-active harden-rollback.timer; sudo swapon --show; editor --version | head -1
```

Beklenen: kendi kullanıcı adın, verdiğin port, `permitrootlogin no`, `passwordauthentication no`, `kbdinteractiveauthentication no`, makine adı, zamanlayıcı `inactive`, zram ya da swap satırı ve vim. `swapon` normal kullanıcının PATH'inde olmadığı için `sudo` ile çalışır.

## Varsayılanları değiştirmek

Bu tercihler reponun sahibine göre ayarlı. Scriptleri çalıştırmadan önce klonladığın dosyada değiştir (ör. `vim post-install.sh`):

| Ne | Varsayılan | Nerede |
| --- | --- | --- |
| Saat dilimi | `Europe/Istanbul` | `post-install.sh`, `TIMEZONE` |
| Kurulan paketler | `vim`, `sudo`, `fastfetch` | `post-install.sh`, `BASE_PACKAGES`. Paket ekleyebilirsin; `vim`'i çıkarma, varsayılan editör adımı onu kullanır. |
| Gece yeniden başlatma saati | `04:00` | `provision-server.sh`, `AUTO_REBOOT_TIME` |
| Geri alma süresi | 180 saniye | `provision-server.sh`, `ROLLBACK_SECONDS` |
| Alias reposu | reponun sahibinin dotfiles'ı | `DOTFILES_REPO` değişkeni (aşağıda), dosyayı değiştirmek gerekmez |

## Aliaslar (dotfiles)

İstemiyorsan "Aliaslar kurulsun mu?" sorusuna `h` de. Varsayılan aliaslar ayrı [dotfiles](https://github.com/umityatarkalkmaz/dotfiles) reposunda durur. `provision-server.sh` repoyu kendi bilgisayarında `git clone` eder ve `.git` klasörü olmadan SSH üzerinden yönetici kullanıcının `~/.dotfiles` klasörüne kopyalayıp oradaki `install.sh`'yi çalıştırır. Sunucuya hiçbir GitHub anahtarı ya da token gitmez.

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

- Scriptler `bash -n` ile temiz. `shellcheck`'in yeni sürümü `| grep -q` kullanan dört eski satırda SC2337 uyarısı verir, başka bulgu yok.
- Şifreli anahtarın agent'a bir kez yüklenmesi ve known_hosts'taki eski kaydın yakalanması (düz ve hash'li kayıtla) yerel olarak denendi.
- `install-docker.sh`: anahtar parmak izi kontrolü Docker'ın gerçek anahtarıyla denendi; kurulumun kendisi henüz gerçek sunucuda çalıştırılmadı.
- IP, port ve kullanıcı adı doğrulamaları (enjeksiyon denemeleri dahil), sudoers kuralı (`visudo -c`), port listesi birleştirme, nftables kural dosyası (`nft -c`) ve "dosya değiştiyse yaz" mantığı ayrı ayrı denendi.
- Aliasların indirilip `tar` ile aktarılıp kurulması, SSH yerine yerel kabukla denendi.
- Kullanıcı açma, `passwd` adımı, sudo ile geri alma iptali, root girişi kapalıyken tekrar çalıştırma, makine adı ve gece yeniden başlatmanın açılıp kapanması systemd çalışan bir Ubuntu 26.04 konteynerinde baştan sona denendi (Debian paket deposuna erişim olmadığı için Debian yerine). Bellek ve Docker adımları bu denemede atlandı.
- Kurulu sunucuda SSH kontrolünün başarısız olması aynı konteynerde denendi: önceki ayar bayt bayt ve izinleriyle geri geldi, SSH yeniden başlatılınca eski porttan girilebildi. Kontrol sırasında bağlantının kopması ve Ctrl+C de denendi.
- Geri alma zamanlayıcısı aynı konteynerde gerçekten beklenerek denendi: ilk kurulumda Debian varsayılanına, kurulu sunucuda (port değişikliği dahil) önceki SSH ve güvenlik duvarı ayarına döndü, başka nftables tablolarına dokunmadı.
- `cloud-init` ile açılışta makine adının ve `/etc/hosts` satırının, sağlayıcı panelinde ad değişse bile korunduğu denendi (NoCloud ile).
- Gerçek bir Debian 13 sunucusunda uçtan uca henüz çalıştırılmadı. İlk kullanımı geri alma güvencesi açıkken yap ve sağlayıcının web konsolunu yedek olarak açık tut.

## Lisans

[MIT](LICENSE). Kullanabilir, değiştirebilir ve dağıtabilirsin; telif satırını ve lisans metnini koru. Garanti verilmez.
