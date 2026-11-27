# Clash Verge Rev on Bazzite（含 TUN 模式）

在 **Bazzite**（Fedora 原子化 / rpm-ostree 不可变系统）上安装和更新 Clash Verge Rev
（含 `autobuild` 测试版，即通常所说的 “clash-verge-dev”）的脚本化方案。

## 为什么需要专门方案

| 常规做法 | 在 Bazzite 上的问题 |
| --- | --- |
| `sudo dnf install ./Clash.Verge-*.rpm` | `/usr` 属于只读的 ostree 部署，不能直接写入 |
| `rpm-ostree install Clash.Verge-*.rpm` | 可行但要重启，且逐层叠加 RPM 会拖慢甚至卡住系统升级 |
| 老版本应用内 “Install Service” / 自动更新 | 会往 `/usr/bin` 写 `clash-verge-service`，在只读 `/usr` 上失败；更新同样写 `/usr` |
| Distrobox 里跑 GUI + TUN | 根less 容器拿不到宿主机 `CAP_NET_ADMIN`，TUN 不可用 |

本方案的取舍：

- **GUI/内核走用户态解包**：从官方 RPM 解出文件放进 `$HOME`，不 layer、不重启、不污染系统。
- **只保留一个真正的特权组件**：`clash-verge-service` 与已批准的 mihomo 内核放到可写的
  `/var/lib/clash-verge-service/{bin,cores}/`，systemd unit 放到 `/etc/systemd/system/`，
  三者都能跨 rpm-ostree 升级保留。
- **脚本管理升级**：从 GitHub API 取资产与 SHA256，校验后原子替换，并保留上一版本用于回滚。
- **双渠道**：`stable`（`/releases/latest`）与 `dev`（`/releases/tags/autobuild`），升级时沿用上次渠道。

```
GitHub Releases (stable / autobuild)
        │  Clash.Verge-<ver>-1.<arch>.rpm  +  资产 SHA256（来自 GitHub API）
        ▼  curl → sha256sum → rpm2cpio | cpio
~/.local/share/clash-verge-bazzite/app      ← GUI / mihomo / 资源 / .desktop / 图标
        │  sudo install（服务二进制 + 内核 + unit + SELinux 标签）
        ▼
/var/lib/clash-verge-service/{bin,cores}/  +  /etc/systemd/system/clash-verge-service.service
        │  root 服务 ←IPC(/run/clash-verge-service/service.sock)→ 普通用户 GUI
        ▼  mihomo + TUN 虚拟网卡 / 路由
```

## 前置条件

- Bazzite 45（本仓库脚本在该版本 x86_64 上做了 dry-run 验证），x86_64 或 aarch64。
- 已安装：`curl`、`python3`、`rpm2cpio`、`cpio`、`sha256sum`、`sudo`（Bazzite 默认都有）。
- WebKit2GTK 4.1：Bazzite 45 已内置。可自行确认：

  ```bash
  ldconfig -p | grep libwebkit2gtk-4.1
  ```

- 能访问 `api.github.com` 和 GitHub Releases（单个 RPM 约 100 MB）。
- 已用 `rpm-ostree install` 装过 clash-verge 的用户：建议先 `rpm-ostree uninstall clash-verge`
  并重启，避免桌面文件和端口冲突。

## 快速开始

```bash
cd /path/to/clash-verge-for-bazzite

# 正式版
bash scripts/install.sh --channel stable

# 测试版 / dev（autobuild 渠道，更新很频繁）
bash scripts/install.sh --channel dev
```

安装后：

1. 从应用菜单启动 **Clash Verge**（或运行
   `~/.local/share/clash-verge-bazzite/app/usr/bin/clash-verge`）。
2. **关闭应用内自动更新** —— 升级只能用本仓库脚本，否则会尝试写只读的 `/usr`。
3. 导入订阅，打开设置页确认显示“服务模式”。
4. 打开 **TUN 模式**，验证：

   ```bash
   systemctl is-active clash-verge-service.service
   ip link show | grep -i tun
   ip route | grep -i tun
   ```

5. 游戏/Flatpak 应用的流量现在应走 TUN；如遇断网，见下方排错。

