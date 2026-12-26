#!/usr/bin/env bash
# POS Simulator | Ubuntu 22.04+ amd64 | run with bash as root
set -Eeuo pipefail
umask 077
PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/bin
version='v1.0.1'
sha256='5ffe1961b4ff9e565a4220aa9d9a2edcdf6d253b55c05228a366636d4cce98ce'
archive_sha256='1b0320231d54c0c89b930a7a44b6c5b00b0f435533ccb9b1167f15eadffea81a'
asset='pos-simulator-linux-amd64'
base="https://github.com/FangliangH/linux-simulator-release/releases/download/$version"
unit='pos-simulator.service'
account='pos-simulator'
app=/usr/local/bin/pos-simulator
ctl=/usr/local/bin/posctl
unitfile=/etc/systemd/system/pos-simulator.service
conf=/etc/pos-simulator
data=/var/lib/pos-simulator
password=/root/pos-simulator-initial.password
ip='' local_file='' provision='' cert_mode=''
web=443 pos=20492
tmp='' fresh=1 replacing=0 stopped=0
die() { echo "错误：$*" >&2; exit 1; }
usage() {
    cat <<'HELP'
POS 模拟器 · Ubuntu 22.04+ x86_64
  bash install.sh                       交互安装，已有版本则检查更新
  bash install.sh --ip <IPv4> --accept-le
  bash install.sh --ip <IPv4> --local-ca [--web-port 443] [--pos-port 20492]
  --artifact <本地 .xz 或可执行文件>       离线安装，仍校验发行版 SHA-256
  --provision <目录>                     首装时导入独立测试环境的证书和测试参数
公网证书需要 443 TCP 直达本机，并同意 Let's Encrypt 服务协议。
全程仅开放 TLS。系统不会修改防火墙、安全组和已有服务。
HELP
}
make_files() {
    cat >"$tmp/$unit" <<'SERVICE'
[Unit]
Description=POS Simulator - encrypted test server and HTTPS console
After=network.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=pos-simulator
Group=pos-simulator
WorkingDirectory=/var/lib/pos-simulator
StateDirectory=pos-simulator
StateDirectoryMode=0700
UMask=0077
Environment=GOMEMLIMIT=112MiB
Environment=GOMAXPROCS=2
ExecStart=/usr/local/bin/pos-simulator serve
Restart=always
RestartSec=4s
TimeoutStopSec=20s
LimitNOFILE=2048
LimitCORE=0
MemoryHigh=192M
MemoryMax=256M
TasksMax=96
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectHome=yes
ProtectSystem=strict
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
RestrictSUIDSGID=yes
RestrictRealtime=yes
RestrictNamespaces=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
ReadOnlyPaths=/etc/pos-simulator

[Install]
WantedBy=multi-user.target
SERVICE
    cat >"$tmp/posctl" <<'CONTROL'
#!/bin/bash
# Operations run locally with root privileges. Never print private file contents.
set -Eeuo pipefail
umask 077
PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/bin
unit=pos-simulator.service
app=/usr/local/bin/pos-simulator
conf=/etc/pos-simulator
data=/var/lib/pos-simulator
[[ $EUID == 0 ]] || { echo '请用 sudo posctl 或以 root 运行' >&2; exit 1; }

resume=0
cleanup() {
    if ((resume)); then systemctl start "$unit"; fi
}
trap cleanup EXIT
pause_for_state() {
    exec 9>/run/pos-simulator-admin.lock
    flock -w 30 9 || { echo '其他维护操作正在进行' >&2; exit 1; }
    if systemctl is-active --quiet "$unit"; then resume=1; fi
    systemctl stop "$unit"
}
case "${1:-help}" in
    status)
        "$app" version
        systemctl is-enabled "$unit" || true
        systemctl status "$unit" --no-pager --lines=8 | "$app" format-log
        ;;
    logs) journalctl -u "$unit" --no-pager -n 100 | "$app" format-log ;;
    restart)
        systemctl restart "$unit"
        systemctl is-active "$unit"
        ;;
    check)
        pause_for_state
        runuser -u pos-simulator -- "$app" validate
        echo '数据库、配置和本地证书检查通过'
        ;;
    backup)
        pause_for_state
        dir=$(mktemp -d /root/pos-simulator-backup.XXXXXXXX)
        tar -C / -czf "$dir/backup.tar.gz" "${conf#/}" "${data#/}" usr/local/bin/pos-simulator usr/local/bin/posctl etc/systemd/system/pos-simulator.service
        chmod 600 "$dir/backup.tar.gz"
        (cd "$dir" && sha256sum backup.tar.gz > SHA256SUMS)
        echo "备份含测试密钥及管理员密码散列，仅限本机管理员保管。文件位于 $dir/backup.tar.gz"
        ;;
    reset-password)
        pause_for_state
        dir=$(mktemp -d /root/pos-simulator-login.XXXXXXXX)
        "$app" reset-password --password-file "$dir/initial.password"
        echo "admin 临时密码保存在 $dir/initial.password"
        echo '首次登录必须改密。改密后请删除该临时文件。'
        resume=1
        ;;
    *)
        echo '用法  posctl status | logs | restart | check | backup | reset-password'
        echo 'check、backup、reset-password 会短暂停止服务。'
        ;;
