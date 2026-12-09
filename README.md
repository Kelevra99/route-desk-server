# Route Desk Server для Linux

Сервер Route Desk с HTTPS-панелью, подключением по коду и автозапуском через `systemd`. Проверено на Ubuntu 24.04 LTS без Docker.

## Установка

В `--panel-url` укажите адрес своей панели. В каталоге `--tls-dir` должны быть `cert.pem` с полной цепочкой сертификатов и `key.pem` с соответствующим ключом. Для частного центра сертификации можно дополнительно указать `--tls-ca /etc/route-desk/ca.pem`.

Выполните одну команду. Она скачает фиксированную версию 1.0.9 с GitHub и проверит SHA‑256 перед распаковкой и запуском установщика. На Debian и Ubuntu установщик сам получает недостающие пакеты из настроенных репозиториев APT и включает автозапуск службы.

```bash
bash -s -- --panel-url https://vpn.example.com --tls-dir /srv/route-desk/tls <<'ROUTE_DESK'
set -euo pipefail
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
cd "$workdir"
package=RouteDeskServer-Native-1.0.9
curl --fail --silent --show-error --location --retry 2 --connect-timeout 10 --max-time 120 \
  --proto '=https' --proto-redir '=https' -o "$package.tar.gz" \
  "https://github.com/Kelevra99/route-desk-server/releases/download/v1.0.9/$package.tar.gz"
printf '%s  %s\n' 63ad24e692f166a519cb889b23360fe0e1e8826f69134ca803e3d450dc9ac1dd "$package.tar.gz" | sha256sum -c -
tar -xzf "$package.tar.gz"
sudo bash "$package/install-native.sh" "$@"
ROUTE_DESK
```

Добавьте `--check` в первую строку перед `<<'ROUTE_DESK'`, чтобы проверить зависимости, TLS и порты без установки и запуска службы. На чистом сервере этот режим перечислит недостающие пакеты.

После установки войдите в панель как `admin` с выданным начальным паролем, смените его и создайте первый код подключения. Подробные параметры и команды обслуживания находятся в `README.md` внутри архива.
