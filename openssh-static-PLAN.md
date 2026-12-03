# openssh-static：OpenSSH 新版 deb 的自动构建与发布

状态：v3 已实现，尚未在 GitHub Actions 上运行过。日期：2026-12-04。
v3 的改动：客户端与服务端都改为 musl 静态链接；包装好就生效，直接使用现有的 `/etc/ssh` 配置、主机密钥与 `ssh.service`，不需要改任何配置。
文中标有「待确认」的内容，是我没有核实过、实现时必须先验证的假设。

## 1. 目标

1. 从 OpenSSH 上游源码构建客户端与服务端，全部静态链接，不依赖目标系统的任何库。同一个 deb 在 Ubuntu 22.04 和 24.04 上都能装。
2. 包的行为像一个完整的发行版包：`apt install` 后，`ssh`、`sshd` 等命令就是新版，读取的仍是现有的 `/etc/ssh/ssh_config`、`/etc/ssh/sshd_config`、主机密钥和 `~/.ssh`，由现有的 `ssh.service` 启动。不需要改任何配置文件。
3. `apt remove` 后恢复为系统自带的 OpenSSH，不留痕迹。
4. GitHub Actions 定时检查上游新版本，自动构建、测试，经人工批准后发布到本仓库的 Release。
5. 每个版本的来源可验证：上游签名校验通过，产物可追溯到某次公开的构建。

### 目标机器

| 机器 | 系统 | 现有 OpenSSH | 需要 |
|---|---|---|---|
| 本机 WSL | Ubuntu 24.04 | 客户端 9.6p1 | 客户端 |
| 服务器 | Ubuntu 22.04 | 8.9p1-3ubuntu0.18 | 客户端和服务端 |

为什么服务器必须升级：`ssh-mldsa44-ed25519` 在 OpenSSH 10.4 才作为实验功能出现，10.6 才默认启用。8.9 的 sshd 不认这种密钥。

### 非目标

- 不支持 FIDO 安全密钥、PKCS#11、Kerberos/GSSAPI、基于主机的认证。
- 不支持 PAM。静态程序无法加载系统的 PAM 模块，代价见 3.5。
- 不卸载系统的 openssh 包，不用 apt 的 `Conflicts` 或 `Replaces`。
- 不做 Debian 源码包重打包，不追求进入官方仓库。

## 2. 已核实的事实

