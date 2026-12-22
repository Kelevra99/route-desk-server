#!/usr/bin/env bash
# Standalone uninstaller for the native systemd edition. No release download or network needed.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
route_desk_uninstall() {
    local -a elevate=()
    if (( EUID != 0 )); then elevate=(sudo); fi
    "${elevate[@]}" /usr/bin/python3 -IB - "$@" <<'ROUTE_DESK_UNINSTALL'
import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile

os.umask(0o077)
os.environ.update(LC_ALL='C', SYSTEMD_PAGER='cat', DEBIAN_FRONTEND='noninteractive')
SYSTEM = Path('/etc/systemd/system')
APP = Path('/opt/route-desk-native')
CONF = Path('/etc/route-desk-native')
DATA = Path('/var/lib/route-desk-native')
ACME = Path('/etc/route-desk-acme')
BOT = Path('/opt/route-desk-certbot')
MAIN = 'route-desk-native.service'
DAITA_DROPIN = SYSTEM / (MAIN + '.d') / 'route-desk-daita.conf'
DAITA_DROPIN_SHA256 = '52f80d2a489ae65627c6b279e5f467d5b27c7e5f03a2c51c32445a3021de360f'
UPDATE = 'route-desk-update.timer'
RENEW = 'route-desk-acme.timer'
LOCK = Path('/run/lock/route-desk-native-install.lock')
# Refuse edited or unrelated units, including overrides with different stop commands.
WSS = Path('/opt/route-desk-wss')
WSS_RUNNING = ('route-desk-wss-refresh.timer','route-desk-wss.service','route-desk-wss-grants.service')
UNITS = {
    'route-desk-wss-grants.service': '79fa6df43f09c9746f5412996311d2c490a3e7dd6e761170b889c2ee597d195d',
    'route-desk-wss-refresh.service': '0028d4d30fa21fabf7ad380accd82a73059bb76de992b61d1ed915e5fda7f541',
    'route-desk-wss-refresh.timer': '368d6dcccd7952772f27d686e4311f3db49a6dc43e99d3c238c13263f2cfb62d',
    'route-desk-wss.service': '9174727cca3f32ea5de04983f8a4853dfc8817f5dbf2310e292ff58e77248e9c',
    MAIN: '2e34748a6f9d5f0615de5a36449e485547e6e43baf30695194eb893723d50c60',
    UPDATE: '551bdc51f35323ebb2901b2c095a59dfcc1fe9436315978db04beee1e3159410',
    'route-desk-update.service': '63ed2c2603dec0f077be472f9b706b5705ebb4bc841128568156749d7d96f1e3',
    RENEW: '563d0104fccc7f2b19ba79394bef7f0fcb44977e14eda6d634d6258ac77884e0',
    'route-desk-acme.service': '2378f18e15a68591df80d0fa34fe505c9fb6bf5bb8b14ea9a5333bcb17d1f169',
}


def run(*args, timeout=35):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, check=True, timeout=timeout).stdout.strip()


def prop(unit, name):
    return run('systemctl', 'show', unit, '-p', name, '--value')


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def exists(path):
    return path.exists() or path.is_symlink()


def owned(path):
    require(path.resolve(strict=True) == path and path.stat().st_uid == 0
            and not path.stat().st_mode & 0o022, f'Небезопасный путь или владелец {path}')


