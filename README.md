# Route Desk Server для Linux

Сервер Route Desk с HTTPS-панелью, подключением по коду и автозапуском через `systemd`. Проверено на Ubuntu 24.04 LTS без Docker.

## Установка

В `--panel-url` укажите адрес своей панели. В каталоге `--tls-dir` должны быть `cert.pem` с полной цепочкой сертификатов и `key.pem` с соответствующим ключом. Для частного центра сертификации можно дополнительно указать `--tls-ca /etc/route-desk/ca.pem`.

Выполните одну команду. Она скачает фиксированную версию 1.0.8 с GitHub и проверит SHA‑256 перед распаковкой и запуском установщика.

```bash
bash -s -- --panel-url https://vpn.example.com --tls-dir /srv/route-desk/tls <<'ROUTE_DESK'
set -euo pipefail
workdir=$(mktemp -d)
trap 'rm -rf -- "$workdir"' EXIT
cd "$workdir"
package=RouteDeskServer-Native-1.0.8
curl --fail --silent --show-error --location --retry 2 --connect-timeout 10 --max-time 120 \
  --proto '=https' --proto-redir '=https' -o "$package.tar.gz" \
  "https://github.com/Kelevra99/route-desk-server/releases/download/v1.0.8/$package.tar.gz"
printf '%s  %s\n' c97ca35b034ddbd6ca5a8b0aa27917d13e2151d64be439b44d134d60c846b8d5 "$package.tar.gz" | sha256sum -c -
tar -xzf "$package.tar.gz"
sudo bash "$package/install-native.sh" "$@"
ROUTE_DESK
```

Добавьте `--check` в первую строку перед `<<'ROUTE_DESK'`, чтобы выполнить только предварительную проверку. Если для работы панели нужны дополнительные пакеты, установщик покажет команду для их установки.

После установки войдите в панель как `admin` с выданным начальным паролем, смените его и создайте первый код подключения. Подробные параметры и команды обслуживания находятся в `README.md` внутри архива.