esac
CONTROL
    bash -n "$tmp/posctl"
}
atomic_install() {
    install -o root -g root -m "$3" -- "$1" "$2.pos-new"
    mv -fT -- "$2.pos-new" "$2"
}
cleanup() {
    local rc=$?
    trap - EXIT
    set +e
    if ((rc && replacing)); then
        echo '更新未通过检查，恢复之前的程序和服务文件。' >&2
        systemctl stop "$unit"
        atomic_install "$tmp/app.old" "$app" 0755
        atomic_install "$tmp/ctl.old" "$ctl" 0755
        atomic_install "$tmp/unit.old" "$unitfile" 0644
        systemctl daemon-reload
    fi
    if ((rc && stopped)); then systemctl start "$unit"; fi
    if [[ $tmp =~ ^/root/\.pos-install\.[a-zA-Z0-9]{10}$ ]]; then rm -rf -- "$tmp"; fi
    exit "$rc"
}
check_platform() {
    [[ $EUID == 0 ]] || die '请先使用 sudo -i 切换到 root，然后执行一键安装命令。'
    [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || die '需要 Linux x86_64'
    [[ -f /etc/os-release && -d /run/systemd/system ]] || die '需要 systemd 系统'
    # shellcheck disable=SC1091
    . /etc/os-release
    [[ $ID == ubuntu && ${VERSION_ID%%.*} -ge 22 ]] || die '需要 Ubuntu 22.04 或更高版本'
    for cmd in wget sha256sum install tar useradd getent systemctl runuser flock python3 ss cmp; do
        command -v "$cmd" >/dev/null || die "缺少命令 $cmd。可安装 wget ca-certificates python3 iproute2 util-linux passwd tar。"
    done
    [[ -s /etc/ssl/certs/ca-certificates.crt ]] || die '请先安装 ca-certificates'
    runuser -u nobody -- /usr/bin/test -x / || die '非特权账号无法访问系统目录。请管理员检查根目录和执行权限。脚本不会修改系统目录权限。'
    exec 9>/run/pos-simulator-admin.lock
    flock -w 30 9 || die '其他安装或维护命令正在运行'
}
read_options() {
    while (($#)); do
        case $1 in
            --help|-h) usage; exit 0 ;;
            --ip) ip=${2:?缺少 IPv4}; shift ;;
            --web-port) web=${2:?缺少 Web 端口}; shift ;;
            --pos-port) pos=${2:?缺少 POS 端口}; shift ;;
            --artifact) local_file=${2:?缺少文件名}; shift ;;
            --provision) provision=${2:?缺少配置目录}; shift ;;
            --local-ca|--accept-le)
                [[ -z $cert_mode ]] || die '请选择一种 Web 证书类型'
                cert_mode=$1 ;;
            *) die "未知参数 $1，请使用 --help" ;;
        esac
        shift
    done
}
read_current() {
    local params
    params=$(python3 -I - "$conf/server.json" <<'PY'
import json,sys
c=json.load(open(sys.argv[1],encoding="utf-8"))
print(c["host"],c["webPort"],c["posPort"],"--accept-le" if c["letsEncrypt"] else "--local-ca")
PY
)
    read -r ip web pos cert_mode <<<"$params"
}
preflight() {
    local item answer prev_ip=$ip prev_mode=$cert_mode prev_web=$web prev_pos=$pos
    if [[ -f $conf/server.json ]]; then
        for item in "$app" "$ctl" "$unitfile" "$data/simulator.db" "$conf/keys.json"; do
            [[ -f $item && ! -L $item ]] || die "已有安装不完整，缺少 $item"
        done
        getent passwd "$account" >/dev/null || die '缺少原服务账户，请先检查已有安装'
        [[ -z $provision ]] || die '已有安装不会重新导入密钥、参数或证书'
        fresh=0
        read_current
        [[ -z $prev_ip || $prev_ip == "$ip" ]] || die '已有安装保留原 IP'
        [[ -z $prev_mode || $prev_mode == "$cert_mode" ]] || die '已有安装保留原证书类型'
        [[ $prev_web == 443 || $prev_web == "$web" ]] || die '已有安装保留原 Web 端口'
        [[ $prev_pos == 20492 || $prev_pos == "$pos" ]] || die '已有安装保留原 POS 端口'
        return
    fi
    for item in "$app" "$ctl" "$unitfile" "$data" "$conf" "$password"; do
        [[ ! -e $item && ! -L $item ]] || die "检测到已有文件 $item，拒绝覆盖"
    done
    if getent passwd "$account" >/dev/null || getent group "$account" >/dev/null; then
        die "已存在同名账户或组 $account，请先确认用途"
    fi
    if [[ -z $ip ]]; then
        read -r -p '请输入 VPS 的公网 IPv4 地址（云服务器请填公网 IP）  ' ip </dev/tty || die '非交互安装需要 --ip'
    fi
    if [[ -z $cert_mode ]]; then
        echo "Web 公网证书会在证书透明度日志公开 IP，自动续期需保持 443 可访问。"
        echo "请阅读 Let's Encrypt 订户协议 https://letsencrypt.org/repository/"
        read -r -p '同意协议并申请公网证书输入 yes，使用本机测试 CA 输入 local，其他输入退出  ' answer </dev/tty || die '请指定 --accept-le 或 --local-ca'
        case "$answer" in
            yes) cert_mode=--accept-le ;;
            local) cert_mode=--local-ca ;;
            *) die '已取消安装' ;;
        esac
    fi
    [[ $web =~ ^[1-9][0-9]{0,4}$ && $pos =~ ^[1-9][0-9]{0,4}$ && $web -le 65535 && $pos -le 65535 && $web != "$pos" ]] || die '端口无效或冲突'
    python3 -I - "$ip" "$web" "$cert_mode" <<'PY'
