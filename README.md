# Route Desk Server для Linux

Сервер Route Desk с HTTPS-панелью, подключением по коду и автозапуском через `systemd`. Проверено на Ubuntu 24.04 LTS без Docker.

## Установка

Вставьте команду целиком в терминал Linux-сервера. Она проверит SHA‑256 архива и запустит мастер на русском языке. Мастер спросит домен или публичный IPv4, порты панели и WireGuard, затем предложит выпустить сертификат Let’s Encrypt или использовать готовый.

```bash
bash -s <<'ROUTE_DESK'
set -euo pipefail
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
cd "$workdir"
package=RouteDeskServer-Native-1.0.10
curl --fail --silent --show-error --location --retry 2 --connect-timeout 10 --max-time 120 \
  --proto '=https' --proto-redir '=https' -o "$package.tar.gz" \
  "https://github.com/Kelevra99/route-desk-server/releases/download/v1.0.10/$package.tar.gz"
printf '%s  %s\n' 7a7e476f6e48ea1e348299ef37a1f9569fdb87afc077a6d185480def3ca2d51c "$package.tar.gz" | sha256sum -c -
tar -xzf "$package.tar.gz"
sudo bash "$package/setup-native.sh"
ROUTE_DESK
```

Для выпуска и продления Let’s Encrypt нужен доступ из интернета к TCP 80. Для домена также нужна DNS-запись на адрес сервера. Если порт 80 занят веб-сервером, мастер предложит использовать каталог сайта для проверки. При наличии своего сертификата выберите второй вариант.

Мастер установит недостающие пакеты, включит автозапуск панели и покажет адрес и исходный пароль `admin`. После входа смените пароль и создайте код подключения. Для установки с готовыми параметрами и проверки `--check` используйте `install-native.sh` из архива.