| 事实 | 来源与方法 |
|---|---|
| 上游最新版 10.6p2，发布于 2026-11-05 | openssh.com 发布说明、CDN 目录列表 |
| 上游分发目录有 `.tar.gz` 和 `.tar.gz.asc`，公钥文件在上一级目录的 `RELEASE_KEY.asc` | 本次会话下载成功 |
| 10.6p2 签名校验通过，签名密钥指纹为 `7168B983815A5EEF59A4ADFD2A3F414E736060BA`（Damien Miller） | 本次会话用隔离的 GNUPGHOME 实测 |
| 该指纹有独立来源：Debian `openssh 1:10.6p2-1` 源码包里的 `debian/upstream/signing-key.asc` 包含同一个指纹 | 本次会话从 sources.debian.org 下载后导入核对 |
| 上游 `RELEASE_KEY.asc` 里有五把公钥。校验时必须比对签名实际使用的密钥指纹，不能只看签名是否有效 | 本次会话导入后列出 |
| 10.6p2 源码包 sha256 为 `9ae44872090cf2f06b3cf9ff147e7f16f309671340763ed2f99248398ae29d5b` | 本次会话实测 |
| 10.6p2 修复了一个密码认证绕过漏洞，影响构建和运行时都关闭 PAM 的 Linux 系统，概述特别点出 musl | OpenSSH 10.6p2 发布说明 |
| 10.x 的 sshd 拆成 `sshd`、`sshd-session`、`sshd-auth` 三个程序 | OpenSSH 发布说明 |
| sshd 自带 systemd 通知实现（`openbsd-compat/port-linux.c`），不依赖 libsystemd，所以 22.04 的 `Type=notify` 单元可以直接用 | 本次会话读源码 |
| 客户端遇到没编进去的选项时，打印 `Unsupported option` 错误并继续运行 | 本次会话读 `readconf.c` |
| 服务端遇到没编进去的选项时，只在日志里记一条 INFO，继续运行 | 本次会话读 `servconf.c` |
| Ubuntu 22.04 默认 `/etc/ssh/ssh_config` 在 `Host *` 下启用了 `GSSAPIAuthentication yes` | Launchpad jammy-updates 分支 |
| Ubuntu 22.04 默认 `sshd_config` 启用 `UsePAM yes`，sftp 路径为 `/usr/lib/openssh/sftp-server`，并 `Include /etc/ssh/sshd_config.d/*.conf` | Launchpad jammy-updates 分支 |
| Ubuntu 22.04 的 `ssh.service` 用 `/usr/sbin/sshd -t` 预检，`/usr/sbin/sshd -D $SSHD_OPTS` 启动，`Type=notify`，`RuntimeDirectory=sshd`，`KillMode=process` | Launchpad jammy-updates 分支 |
| Ubuntu 的编译参数：`--libexecdir=/usr/lib/openssh`、`--with-privsep-path=/run/sshd`、`--with-pid-dir=/run`、默认 PATH 为 `/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games` | Launchpad `debian/rules` |
| 不启用 PAM 时，sshd 把 shadow 密码字段以 `!` 开头的账户视为锁定，公钥登录也拒绝 | 本次会话读 `auth.c` 与 `platform.c` |
| 现成的静态构建方案：Alpine 容器、clang、`openssl-libs-static`、`zlib-static`、`LDFLAGS=-static`、`PKG_CONFIG="pkg-config --static"` | 读过 supriyo-biswas/static-builds 的 `openssh/build.sh` |
| 3.4 的 GSSAPI 补丁有效：未打补丁的客户端对 Ubuntu 默认配置的两个 GSSAPI 选项各报一行 `Unsupported option`，打补丁后只在 `-v` 下出现 `Deprecated option` | 本次会话在本机用 `--without-openssl` 编译 10.6p2 对比 |
| 补丁的 `sed -E` 写法在 Alpine 3.24 的 busybox 上同样生效 | 本次会话用 Alpine minirootfs 里的 busybox 实测 |
| 接管与撤销逻辑在真实的 dpkg-divert 上行为正确：重复执行幂等，撤销后系统文件原样恢复，与其他包的转移冲突时报错退出 | 本次会话用临时的 dpkg 数据目录实测 |
| 没有终端时，`ssh -G` 会多打一行「Pseudo-terminal will not be allocated」，加 `-T` 可消除 | 本次会话实测，测试里已处理 |
| 工作流所需官方 Action 的提交哈希：checkout v7.0.1 `3d3c42e5aac5ba805825da76410c181273ba90b1`，upload-artifact v7.0.2 `cf430e030ddbb5b0abf93d22962f4752f3646cd9`，download-artifact v8.0.2 `9000827ccba6bdab643e8b6fd33ac0654aef8333`，attest-build-provenance v4.2.2 `4d101475d8b20a2381f78447822ac1eab6504dd8` | 本次会话按标签浅克隆后核对 |

### 未核实

- 容器构建与端到端测试都没有实际运行过。本机的沙箱不允许用户命名空间，podman 起不了容器，所以第一次运行工作流就是第一次验证。
- musl 的 `crypt()` 不支持 yescrypt。Ubuntu 22.04 新建或改过的密码大概率是 yescrypt 哈希。两者叠加时，静态 sshd 的密码登录会失败，见 3.5。端到端测试会把实际结果打印出来，但不作为通过条件。
- Ubuntu 24.04 默认用 `ssh.socket` 做套接字激活，依赖 Ubuntu 给 sshd 打的补丁，上游 sshd 可能不支持。所以 `ssh.socket` 启用时拒绝安装服务端包；改回 `ssh.service` 方式后可以安装。
- 静态 musl 版 seccomp 沙箱在 22.04 内核上是否正常。构建时要求启用 seccomp，端到端测试的登录会实际用到它。
- 用 API 重新启用工作流能否重置 GitHub 的 60 天停用计时。
- 你的服务器是什么架构，是否有带外控制台，是否用密码登录、LDAP 或 sssd，登录用户的 shadow 密码字段是否以 `!` 开头。
- GitHub 免费 arm64 运行器是否对你的仓库可用，取决于仓库是否公开。