def inventory():
    files, units = [], []
    for unit, digest in UNITS.items():
        path = SYSTEM / unit
        fragment = prop(unit, 'FragmentPath')
        if not exists(path):
            require(not fragment, f'Посторонняя служба {unit}')
            continue
        owned(path)
        dropins = prop(unit, 'DropInPaths')
        if unit == MAIN and dropins == str(DAITA_DROPIN):
            owned(DAITA_DROPIN.parent)
            owned(DAITA_DROPIN)
            require(list(DAITA_DROPIN.parent.iterdir()) == [DAITA_DROPIN]
                    and hashlib.sha256(DAITA_DROPIN.read_bytes()).hexdigest() == DAITA_DROPIN_SHA256,
                    'Проверьте изменения в настройках службы DAITA.')
            files.append(DAITA_DROPIN.parent)
            dropins = ''
        require(path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest
                and fragment == str(path) and not dropins
                and prop(unit, 'NeedDaemonReload') == 'no', f'Проверьте изменения в {unit}')
        files.append(path)
        units.append(unit)
        target = 'multi-user' if unit == MAIN or unit in WSS_RUNNING[1:] else 'timers'
        link = SYSTEM / (target + '.target.wants') / unit
        if exists(link):
            owned(link.parent)
            require(link.is_symlink() and link.resolve() == path, f'Проверьте ссылку {link}')
            files.append(link)
    paths = [APP, CONF, DATA, ACME, BOT, Path('/var/lib/route-desk-acme'), Path('/var/log/route-desk-acme')]
    for path in paths:
        if exists(path):
            owned(path)
            require(path.is_dir() and not path.is_mount(), f'Проверьте каталог {path}')
            files.append(path)
    if exists(WSS):
        owned(WSS)
        owned(WSS / '.managed')
        require(WSS.is_dir() and not WSS.is_mount() and all(u in units for u in WSS_RUNNING),
                'Проверьте установку Chrome WSS.')
        files.append(WSS)
    if not files:
        return [], []
    if any(p in files for p in (APP, CONF, DATA)):
        require(MAIN in units, 'Не удалось подтвердить принадлежность каталогов службе Route Desk.')
        for path in (APP / 'start.py', CONF / 'panel.env'):
            owned(path)
        require('RD_NATIVE="1"' in (CONF / 'panel.env').read_text().splitlines(),
                'Неизвестная конфигурация сервера.')
    if any(p in files for p in paths[3:]):
        require(RENEW in units and 'route-desk-acme.service' in units,
                'Каталоги TLS без службы Route Desk. Проверьте их вручную.')
        for parent, allowed in [('live', {'README','route-desk'}), ('archive', {'route-desk'}),
                                ('renewal', {'route-desk.conf'})]:
            folder = ACME / parent
            if exists(folder):
                owned(folder)
                require(all(p.name in allowed for p in folder.iterdir()), 'В хранилище есть другие сертификаты.')
        stamp = Path('/var/lib/systemd/timers/stamp-route-desk-acme.timer')
        if exists(stamp):
            owned(stamp)
            files.append(stamp)
    require(not exists(APP.with_name(APP.name + '.previous')), 'Обнаружена незавершённая замена версии.')
    for line in Path('/proc/self/mountinfo').read_text().splitlines():
        mount = line.split()[4]
        require(not any(mount.startswith(str(p) + '/') for p in paths + [WSS]), f'Вложенное монтирование {mount}')
    for unit in units:
        if unit not in (MAIN, UPDATE, RENEW, *WSS_RUNNING):
            require(prop(unit, 'ActiveState') in ('inactive','failed'), f'Дождитесь завершения {unit}')
    return files, units


def installed_packages():
    # Only the two native installer commands, only Install (never Upgrade), only unchanged versions.
    history = Path('/var/log/apt/history.log')
    if not history.is_file():
        return {}
    prefix = ('Commandline: apt-get -o Acquire::http::Timeout=15 -o Acquire::https::Timeout=15 '
              '-o Acquire::Retries=1 -o DPkg::Lock::Timeout=30 install -y --no-install-recommends --no-remove ')
    candidates = {}
    for entry in history.read_text(errors='replace').split('\n\n'):
        command = next((line[len(prefix):] for line in entry.splitlines() if line.startswith(prefix)), '')
        if not command or 'End-Date:' not in entry or 'Error:' in entry:
            continue
        if command == 'python3 python3-venv ca-certificates' and BOT.is_dir():
            pattern = r'python3(?:[.][0-9]+)?-venv|python3-(?:pip|setuptools)-whl'
        elif APP.is_dir() and set(command.split()) <= {'python3','gunicorn','iproute2','wireguard-tools',
                                                       'dante-server','openssl','util-linux','ca-certificates'}:
            pattern = r'gunicorn|python3-gunicorn|wireguard-tools|dante-server'
        else:
            continue
        for line in entry.splitlines():
            if line.startswith('Install: '):
                for name, version in re.findall(r'([a-z0-9.+-]+):[\w-]+ \(([^, )]+)', line):
                    if re.fullmatch(pattern, name):
                        candidates[name] = version
    if not candidates:
        return {}
    rows = run('dpkg-query','-W','-f=${Package}\\t${Version}\\t${Status}\\n').splitlines()
    versions = {p:v for p,v,s in (row.split('\t',2) for row in rows) if s == 'install ok installed'}
    return {p:v for p,v in candidates.items() if versions.get(p) == v}


