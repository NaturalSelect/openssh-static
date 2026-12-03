#!/usr/bin/env bash
# NOTE: Usage: release-notes.sh VERSION REVISION SOURCE_SHA256 DIST_DIR REASON; prints Markdown release notes.
set -euo pipefail

version=$1
revision=$2
source_sha256=$3
dist_dir=$4
reason=$5

repo_root=$(cd "$(dirname "$0")/.." && pwd)
fingerprint=$(tr -d ' \n' < "$repo_root/UPSTREAM_KEY_FPR")
tag=v$version-$revision
repo_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY

cat <<EOF
OpenSSH $version 的静态链接 deb，打包修订号 $revision。本次构建原因：$reason。

## 来源

| 项目 | 值 |
|---|---|
| 上游源码 | \`openssh-$version.tar.gz\` |
| 源码 sha256 | \`$source_sha256\` |
| 上游签名密钥指纹 | \`$fingerprint\` |
| 构建提交 | [\`$GITHUB_SHA\`]($repo_url/commit/$GITHUB_SHA) |
| 构建记录 | $repo_url/actions/runs/$GITHUB_RUN_ID |

静态链接进程序的 Alpine 库版本：

EOF

for buildinfo in "$dist_dir"/BUILDINFO-*; do
    echo "- ${buildinfo##*/BUILDINFO-}：$(paste -sd' ' "$buildinfo")"
done

cat <<EOF

## 安装与校验

\`\`\`
gh release download $tag -R $GITHUB_REPOSITORY -p '*amd64.deb' -p SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS
gh attestation verify openssh-client-static_$version-${revision}_amd64.deb -R $GITHUB_REPOSITORY
sudo apt install ./openssh-client-static_$version-${revision}_amd64.deb
\`\`\`

安装后 \`/usr/bin\` 下的 ssh 等命令通过 dpkg-divert 指向本构建，系统自带的版本改名为 \`*.distrib\` 保留。\`apt remove\` 即恢复。
EOF

if compgen -G "$dist_dir/openssh-server-static_*.deb" >/dev/null; then
    cat <<'EOF'

## 服务端行为变化

服务端包接管 `/usr/sbin/sshd` 与 `/usr/lib/openssh/sftp-server`，沿用现有的 `sshd_config`、主机密钥与 `ssh.service`。它不支持 PAM：

- `UsePAM` 被忽略。shadow 密码字段以 `!` 开头的账户被拒绝登录，公钥也不行。安装时检查到这种账户会拒绝安装。
- 使用 yescrypt 哈希的密码无法校验，只能用公钥登录。
- SSH 会话不经过 `pam_systemd`、`pam_env`、`pam_limits`、`pam_motd`：没有 `XDG_RUNTIME_DIR` 与 `systemctl --user`，不读 `/etc/environment`，`limits.conf` 不生效。
- `ssh.socket` 启用时拒绝安装。

上线时保持一个已登录的会话不关。出问题时在该会话里执行 `sudo apt remove openssh-server-static`，回到系统自带的 sshd。回退前先删掉 8.9 不认识的 `HostKey` 行，例如 mldsa44-ed25519。
EOF
fi