## 3. 关键设计决定

### 3.1 全部 musl 静态链接

glibc 的静态链接在用户名查询和域名解析上依赖运行时加载的 NSS 模块，所以不可靠。
musl 在 Alpine 容器里构建，静态二进制不依赖系统库，同一个 deb 在 22.04 和 24.04 上通用。
同一次构建同时产出客户端和服务端程序，再分别打成两个 deb。
服务端版本下限为 10.6p2，低于它的版本只发客户端。

### 3.2 编译期路径与 Ubuntu 一致

| 参数 | 值 | 作用 |
|---|---|---|
| `--prefix` | `/usr/lib/openssh-static` | 程序本体的位置 |
| `--sysconfdir` | `/etc/ssh` | 读取现有配置与主机密钥 |
| `--with-privsep-path` | `/run/sshd` | 与 `ssh.service` 的 `RuntimeDirectory=sshd` 对应 |
| `--with-pid-dir` | `/run` | 与系统 sshd 相同 |
| `--with-default-path`、`--with-superuser-path` | 与 Ubuntu `debian/rules` 相同 | 登录后的 PATH 与原来一致 |
| `--with-xauth` | `/usr/bin/xauth` | 与 Ubuntu 相同 |
| `--disable-security-key`、`--disable-pkcs11` | | 静态构建不支持 |

不需要自维护的路径补丁。

### 3.3 用 dpkg-divert 接管系统命令

系统的 openssh 包保留安装，我们用 dpkg 的文件转移机制，把系统的同名文件改名让开，再放上指向新版的符号链接。
这是 Debian 打包的标准做法，dpkg 会记录每一条转移。

| 路径 | 系统文件改名为 | 链接指向 |
|---|---|---|
| `/usr/bin/ssh`、`scp`、`sftp`、`ssh-add`、`ssh-agent`、`ssh-keygen`、`ssh-keyscan` | 原路径加 `.distrib` | `/usr/lib/openssh-static/bin/` 下的同名程序 |
| `/usr/sbin/sshd` | `/usr/sbin/sshd.distrib` | `/usr/lib/openssh-static/sbin/sshd` |
| `/usr/lib/openssh/sftp-server` | `/usr/lib/openssh/sftp-server.distrib` | `/usr/lib/openssh-static/libexec/sftp-server` |

这样做的好处：

- `ssh.service`、`/etc/ssh/sshd_config` 里的 sftp 路径、systemd 用户级的 `ssh-agent.service`、`ssh-copy-id` 都不用改，自动用上新版。
- 系统源里 8.9 的安全更新照常安装，只会更新改了名的文件，不会把新版覆盖回去。
- `apt remove` 时撤销转移，系统文件原样回来。

不接管的文件：`ssh-keysign`（带 setuid，只用于基于主机的认证）、`ssh-sk-helper`、`ssh-pkcs11-helper`、`ssh-copy-id`、手册页。手册页放在 `/usr/lib/openssh-static/share/man`，用 `man -M` 查看。

程序本体不直接放在 `/usr/bin`，而是由安装脚本在检查通过后才建链接。原因见 3.6：服务端必须先用新程序检查现有配置，通过了才能切换。

### 3.4 客户端读取系统配置时的一处补丁

Ubuntu 默认的 `/etc/ssh/ssh_config` 启用了 `GSSAPIAuthentication yes`。没有 GSSAPI 的客户端每次运行都会打印一行 `Unsupported option` 错误。
在 `ssh_config.d` 里加覆盖配置没用，因为那一行仍然会被解析。