def validate_packages(packages):
    require(not run('dpkg', '--audit'), 'В системе есть незавершённые операции dpkg.')
    require(not run('dpkg', '--verify', *packages), 'Файлы зависимостей изменены после установки.')
    require(not (set(run('apt-mark', 'showhold').split()) & set(packages)), 'Пакет удерживается администратором.')
    if 'dante-server' in packages:
        require(prop('danted.service','ActiveState') == 'inactive'
                and prop('danted.service','UnitFileState') == 'disabled', 'Системная служба Dante используется.')
    if 'wireguard-tools' in packages:
        require(not any(Path('/etc/wireguard').glob('*')), 'Есть конфигурации другого WireGuard.')
        interfaces = run('ip','-o','link','show','type','wireguard').splitlines()
        require(all(re.match(r'^\d+: rdwg0:', row) for row in interfaces), 'Обнаружен другой интерфейс WireGuard.')
    for name in ('gunicorn','danted'):
        if name == 'gunicorn' and 'gunicorn' not in packages and 'python3-gunicorn' not in packages:
            continue
        if name == 'danted' and 'dante-server' not in packages:
            continue
        for cmd in Path('/proc').glob('[0-9]*/comm'):
            try:
                if cmd.read_text(errors='replace').strip().startswith(name):
                    require('/route-desk-native.service' in cmd.with_name('cgroup').read_text(),
                            f'Запущен сторонний процесс {name}. Сохраните пакеты.')
            except (FileNotFoundError, ProcessLookupError):
                continue
    plan = run('apt-get','-s','-o','APT::Get::AutomaticRemove=false','purge', *packages)
    changes = re.findall(r'^(Purg|Remv|Inst|Conf) (\S+)', plan, re.M)
    require(sorted(changes) == sorted(('Purg', name) for name in packages),
            'APT планирует изменить дополнительные пакеты. Пакеты будут сохранены.')


def confirm(prompt):
    with open('/dev/tty', 'w') as out, open('/dev/tty') as tty:
        print(prompt + ' [д/Н] ', end='', file=out, flush=True)
        return tty.readline().strip().lower() in ('y','yes','д','да')