桌面入口的 `Categories` 已改为 `Network;`（KDE/GNOME 中显示为“互联网”），不再被上游
默认的 `Development;` 归到“开发”分类；升级脚本也会保持这个修正。

想先看看会做什么而不实际改动系统：

```bash
bash scripts/install.sh --channel dev --dry-run
```

## 脚本说明

| 脚本 | 作用 | 常用参数 |
| --- | --- | --- |
| `scripts/install.sh` | 安装；已是同一版本则跳过 | `--channel stable\|dev`、`--force`、`--autostart`、`--no-service`、`--offline`、`--dry-run` |
| `scripts/update.sh` | 检查/安装新版本（沿用已记录渠道） | `--check`、`--channel`、`--offline`、`--dry-run` |
| `scripts/uninstall.sh` | 卸载应用与特权服务 | `--purge-config`（删订阅/配置）、`--keep-cache`、`--dry-run` |
| `scripts/service.sh` | 单独管理 TUN 特权服务 | `install`、`status`、`restart`、`remove`、`--dry-run` |

关键路径：

| 路径 | 内容 |
| --- | --- |
| `~/.local/share/clash-verge-bazzite/app` | 当前版本解包目录 |
| `~/.local/share/clash-verge-bazzite/app.prev` | 上一版本（回滚用） |
| `~/.local/share/clash-verge-bazzite/cache` | 已校验的 RPM 与 release JSON 缓存 |
| `~/.local/share/clash-verge-bazzite/state.env` | 渠道 / 版本 / SHA256 状态 |
| `~/.local/share/applications/clash-verge.desktop` | 重写过 `Exec=` 的桌面入口 |
| `/var/lib/clash-verge-service/bin/clash-verge-service` | 特权 helper 二进制（root:root 0550） |
| `/var/lib/clash-verge-service/cores/verge-mihomo*` | 服务批准的内核（root:用户组 0550） |
| `/etc/systemd/system/clash-verge-service.service` | systemd 单元（`@SERVICE_GROUP@` 由脚本替换） |
| `/run/clash-verge-service/service.sock` | GUI ↔ 服务的 IPC 套接字（由 unit 的 `RuntimeDirectory` 创建） |

## TUN 特权服务：为什么由脚本安装

当前上游 Linux 安装器已经把 helper 放到 `/var/lib/clash-verge-service/bin/`、内核放到
`cores/`、unit 放到 `/etc/systemd/system/`（都在可写位置），老版本才会污染 `/usr/bin`。
但用户态解包安装仍有两点必须自己处理：

1. **版本/内核必须同源**：GUI 会用编译进的协议版本和内核摘要校验服务；dev 渠道一天构建两次，
   服务与内核必须来自同一个 RPM。`scripts/service.sh install` 直接从本次解包的 `app/` 取文件，
   不会用到系统里可能残留的旧 helper。
2. **SELinux 标签**：Bazzite 默认 enforcing。RPM 的 post-install 脚本会给
   `/var/lib/clash-verge-service/{bin,cores}` 打 `bin_t` 标签，但我们是解包不是安装 RPM，
   所以脚本会自行执行 `semanage fcontext` + `restorecon`，避免 `status=203/EXEC`。

脚本做等价的事：

1. 创建 root 所有、不可被组/其他人写的 `/var/lib/clash-verge-service/{bin,cores}`；
2. 复制 `clash-verge-service`（0550）与 `verge-mihomo` / `verge-mihomo-alpha`（0550，root:用户组）；
3. 由模板生成 unit（含 `RuntimeDirectory=clash-verge-service`、`Group=<你的用户组>`），
   `systemctl daemon-reload && enable --now && restart`；
4. 等待 `/run/clash-verge-service/service.sock` 出现。

`/var` 和 `/etc` 在 Bazzite 上可写且跨系统升级保留（如果 rebase 到别的镜像后 unit 冲突，
重新运行一次 `scripts/service.sh install` 即可）。

应用设置页的 “Install Service” 按钮在当前版本理论上也能用（走 pkexec/sudo），但它依赖
GUI 旁边能找到 sidecar 且会按自己的规则选内核；脚本方案对 dev 渠道更可控。**不要混用两种方式**。