做法：构建时对 `readconf.c` 做一处最小改动，让未编译 GSSAPI 时的 GSSAPI 系列选项按「已弃用」处理，只在调试级别输出。
构建脚本在改动后检查替换次数，上游代码变了就构建失败，不会悄悄失效。
其他「Unsupported option」保持原样，它们说明配置里真有用不了的选项。

### 3.5 服务端没有 PAM 的代价

你的 `sshd_config` 里的 `UsePAM yes` 会被忽略，只在日志里记一条 INFO。配置不用改，但下面这些行为会变：

| 变化 | 影响 | 处理 |
|---|---|---|
| shadow 密码字段以 `!` 开头的账户被视为锁定，公钥登录也被拒绝 | 云服务器上 cloud-init 建的默认用户常常是这种状态，会直接登不上 | 安装时检查，见 3.6 |
| 密码校验改用 musl 的 `crypt()`，不支持 yescrypt（待确认） | 密码登录失败，公钥登录不受影响 | 安装时检查并警告；如需密码登录，构建时静态链接 libxcrypt，见 D3 |
| 没有 `pam_systemd` | SSH 会话不注册到 logind，`XDG_RUNTIME_DIR` 不设置，`systemctl --user` 不可用 | 记录在 Release 说明里 |
| 没有 `pam_env` | 不读 `/etc/environment` 与 `/etc/default/locale`，客户端没传 `LANG` 时语言环境为空 | 记录在 Release 说明里 |
| 没有 `pam_limits`、`pam_loginuid`、`pam_motd` | `limits.conf` 不生效，审计 loginuid 不设置，不显示 Ubuntu 的动态登录提示 | 记录在 Release 说明里 |
| musl 不支持 NSS | LDAP、sssd 管理的用户无法解析 | 安装时无法可靠检测，需要你确认 |

账户过期检查不依赖 PAM，sshd 自己读 shadow 处理。

### 3.6 安装与卸载流程

客户端包 `postinst`：

1. 对每个要接管的路径，执行 `dpkg-divert --rename` 并建链接。

服务端包 `postinst`，任何一步失败都退出，不做转移，系统的 sshd 保持原样：

1. 拒绝条件：`ssh.socket` 处于启用状态。
2. 用新程序检查现有配置：`/usr/lib/openssh-static/sbin/sshd -t -f /etc/ssh/sshd_config`。8.9 与 10.6 之间删掉的选项、DSA 主机密钥、Ubuntu 专有选项都会在这里报出来。
3. 列出有可登录 shell、`~/.ssh/authorized_keys` 非空、且 shadow 密码字段以 `!` 开头的账户。有这样的账户时拒绝启用，提示原因和处理办法。设置环境变量 `OPENSSH_STATIC_FORCE=1` 可以跳过，用法是 `sudo env OPENSSH_STATIC_FORCE=1 apt install ...`。`AuthorizedKeysFile` 不是默认值时打印警告，提示检查不完整。
4. `sshd -T` 显示允许密码登录、且存在 yescrypt 哈希时，打印警告，不拒绝。
5. 执行转移并建链接。
6. 如果 `ssh.service` 正在运行，立即重启它。旧的 8.9 监听进程会为每个新连接重新执行 `/usr/sbin/sshd`，切换后不重启，新连接会失败。重启不会断开已有会话，因为单元用的是 `KillMode=process`。
7. 重启失败时自动撤销转移，再重启一次，回到系统的 sshd，安装报错退出。

升级本包时同样跑这些检查。升级后检查不通过，会先撤销已有的转移并重启，回到系统的 sshd。

链接由安装脚本创建，不是 deb 里的文件。dpkg 只记录转移，`dpkg -S /usr/bin/ssh` 会显示「diversion by openssh-client-static」。另一个包已经转移了同一个路径时，安装报错退出。

`prerm`：