import ipaddress, sys
addr = ipaddress.IPv4Address(sys.argv[1])
if addr.is_multicast or addr.is_unspecified or addr.is_reserved or addr.is_link_local:
    raise SystemExit("指定的 IPv4 无效")
if sys.argv[3] == "--accept-le" and (not addr.is_global or sys.argv[2] != "443"):
    raise SystemExit("申请公网证书需要公网 IPv4 和 Web TCP 443")
PY
    for item in "$web" "$pos"; do
        if [[ -n $(ss -H -ltn "sport = :$item") ]]; then die "TCP $item 已占用，请检查原服务"; fi
    done
    if [[ -n $provision ]]; then
        [[ -d $provision && ! -L $provision ]] || die '导入目录无效'
        [[ $(stat -c '%u:%a' "$provision") == 0:700 ]] || die '导入目录必须由 root 持有并设置为 700'
    fi
}
get_binary() {
    if [[ -n $local_file ]]; then
        [[ -f $local_file ]] || die '本地发行文件不存在'
        if [[ $local_file == *.xz ]]; then
            cp -- "$local_file" "$tmp/$asset.xz"
        else
            cp -- "$local_file" "$tmp/$asset"
        fi
    else
        echo "下载 $version …"
        wget --https-only --timeout=35 --tries=3 -q -O "$tmp/$asset.xz" "$base/$asset.xz" || die '下载失败，已有安装保持不变'
    fi
    if [[ -f $tmp/$asset.xz ]]; then
        echo "$archive_sha256  $tmp/$asset.xz" | sha256sum -c - >/dev/null || die '下载包 SHA-256 不一致，未部署'
        python3 -I - "$tmp/$asset.xz" "$tmp/$asset" <<'PY'
import lzma, shutil, sys
with lzma.open(sys.argv[1], "rb") as src, open(sys.argv[2], "xb") as dst:
    shutil.copyfileobj(src, dst)
PY
    fi
    echo "$sha256  $tmp/$asset" | sha256sum -c - >/dev/null || die 'SHA-256 不一致，未部署'
    chmod 0700 "$tmp/$asset"
    [[ $("$tmp/$asset" version) == "$version" ]] || die '版本不一致'
    echo "已校验 $version 的 SHA-256"
}
first_install() {
    local f
    local -a flags=()
    mkdir -m 0700 "$tmp/conf" "$tmp/data"
    if [[ $cert_mode == --accept-le ]]; then flags+=(--accept-le); fi
    if [[ -n $provision ]]; then
        for f in pos.key pos.crt pos-ca.crt keys.json web.key web.crt; do
            if [[ -f $provision/$f && ! -L $provision/$f ]]; then
                install -m 0600 -- "$provision/$f" "$tmp/conf/$f"
            fi
        done
        if [[ -f $provision/site-emv.json && ! -L $provision/site-emv.json ]]; then
            flags+=(--emv "$provision/site-emv.json")
        fi
    fi
    "$tmp/$asset" init --config "$tmp/conf" --data "$tmp/data" --ip "$ip" \
        --password-file "$tmp/initial.password" --web-port "$web" --pos-port "$pos" "${flags[@]}"
    "$tmp/$asset" validate --config "$tmp/conf" --data "$tmp/data"
    useradd --system --user-group --no-create-home --home-dir "$data" --shell /usr/sbin/nologin "$account"
    install -d -m 0750 -o root -g "$account" "$conf"
    install -d -m 0700 -o "$account" -g "$account" "$data"
    install -o root -g root -m 0600 "$tmp/initial.password" "$password"
    install -o root -g "$account" -m 0640 "$tmp/conf/"* "$conf/"
    install -o "$account" -g "$account" -m 0600 "$tmp/data/simulator.db" "$data/simulator.db"
    echo "账号 admin，初始密码文件 $password（仅 root 可读）。首次改密后请删除该文件。"
}
save_old() {
    local dir
    dir=$(mktemp -d /root/pos-simulator-backup.XXXXXXXX)
    cp -- "$app" "$tmp/app.old"
    cp -- "$ctl" "$tmp/ctl.old"
    cp -- "$unitfile" "$tmp/unit.old"
    stopped=1
    systemctl stop "$unit"
    tar -C / -czf "$dir/backup.tar.gz" "${conf#/}" "${data#/}" "${app#/}" "${ctl#/}" "${unitfile#/}"
    (cd "$dir" && sha256sum backup.tar.gz > SHA256SUMS)
    echo "更新前备份保存在 $dir，含测试密钥，仅限本机管理员保管。"
    replacing=1
}
wait_for_tls() {
    python3 -I - "$ip" "$web" "$pos" "$cert_mode" <<'PY'
import socket, ssl, sys, time
host, web, pos, mode = sys.argv[1:]
test = ssl.create_default_context(cafile="/etc/pos-simulator/pos-ca.crt")
public = ssl.create_default_context() if mode == "--accept-le" else test
for port, ctx, seconds in [(pos, test, 20), (web, public, 125)]:
    deadline=time.monotonic()+seconds
    while True:
        try:
            with socket.create_connection(("127.0.0.1", int(port)), timeout=3) as sock:
                with ctx.wrap_socket(sock,server_hostname=host) as tls:
                    if port == web:
                        hdr = host if web == "443" else host+":"+web
                        tls.sendall(("GET /healthz HTTP/1.1\r\nHost: "+hdr+"\r\nConnection: close\r\n\r\n").encode())
                        if not tls.makefile("rb").readline().startswith(b"HTTP/1.1 200 "):
                            raise OSError("Web health check failed")
                    print("TCP",port,tls.version(),"OK",flush=True)
            break
        except OSError:
            if time.monotonic() >= deadline:
                raise SystemExit("未通过 TLS 健康检查。请运行 posctl logs 并检查安全组、证书和端口。")
            time.sleep(2)
PY
}
main() {
    read_options "$@"
    check_platform
    preflight
    tmp=$(mktemp -d /root/.pos-install.XXXXXXXXXX)
    trap cleanup EXIT
    make_files
    if (( !fresh )) && echo "$sha256  $app" | sha256sum -c --status - \
        && cmp -s "$tmp/posctl" "$ctl" && cmp -s "$tmp/$unit" "$unitfile" && [[ -z $local_file ]]; then
        echo "已是 $version，保留配置、密码和数据。"
        systemctl enable --now "$unit"
    else
        get_binary
        if ((fresh)); then first_install; else save_old; fi
        [[ -d /usr/local/bin ]] || install -d -m 0755 /usr/local/bin
        atomic_install "$tmp/$asset" "$app" 0755
        atomic_install "$tmp/posctl" "$ctl" 0755
        atomic_install "$tmp/$unit" "$unitfile" 0644
        runuser -u "$account" -- "$app" validate
        systemctl daemon-reload
        systemctl enable --now "$unit"
    fi
    if [[ $cert_mode == --accept-le ]]; then
        echo '等待可信 IP 证书。首次签发请允许外网访问 443/TCP，失败后服务会自动重试。'
    fi
    wait_for_tls
    systemctl is-active --quiet "$unit"
    systemctl is-enabled --quiet "$unit"
    replacing=0
    stopped=0
    if [[ $web == 443 ]]; then echo "管理页面 https://$ip/"; else echo "管理页面 https://$ip:$web/"; fi
    echo "POS  $ip:$pos  (TLS-SOCKET / HTTPS)"
    echo "测试 CA 公钥证书 $conf/pos-ca.crt，管理命令 posctl status"
    echo '仅限测试卡、模拟交易和测试密钥，禁止用于实际收单。'
}
main "$@"