### TUN 打开后“不通”：节点域名被 fake-ip 解析

现象：`Mihomo` 网卡和 `ip rule` / 表 2022 路由都正常，但国外网站全部超时，日志出现
TLS handshake eof；而显式 HTTP 代理（`127.0.0.1:7897`）可能正常。

原因：订阅里的**节点服务器域名也被 fake-ip 解析成 `198.18.x.x`**，mihomo 连接节点时
流量又被策略路由送回自己的 TUN，形成环路。

注意：Clash Verge 会**丢弃扩展配置(Merge)/脚本里由应用接管的 DNS 字段**
（`dns.fake-ip-filter`、`dns.nameserver-policy` 等，界面会提示“这些值已被丢弃”）。
这些字段只能写进应用自己管理的 DNS 设置文件：

`~/.local/share/io.github.clash-verge-rev.clash-verge-rev/dns_config.yaml`

```yaml
dns:
  fake-ip-filter:
    - '+.你的节点域名后缀'      # 例如 +.thiz.top
  proxy-server-nameserver:     # 让节点域名用真实 DNS 解析
    - https://dns.alidns.com/dns-query
    - 223.5.5.5
  nameserver-policy:
    "+.你的节点域名后缀": https://dns.alidns.com/dns-query
```

退出并重新启动 GUI，验证节点域名不再返回 `198.18.x.x`：

```bash
getent ahostsv4 你的节点域名
curl https://www.gstatic.com/generate_204   # 期望 204
```

### TUN 的内核驱动（tun.ko）也要更新

TUN 不是纯用户态功能：mihomo 需要打开 `/dev/net/tun` 并由内核创建虚拟网卡。

- 驱动由内核提供：`/lib/modules/$(uname -r)/kernel/drivers/net/tun.ko`。
- 在 Bazzite 上**内核和 tun.ko 属于 rpm-ostree 基础镜像**，不能单独 `dnf` 安装一个新
  `tun.ko`；驱动更新只能通过系统更新完成：`rpm-ostree upgrade` → 重启到新 deployment。
- `scripts/service.sh install` 会做三件事：`modinfo tun` 确认当前内核带驱动、写
  `/etc/modules-load.d/clash-verge-tun.conf` 保证开机加载、`modprobe tun` 立即加载并确认
  `/dev/net/tun` 存在；`scripts/install.sh` 也有非致命预检。
- 如果 `modinfo tun` 为空或 `/dev/net/tun` 缺失：先 `rpm-ostree upgrade && systemctl reboot`。
  使用自定义/akmods 内核时，还要确认模块与当前 `uname -r` 匹配且 Secure Boot 签名有效。
- **系统升级后不用重装本方案**：`app/` 在 `$HOME`、unit 在 `/etc`、helper 与内核在 `/var`，
  都会被保留；重启后确认驱动并重新打开 TUN 即可。

```bash
uname -r
modinfo tun | grep -E '^(filename|version):'
lsmod | grep -i '^tun'
ls -l /dev/net/tun
```

升级时 `install.sh` 会自动刷新服务二进制与内核并重启服务；也可手动：

```bash
bash scripts/service.sh restart
bash scripts/service.sh status
```

## 升级与回滚

```bash
bash scripts/update.sh --check          # 只比较版本
bash scripts/update.sh                  # 安装新版本（沿用上次渠道）
bash scripts/update.sh --channel dev    # 切换/升级到 dev 渠道
```

升级会先下载校验，再原子切换 `app` 目录，旧版本保留在 `app.prev`。
如需回滚：

```bash
systemctl is-active clash-verge-service.service && sudo systemctl stop clash-verge-service.service
mv ~/.local/share/clash-verge-bazzite/app ~/.local/share/clash-verge-bazzite/app.rollback
mv ~/.local/share/clash-verge-bazzite/app.prev ~/.local/share/clash-verge-bazzite/app
bash scripts/service.sh install
# 确认正常后删除 app.rollback，并把 state.env 里的 VERSION 改回旧版本号
```