- 升级时不做任何事，转移保留。
- 卸载时删除链接，撤销转移。服务端卸载后重启 `ssh.service`，回到 8.9。重启失败时只打印警告，不阻止卸载，否则会卡在半卸载状态。

服务端包依赖系统的 `openssh-server`，借用它提供的 `sshd` 系统用户、`ssh.service`、主机密钥和配置文件。客户端包不依赖任何包。

### 3.7 版本号与包名

| 包 | 名称 | 版本示例 | 架构 |
|---|---|---|---|
| 客户端 | `openssh-client-static` | `10.6p2-1` | amd64，arm64 |
| 服务端 | `openssh-server-static` | `10.6p2-1` | amd64，arm64 |

静态链接后两个发行版用同一个包，不再带发行版后缀。
同一个上游版本重新打包时，修订号加一。Git 标签与 Release 名为 `v10.6p2-1`。
所有 deb 都用 `dpkg-deb -Zxz` 打包。

## 4. 仓库结构

```
openssh-static/
  openssh-static-PLAN.md
  UPSTREAM_KEY_FPR            上游签名密钥指纹，一行，作为信任锚点
  build/
    detect.sh                 决定是否构建、构建哪个版本与修订号
    fetch-verify.sh           下载并校验上游源码
    alpine-deps.sh            安装构建依赖，输出静态链接进程序的库的版本
    build-static.sh           在 Alpine 容器里运行，打补丁、编译、检查静态链接，产出安装树
    make-deb.sh               把安装树打成客户端与服务端两个 deb
    release-notes.sh          生成 Release 说明
  deb/
    common/takeover.sh        转移与撤销的公共函数，打包时拼进安装脚本
    client/                   control.in, files, takeover.list, postinst, prerm
    server/                   control.in, files, takeover.list, postinst, prerm
  test/
    Dockerfile                带 systemd 与系统 openssh 的 Ubuntu 测试镜像
    run-e2e.sh                在运行器上启动测试容器
    e2e.sh                    容器内的端到端测试
  .github/workflows/
    release.yml               定时检测、构建、测试、发布
```

## 5. 自动化流程

`release.yml` 有两种触发方式：每日定时，以及手动触发并可指定版本与修订号。

### 5.1 检测

1. 读取 `https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/` 的目录列表，取版本号最高的 `openssh-*.tar.gz`。
2. 版本号必须匹配正则 `^[0-9]+\.[0-9]+p[0-9]+$`，修订号必须是正整数，不匹配直接失败。
3. 定时触发时，该版本没有发布过就以修订号 1 构建。
4. 已经发布过时，在固定的 Alpine 镜像里安装依赖，把 OpenSSL、zlib、musl 的当前版本与最新 Release 里的 `BUILDINFO-amd64` 比较。不同就把修订号加一重建，相同就结束。Release 里缺少 `BUILDINFO-amd64` 也视为不同。
5. 手动触发时可以指定版本和修订号，默认是上游最新版与修订号 1。该修订号已发布时失败。
6. 版本不低于 10.6p2 时才构建服务端包。

### 5.2 构建

| 任务 | 环境 | 产物 |
|---|---|---|
| amd64 | Alpine 容器，`ubuntu-24.04` 运行器 | 客户端 deb，10.6p2 起另有服务端 deb |
| arm64 | Alpine 容器，`ubuntu-24.04-arm` 运行器 | 同上 |

每个任务的步骤：

1. 下载 `.tar.gz`、`.tar.gz.asc` 与上游 `RELEASE_KEY.asc`。
2. 在隔离的 GNUPGHOME 里导入密钥，验证签名，并确认签名使用的密钥指纹等于仓库里的 `UPSTREAM_KEY_FPR`。任何一步失败都终止。
3. Alpine 镜像固定为 `alpine:3.24.4` 加摘要，不用 latest。
4. 打 3.4 的补丁，编译，确认 OpenSSL 与 seccomp 沙箱已启用，检查所有程序确为静态链接、不含构建目录路径，`ssh -V` 与 `sshd -V` 版本正确。
5. `make install` 时去符号，打成 deb，连同 `BUILDINFO-架构` 上传为产物。

