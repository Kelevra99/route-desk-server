#!/usr/bin/env bash
set -euo pipefail

route_desk_install() {
    local mode=${1:---install}
    local -a elevate=()
    if (( $# > 1 )) || [[ $mode != --install && $mode != --check ]]; then
        printf '%s\n' 'Запустите без параметров для установки или с --check для проверки.' >&2
        return 2
    fi
    if [[ $mode == --install && $EUID != 0 ]]; then
        command -v sudo >/dev/null || { echo 'Войдите как root или установите sudo.' >&2; return 1; }
        elevate=(sudo)
    fi
    if ! command -v python3 >/dev/null || ! command -v openssl >/dev/null || [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
        if [[ $mode == --check ]] || ! command -v apt-get >/dev/null; then
            echo 'Для проверки необходимы python3, openssl и ca-certificates.' >&2
            return 1
        fi
        "${elevate[@]}" apt-get update </dev/null
        "${elevate[@]}" apt-get install -y --no-install-recommends python3 openssl ca-certificates </dev/null
    fi
    "${elevate[@]}" python3 -IB - "$mode" <<'ROUTE_DESK_PYTHON'
"""Shared by the console installer and the systemd update service."""
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from time import time_ns
from urllib.request import Request, urlopen


ROOT = "https://github.com/Kelevra99/route-desk-server/releases/"
LIVE = Path("/opt/route-desk-native")
SERVICE = "route-desk-native.service"
META = "github-release.json"
APP = ("admin.py", "panel.py", "start.py", "store.py", "wireguard.py", "windows_setup.py", "github_update.py", META)
DAITA_APP = ("gotatun-linux", "gotatun-LICENSE", "gotatun-LICENSE-CLOUDFLARE")
PUBLIC_KEY = b"""-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAxN9r4V7jTjuscfDIatqX
D/Xa69LBm6SxCQlETqAHP9djD7KUr5cv1rjZEuesi7ndpV0D9PwGfeu6/x8hc7Dx
MpOna7w9BCtGpD/L+ngqSWwU4NXngcv+jfElLjl2m/uAXTELoZNAEDP2tHPBNyBf
FW5SiXRIyqKWaK2gLEe83xYzcSLcgXm3N0JzCV9ZOnXeBN5EUv/arOf1xDVIpGg1
n6Y9/6H34Yyfuqwc8TqwwWTbaqONzvB1UFUl/wEhtUGXHxp+R2cmiQWwX5YlHSlg
nIGaFXFHgV5k+pbfZlwB2Iwbrt96mlKou82ugz9NtpNevT8LvxeDqZG16/O1JIhC
RAjqGTKR5z9cHYBwgbjrJRrmsK3aB8QNz6mIpQ2f5v8FJnFrMA/+9UHqZengY/2t
bLEuNmIpDfuwTb1QzjBXFCAiyxO6Vc9D04qv8/sc06MOC9FUW4V+2UdQq8deSaz5
B/wTVj/2JCBnZFP9ZNut7ZH2qUupdvplmufih5E+cPYVAgMBAAE=
-----END PUBLIC KEY-----
"""


def fetch(path, limit, *, timeout=35):
    if path == "latest/download/route-desk.json":
        # GitHub can briefly keep the previous release redirect after publishing.
        path += f"?rd_check={time_ns()}"
    with urlopen(Request(ROOT + path, headers={"User-Agent": "RouteDesk-Installer/1"}), timeout=timeout) as response:
        data = response.read(limit + 1)
        if not response.geturl().startswith("https://") or not data or len(data) > limit:
            raise ValueError("Некорректный ответ GitHub")
        return data


def version(value):
    if not re.fullmatch(r"(0|[1-9][0-9]{0,3})(\.(0|[1-9][0-9]{0,3})){2}", value):
        raise ValueError("Некорректная версия")
    return tuple(map(int, value.split(".")))


def verify(document, directory):
    envelope = json.loads(document)
    payload = base64.b64decode(envelope["Payload"], validate=True)
    key, signature = directory / "key.pem", directory / "signature.bin"
    key.write_bytes(PUBLIC_KEY)
    signature.write_bytes(base64.b64decode(envelope["Signature"], validate=True))
    result = subprocess.run(["openssl", "dgst", "-sha256", "-verify", key, "-signature", signature],
                            input=payload, capture_output=True, timeout=10)
    if result.returncode:
        raise ValueError("Подпись релиза Route Desk недействительна")
    info = json.loads(payload)
    if info["Product"] != "RouteDesk-GitHub-v1":
        raise ValueError("Неверный тип релиза")
    for field in ("WindowsSha256", "ServerSha256"):
        if not re.fullmatch("[a-f0-9]{64}", info[field]):
            raise ValueError("Некорректная контрольная сумма")
    version(info["Version"])
    version(info["WindowsVersion"])
    return info


def unpack(info, directory):
    tag = info["Version"]
    name = f"RouteDeskServer-Native-{tag}"
    data = fetch(f"download/v{tag}/{name}.tar.gz", 8 * 1024 * 1024)
    if hashlib.sha256(data).hexdigest() != info["ServerSha256"]:
        raise ValueError("Контрольная сумма серверного архива не совпала")
    archive = directory / "package.tar.gz"
    archive.write_bytes(data)
    package = directory / name
    package.mkdir()
    with tarfile.open(archive, "r:gz") as tar:
        total = 0
        for member in tar:
            if member.isdir() and member.name.rstrip("/") == name:
                continue
            leaf = Path(member.name).name
            total += member.size
            if (not member.isfile() or member.name != f"{name}/{leaf}" or
                    not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]+", leaf) or total > 16 * 1024 * 1024):
                raise ValueError("Некорректная структура архива")
            with tar.extractfile(member) as src, (package / leaf).open("xb") as dst:
                shutil.copyfileobj(src, dst)
    metadata = json.loads((package / META).read_bytes())
    if any(metadata[key] != info[key] for key in ("Version", "WindowsVersion", "WindowsSha256")):
        raise ValueError("Версии сервера и Windows не согласованы")
    for filename in APP:
        data = (package / filename).read_bytes()
        if filename.endswith(".py"):
            compile(data, filename, "exec")
    for script in package.glob("*.sh"):
        subprocess.run(["bash", "-n", script], check=True)
    return package


def activate(package, *, resume=False):
    # Keep configuration, keys, certificates and the database outside the software directory.
    for unit in (SERVICE, "route-desk-update.service", "route-desk-update.timer"):
        current = Path("/etc/systemd/system") / unit
        if resume and unit != SERVICE and not current.exists() and not current.is_symlink():
            continue
        if current.is_symlink() or (package / unit).read_bytes() != current.read_bytes():
            raise ValueError(f"Изменилась служба {unit}. Требуется обновление установщика.")
    files = APP
    local = LIVE / "windows-local.json"
    if local.exists():
        manifest = json.loads(local.read_bytes())
        version(manifest["WindowsVersion"])
        installer = LIVE / ("RouteDeskSetup-" + manifest["WindowsVersion"] + ".exe")
        if (local.is_symlink() or installer.is_symlink() or
                hashlib.sha256(installer.read_bytes()).hexdigest() != manifest["WindowsSha256"].lower()):
            raise ValueError("Проверьте локальный установщик Windows")
        files += (local.name, installer.name)
    if (LIVE / DAITA_APP[0]).is_file():
        dropin = Path("/etc/systemd/system") / (SERVICE + ".d") / "route-desk-daita.conf"
        if dropin.is_symlink() or dropin.read_bytes() != (package / dropin.name).read_bytes():
            raise ValueError("Изменилась служба DAITA. Требуется обновление установщика.")
        files += DAITA_APP
    backup = LIVE.with_name(LIVE.name + ".previous")
    if backup.exists() or backup.is_symlink():
        raise RuntimeError(f"Проверьте сохранённую версию {backup}")
    with tempfile.TemporaryDirectory(prefix=".rd-stage-", dir=LIVE.parent) as stage:
        target = Path(stage) / "app"
        target.mkdir()
        target.chmod(0o755)
        for filename in files:
            source = LIVE if filename == local.name or filename.startswith("RouteDeskSetup-") else package
            shutil.copyfile(source / filename, target / filename)
            (target / filename).chmod(0o755 if filename == DAITA_APP[0] else 0o644)
        LIVE.rename(backup)
        try:
            target.rename(LIVE)
            # Type=notify only reports success once local HTTPS and SOCKS are healthy.
            subprocess.run(["systemctl", "start" if resume else "restart", SERVICE], check=True, timeout=90)
        except BaseException:
            if resume:
                subprocess.run(["systemctl", "stop", SERVICE], check=False, timeout=30)
            if LIVE.exists():
                LIVE.rename(Path(stage) / "failed")
            backup.rename(LIVE)
            if resume:
                raise RuntimeError("Служба не запустилась. Данные и прежние файлы сохранены. Проверьте journalctl -u route-desk-native.service -n 25 --no-pager") from None
            subprocess.run(["systemctl", "reset-failed", SERVICE], check=False)
            subprocess.run(["systemctl", "restart", SERVICE], check=True, timeout=90)
            raise RuntimeError("Новая версия не запустилась. Восстановлена предыдущая версия.") from None
        shutil.rmtree(backup)


def main(mode):
    if mode not in ("--install", "--check", "--update"):
        raise ValueError("Допустимые параметры --check, --install или --update")
    if mode != "--check" and os.geteuid() != 0:
        raise PermissionError("Требуются права администратора")
    existing = mode == "--install" and (LIVE / META).is_file() and not subprocess.run(
        ["systemctl", "is-active", "--quiet", SERVICE]).returncode
    if mode == "--update" or existing:
        lock = open("/run/lock/route-desk-native-install.lock", "a")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Установка уже выполняется. Проверка отложена.")
            return
        if LIVE.is_symlink() or not (LIVE / META).is_file():
            raise ValueError("Нет установленной версии из GitHub")
        if subprocess.run(["systemctl", "is-active", "--quiet", SERVICE]).returncode:
            print("Служба остановлена. Обновление отложено.")
            return
    with tempfile.TemporaryDirectory(prefix="rd-download-") as work:
        directory = Path(work)
        print("Проверяем подписанный релиз Route Desk на GitHub…", flush=True)
        info = verify(fetch("latest/download/route-desk.json", 32768), directory)
        if mode == "--update" or existing:
            current = json.loads((LIVE / META).read_bytes())
            newer = version(info["Version"]) > version(current["Version"])
            if not newer and (not existing or info["Version"] != current["Version"]):
                print("Новых версий нет.")
                return
            if version(info["WindowsVersion"]) < version(current["WindowsVersion"]):
                raise ValueError("Версия клиента Windows ниже установленной")
        package = unpack(info, directory)
        print(f"Сервер {info['Version']} · Windows {info['WindowsVersion']}. Подпись и SHA-256 проверены.", flush=True)
        if mode == "--check":
            address = subprocess.check_output(["bash", "-c", "source ./server-address.sh; detect_server_ipv4"],
                                              cwd=package, text=True).strip()
            print("IP сервера", address or "нужно будет ввести вручную")
            print("Пакет проверен. Установка не запускалась.")
        elif mode == "--update" or existing:
            if newer:
                activate(package)
            if existing or Path("/opt/route-desk-wss/.managed").is_file():
                subprocess.run(["bash", package / "install-wss.sh"], check=True)
            if existing:
                subprocess.run(["python3", "-B", LIVE / "admin.py", "--panel"], check=True)
            print("Обновление установлено.")
        else:
            subprocess.run(["bash", package / "setup-native.sh"], check=True)


if __name__ == "__main__":
    try:
        main(sys.argv[1] if len(sys.argv) == 2 else "")
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError, tarfile.TarError) as err:
        sys.exit(f"Route Desk — {err}")

ROUTE_DESK_PYTHON
}
route_desk_install "$@"