离线/网络受限时可先在有网环境缓存 RPM，再用 `--offline` 安装。

卸载：

```bash
bash scripts/uninstall.sh                # 保留订阅与配置
bash scripts/uninstall.sh --purge-config # 连订阅/配置一起删除
```

## 排错

| 现象 | 处理 |
| --- | --- |
| 双击图标没反应 | 检查 `~/.local/share/applications/clash-verge.desktop` 的 `Exec=` 是否指向 `.../clash-verge-bazzite/app/usr/bin/clash-verge`；有 `update-desktop-database` 可执行它 |
| 提示缺少 `libwebkit2gtk-4.1` / `libayatana-appindicator-gtk3` | `sudo rpm-ostree install webkit2gtk4.1 libayatana-appindicator-gtk3` 后重启（Bazzite 45 通常已内置） |
| 设置页不显示“服务模式” | `bash scripts/service.sh status`；确认 unit active、`/run/clash-verge-service/service.sock` 存在；重启 GUI。**不要混用应用内 Install Service 和本脚本** |
| 显示 `Reinstall` / `VersionMismatch` | 服务或内核与 GUI 版本不匹配（dev 渠道两次/日构建常见）：重跑 `bash scripts/install.sh --channel dev --force` 会同步刷新二者 |
| `systemctl status` 出现 `status=203/EXEC` | SELinux 标签问题：`sudo semanage fcontext -a -t bin_t "/var/lib/clash-verge-service/(bin\|cores)(/.*)?" && sudo restorecon -RF /var/lib/clash-verge-service && sudo systemctl restart clash-verge-service`；脚本已自动处理 |
| `modinfo tun` 为空 / `/dev/net/tun` 不存在 | 当前内核缺驱动：`rpm-ostree upgrade` 后重启；自定义内核检查模块版本与 Secure Boot 签名 |
| TUN 打开后断网 | 先关闭 TUN 恢复；检查订阅的 DNS / `tun.stack`（system/mips/gvisor）、`strict-route`、防火墙；其余 VPN 先退出 |
| 应用内更新失败 | 正常：用户态安装不支持应用内更新，请用 `scripts/update.sh` |
| 下载慢/超时 / `github.com` 打不开 | 脚本已改为经 `api.github.com` 的资产接口下载（带官方 SHA256 校验），无需访问 github.com 网页 |
| GitHub API 403 / `API rate limit exceeded` | 匿名配额 60 次/小时；脚本会自动回退到已缓存的 release JSON，也可设置 `GITHUB_TOKEN` 提升配额 |
| `rpm-ostree status` 里出现 clash-verge | 说明曾用 layering 安装，先卸载并重启，避免与用户态安装冲突 |

## 安全说明

- 只从官方 GitHub Releases 获取安装包；脚本用 GitHub API 返回的 SHA256 校验每个 RPM。
- 测试版（`autobuild`）每天约 10:00 与 22:00 UTC 构建两次并覆盖同 tag 资产，稳定性不如正式版；
  升级后务必让脚本同步刷新服务与内核，否则 GUI 会因版本/摘要不匹配而拒绝服务模式。
- TUN 服务以 root 运行并读取用户提供的代理配置，这是上游设计；不要导入不可信的订阅。
- 本方案不提供任何代理节点，请自行准备订阅。

## 参考

- Bazzite 文档：Package Layering <https://docs.bazzite.gg/Installing_and_Managing_Software/rpm-ostree/>
- Bazzite 文档：Distrobox <https://docs.bazzite.gg/Installing_and_Managing_Software/Distrobox/>
- Clash Verge Rev 安装文档 <https://www.clashverge.dev/install.html>
- 官方 Releases（stable） <https://github.com/clash-verge-rev/clash-verge-rev/releases/latest>
- 官方 Releases（dev / autobuild） <https://github.com/clash-verge-rev/clash-verge-rev/releases/tag/autobuild>
- 上游服务安装器与 unit 模板 <https://github.com/clash-verge-rev/clash-verge-service-ipc>
- Fedora/SELinux `203/EXEC` 案例 <https://github.com/clash-verge-rev/clash-verge-rev/issues/7965>