### 5.3 测试

见第 6 节。amd64 与 arm64 各自在 `ubuntu:22.04` 和 `ubuntu:24.04` 上跑一遍，共四个任务，全部通过才进入发布。

### 5.4 发布

1. 发布任务绑定名为 `release` 的 GitHub Environment，设置必需审批人，实现发布前人工批准。这个 Environment 要在仓库设置里手动创建，否则 GitHub 会自动创建一个没有审批人的，发布不再等批准。
2. 只在 `main` 分支上发布。
3. 重新校验上游源码，汇总所有 deb、`SHA256SUMS` 与 `BUILDINFO-*`，创建 Release。
4. 对 deb 生成构建来源证明，用户可以用 `gh attestation verify` 校验。
5. Release 说明写明上游版本、上游签名指纹、源码包 sha256、构建所用的提交、静态链接的库版本，以及 3.5 的行为变化。
6. 定时触发时另有一个任务调用 API 重新启用本工作流，用来保活。

### 5.5 工作流安全要求

- 第三方 Action 固定到完整提交哈希，见第 2 节。
- 工作流默认权限为只读，只有发布任务单独申请 `contents: write`、`id-token: write`、`attestations: write`。
- 只在默认分支上发布。
- 所有来自网络或手动输入的字符串，经校验后用环境变量传入脚本，不直接拼进命令。

## 6. 测试

### 6.1 产物检查，在 Alpine 构建容器里

- 所有程序都是静态链接，没有程序解释器与动态库依赖。
- `ssh -V` 与 `sshd -V` 输出的版本与目标版本一致。

### 6.2 端到端测试，在带 systemd 的容器里

`test/run-e2e.sh` 用固定摘要的 Ubuntu 镜像装好 systemd 与系统自带的 openssh，以特权容器启动 systemd，再在容器里运行 `test/e2e.sh`。`ssh.service` 是真实的 systemd 服务，安装、重启、重载、卸载都走和服务器上一样的路径。所有登录都从容器内连 127.0.0.1。失败时打印容器的 journal。

测试账户 tester 由 `useradd` 创建，shadow 字段是 `!`，并配有公钥。另一个账户 pwuser 用 `chpasswd` 设密码，得到系统默认的哈希。

客户端：

- 基线：系统 ssh 登录系统 sshd 成功。tester 虽然是 `!`，有 PAM 时仍可公钥登录。
- 安装后七个路径都指向新版，转移数量正好是七条，系统文件改名保留，`ssh -V` 是目标版本。
- 用 Ubuntu 原样的 `/etc/ssh/ssh_config` 运行 `ssh -T -G`，标准错误为空。
- `ssh-keygen` 生成 ed25519、rsa，10.6p2 起还有 `mldsa44-ed25519`，每种都做 `-Y sign` 与 `-Y check-novalidate`。
- 新客户端登录系统自带的 sshd 成功。

服务端，10.6p2 起：

- `ssh.socket` 启用时安装被拒绝。
- `sshd_config.d` 里有错误选项时安装被拒绝，报错信息里有该选项名。
- tester 被锁定且有公钥时安装被拒绝。
- 以上三种拒绝后，都确认没有留下转移，`/usr/sbin/sshd` 仍是系统文件。
- 用 `OPENSSH_STATIC_FORCE=1` 强制安装。pwuser 是 yescrypt 哈希时，输出里有 yescrypt 警告。`ssh.service` 的主进程是新版 sshd。tester 登录被拒，journal 里有「account is locked」。
- pwuser 的密码登录结果只打印，不判定。
- 解锁 tester 后，ed25519 与 `mldsa44-ed25519` 用户密钥登录成功，系统自带的旧客户端也能登录。
- 加混合主机密钥并列出原有主机密钥后，客户端用混合算法连接成功，原有主机密钥照常可用。
- `sftp` 下载、`scp` 下载与上传，内容逐字节一致。
- `systemctl reload ssh` 与两个包的 `--reinstall` 后仍然正常，转移不重复。
- 保持一个长连接会话时卸载服务端包：转移撤销，`ssh.service` 回到系统 sshd，长连接会话正常结束，再登录成功。