def uninstall(files, units, packages):
    owned(Path('/root'))
    backup = Path(tempfile.mkdtemp(dir='/root', prefix='rd-uninstall-'))
    archive = backup / 'route-desk.tar'
    print('Закрытая резервная копия', backup, flush=True)
    active = [u for u in (UPDATE, RENEW, MAIN, *reversed(WSS_RUNNING)) if u in units and prop(u,'ActiveState') == 'active']
    (backup / 'active').write_text(''.join(u + '\n' for u in active))
    (backup / 'packages').write_text(''.join(k + '=' + v + '\n' for k,v in packages.items()))
    staged = []
    try:
        for unit in (UPDATE, RENEW, *WSS_RUNNING):
            if unit in units:
                run('systemctl','stop',unit)
        # Avoid removing files while a pending renewal or update is running.
        require(inventory() == (files, units), 'Набор файлов изменился.')
        if MAIN in units:
            run('systemctl','stop',MAIN)
            require(not Path('/sys/class/net/rdwg0').exists(), 'Интерфейс rdwg0 всё ещё используется.')
        relative = [str(p.relative_to('/')) for p in files]
        tar = ['tar','--acls','--xattrs','-C','/']
        run(*tar,'-cf',archive,'--',*relative,timeout=95)
        run(*tar,'--compare','-f',archive,timeout=95)
        for path in files:
            stage = Path(tempfile.mkdtemp(dir=path.parent, prefix='.rd-remove-'))
            staged.append((path,stage))
            path.rename(stage / path.name)
        run('systemctl','daemon-reload')
        for unit in units:
            require(prop(unit,'LoadState') == 'not-found', f'Осталась служба {unit}')
    except BaseException:
        for path,stage in reversed(staged):
            if exists(stage / path.name):
                (stage / path.name).rename(path)
            stage.rmdir()
        run('systemctl','daemon-reload')
        for unit in reversed(active):
            run('systemctl','start',unit,timeout=60)
        print('Удаление прервано. Файлы и запущенные службы возвращены.', file=sys.stderr)
        raise
    for path,stage in staged:
        shutil.rmtree(stage)
    print('Route Desk удалён. Настройки, ключи и база сохранены в', archive, flush=True)
    if packages:
        print('Удаляю только проверенные пакеты. Автоматическая очистка отключена.',flush=True)
        try:
            validate_packages(packages)
            run('dpkg','--purge',*packages,timeout=90)
            run('systemctl','daemon-reload')
            print('Пакеты удалены.')
        except Exception:
            print('Службы Route Desk уже удалены. Очистка пакетов не завершена. Проверьте dpkg --audit.',file=sys.stderr)
            raise


def main():
    parser = argparse.ArgumentParser(prog='uninstall.sh',description='Удаление Route Desk с Linux и systemd.')
    parser.add_argument('--check', action='store_true', help='только показать план')
    parser.add_argument('--yes', action='store_true', help='подтвердить удаление без интерактивного запроса')
    parser.add_argument('--purge-packages', action='store_true', help='также удалить проверенные зависимости Route Desk')
    args = parser.parse_args()
    require(os.geteuid()==0 and Path('/proc/1/comm').read_text().strip()=='systemd','Нужны root и systemd.')
    files, units = inventory()
    if not files:
        print('Route Desk уже удалён. Изменений нет.')
        return
    packages = installed_packages()
    print('Будут остановлены службы Route Desk и отключены его клиенты.')
    print('В закрытую копию в /root перейдут')
    for path in files:
        print(' ',path)
    if ACME in files:
        print('Продление сертификата Route Desk остановится. Убедитесь, что другие службы его не используют.')
    if packages:
        print('Отдельно можно удалить пакеты из журнала установки:', ', '.join(packages))
    else:
        print('Нет подтверждённых зависимостей для удаления. Системные пакеты останутся.')
    purge = args.purge_packages
    if not args.check and not args.yes:
        if not confirm('Удалить Route Desk с этого сервера?'):
            print('Отменено. Изменений нет.')
            return
        if not purge and packages:
            purge = confirm('Удалить перечисленные пакеты? Если их используют другие программы, ответьте «н».')
    if purge and packages:
        validate_packages(packages)
    if args.check:
        print('Проверка завершена. Изменений нет.')
        return
    descriptor = os.open(LOCK,os.O_CREAT | os.O_NOFOLLOW | os.O_RDWR,0o600)
    require(stat.S_ISREG(os.fstat(descriptor).st_mode) and os.fstat(descriptor).st_uid == 0, 'Проверьте файл блокировки.')
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    require(inventory()==(files,units) and (not purge or packages==installed_packages()),'Состав установки изменился. Повторите проверку.')
    uninstall(files, units, packages if purge else {})


try:
    main()
except subprocess.CalledProcessError as error:
    sys.exit(f'Ошибка {error.cmd[0]} ({error.returncode}). {error.stderr.strip()[:400]}')
except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
    sys.exit(f'Route Desk — {error}')
ROUTE_DESK_UNINSTALL
}
route_desk_uninstall "$@"