收尾：卸载客户端包，转移全部撤销，`ssh -V` 回到系统版本，系统 ssh 登录成功。

24.04 上测试开始时先把 sshd 改为 `ssh.service` 方式，其余步骤与 22.04 相同。

## 7. 信任模型与残余风险

| 环节 | 保护 | 剩余风险 |
|---|---|---|
| 源码来源 | 上游 GPG 签名，加仓库内固定、已有两个独立来源的指纹 | 上游换密钥时构建会失败，需要人工更新 |
| 构建环境 | Alpine 镜像按摘要固定，Action 固定哈希 | 静态链接的 OpenSSL 与 musl 来自 Alpine，我们重新构建才会更新 |
| 产物 | 构建来源证明，`SHA256SUMS`，人工批准发布 | 你信任的是 GitHub Actions 和你自己的仓库 |
| 更新 | 每日定时检测 | 见下 |

需要注意的点：

- **服务器可能把自己锁在门外。** 这是本方案最严重的风险。安装时的三道检查能挡住已知的配置不兼容和锁定账户，但挡不住所有情况。上线时保持一个旧会话不关，问题出现时在旧会话里 `apt remove` 回退。
- **OpenSSL 与 musl 的安全更新要靠重建。** 两者都静态链接在程序里，服务端也一样。每日检测会对比 Alpine 里这些库的版本，变化时递增修订号重建，但仍要等你批准发布、再手动安装。
- **没有 apt 自动更新。** 第一版需要手动下载新版 deb 安装。要自动更新，要做 apt 仓库，见第 10 节。
- **定时任务可能被停用。** GitHub 对 60 天内没有仓库活动的公开仓库会停用定时工作流。工作流里有保活任务，但它是否有效未核实，可以再在日历里设个提醒。
- **手动触发也会走到发布。** 用旧版本试跑时，在审批环节拒绝即可，否则会发布一个旧版本的 Release。
- **服务端是你自己维护的安全关键程序。** OpenSSH 的漏洞修复要靠我们的流水线及时发布。
- **10.6p2 刚修过的漏洞正好针对 musl 且无 PAM 的配置。** 版本下限能保证不发有漏洞的版本，但这类配置被上游测试得较少，以后可能还会出现类似问题。

## 8. 服务器上线流程

我的 shell 不能运行 ssh、sudo，这些步骤由你在服务器上执行。

前提：

- 有带外控制台，或者能对服务器做快照。
- 整个过程保持一个已登录的旧会话不关闭。

步骤：

1. 在旧会话里安装两个包：`sudo apt install ./openssh-client-static_*.deb ./openssh-server-static_*.deb`。检查不通过时安装失败，系统不变，按提示处理后重试。
2. 安装成功后 `ssh.service` 已重启为新版。旧会话不受影响。
3. 在本机新开终端，用现有 ed25519 密钥登录，试一次 `sftp` 与 `scp`。失败就在旧会话里 `sudo apt remove openssh-server-static`，立即回到 8.9。
4. 生成混合主机密钥：`sudo ssh-keygen -t mldsa44-ed25519 -f /etc/ssh/ssh_host_mldsa44_ed25519_key -N ''`。在 `/etc/ssh/sshd_config.d/` 里新建一个文件，用 `HostKey` 列出现有的 `/etc/ssh/ssh_host_rsa_key`、`ssh_host_ecdsa_key`、`ssh_host_ed25519_key`，再加上新的混合密钥。只写混合密钥一行会让 sshd 不再加载默认主机密钥，旧客户端会报主机密钥变化或连不上。先 `sudo sshd -t`，再 `sudo systemctl restart ssh`。这一步是为了用上新功能，不是安装的前提。注意：8.9 不认这种密钥，回退前先删掉这个文件。
5. 在本机生成混合用户密钥，把公钥追加到服务器的 `authorized_keys`，保留原有的 ed25519 公钥，再用混合密钥登录一次。

## 9. 决定与待确认事项

已按建议实现的决定：

| 编号 | 问题 | 实现 |
|---|---|---|
| D1 | 仓库公开还是私有 | 按公开仓库设计。私有仓库用不了免费 arm64 运行器，Environment 审批人与构建来源证明也需要付费套餐 |
| D2 | 接管方式 | dpkg-divert，见 3.3 |
| D3 | 服务端是否需要密码登录 | 不支持 yescrypt，只用公钥。以后需要时再静态链接 libxcrypt |
| D4 | 客户端 GSSAPI 补丁 | 采用，见 3.4 |
| D5 | 架构 | 客户端与服务端都出 amd64 与 arm64。同一次构建同时产出两者，没有额外成本 |
| D6 | 发布前人工批准 | 需要，通过 `release` Environment |

第一次运行前你要在 GitHub 上做的设置：

- 推送到名为 `main` 的默认分支。
- 在 Settings 的 Environments 里创建 `release`，加上必需审批人（你自己），部署分支限制为 `main`。

需要你回答的事实：

- 服务器的 CPU 架构。
- 是否有带外控制台或快照能力。
- 现在是否用密码登录，是否用 LDAP、sssd 或双因素。
- 你登录服务器用的账户，在 `/etc/shadow` 里密码字段是否以 `!` 开头。可以用 `sudo getent shadow 用户名 | cut -d: -f2 | cut -c1` 查看。
- 是否依赖 SSH 会话里的 `systemctl --user`、`/etc/environment` 或 `limits.conf`。

## 10. 分阶段任务

### 阶段 1：构建与客户端

- [x] 独立确认上游签名指纹。
- [x] 写 `UPSTREAM_KEY_FPR`、`fetch-verify.sh`、`build-static.sh`，含 GSSAPI 补丁与静态检查。
- [x] 写客户端 `control.in`、`postinst`、`prerm` 与 `make-deb.sh`。
- [x] 写端到端测试。
- [ ] 手动触发工作流，在 WSL 上安装，确认 `ssh -V` 与现有配置下没有多余输出。

### 阶段 2：服务端

- [x] 写服务端 `control.in`、`postinst`、`prerm`，含 3.6 的三道检查。
- [x] 端到端测试覆盖服务端。
- [ ] 按第 8 节在服务器上线。

### 阶段 3：自动化

- [x] 加每日定时检测与版本比较。
- [x] 加人工批准、Release 发布、`SHA256SUMS`、构建来源证明。
- [x] 加 Alpine 里静态链接库的版本对比，变化时重建。
- [x] 加定时任务保活。
- [ ] 在 GitHub 上创建 `release` Environment 并设审批人。
- [ ] 手动触发 10.5p1，确认只产出客户端包，审批时拒绝发布。
- [ ] 手动触发 10.6p2，四个端到端任务全部通过后批准发布。

### 阶段 4：可选

- [ ] 做签名的 apt 仓库，用 GitHub Pages 托管，让 `apt upgrade` 自动更新。
- [ ] 评估支持 FIDO 安全密钥，需要静态链接 libfido2 及其依赖。

## 11. 使用方式预览

```
gh release download v10.6p2-1 -R <你的账号>/openssh-static -p '*amd64.deb' -p SHA256SUMS
gh attestation verify openssh-client-static_10.6p2-1_amd64.deb -R <你的账号>/openssh-static
sudo apt install ./openssh-client-static_10.6p2-1_amd64.deb
ssh -V
ssh-keygen -t mldsa44-ed25519 -f ~/.ssh/id_mldsa44_ed25519
```

服务器额外安装 `openssh-server-static_10.6p2-1_amd64.deb`，之后按第 8 节操作。
