#!/usr/bin/env bash
# NOTE: Runs as root inside the systemd test container prepared by run-e2e.sh; needs VERSION and WITH_SERVER (true/false).
set -euo pipefail

: "${VERSION:?}" "${WITH_SERVER:?}"

client_deb=$(echo /e2e/debs/openssh-client-static_*.deb)
server_deb=$(echo /e2e/debs/openssh-server-static_*.deb)
client_takeover=/e2e/client.takeover
server_takeover=/e2e/server.takeover
static_root=/usr/lib/openssh-static
keys=/root/e2e-keys
known_hosts=/root/e2e-known_hosts
host=127.0.0.1
ssh_opts=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$known_hosts" -o IdentitiesOnly=yes -o ConnectTimeout=10)

step() { printf '\n=== %s\n' "$*"; }
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# NOTE: Usage: login KEY [SSH_BINARY]; succeeds when tester logs in with KEY.
login() {
    local key=$1 ssh_bin=${2:-ssh} who
    who=$(timeout 30 "$ssh_bin" "${ssh_opts[@]}" -i "$key" "tester@$host" whoami) || return 1
    [[ $who == tester ]]
}

login_with_retry() {
    for _ in $(seq 10); do
        login "$@" && return 0
        sleep 1
    done
    return 1
}

diversion_count() {
    dpkg-divert --list | grep -c " by $1\$" || true
}

ssh_service_exe() {
    readlink "/proc/$(systemctl show -p MainPID --value ssh.service)/exe"
}

assert_taken_over() {
    local list=$1 package=$2 path target
    while read -r path target; do
        [[ $(readlink "$path") == "$target" ]] || fail "$path does not point to $target"
        [[ $(dpkg-divert --listpackage "$path") == "$package" ]] || fail "$path is not diverted by $package"
        [[ -e $path.distrib ]] || fail "system file $path.distrib is missing"
    done < "$list"
    [[ $(diversion_count "$package") == "$(grep -c . "$list")" ]] || fail "unexpected number of diversions by $package"
    pass "$package took over $(grep -c . "$list") paths"
}

assert_released() {
    local list=$1 package=$2 path target
    while read -r path target; do
        [[ ! -L $path && -e $path ]] || fail "$path is not the system file"
        [[ -z $(dpkg-divert --listpackage "$path") ]] || fail "$path is still diverted"
        [[ ! -e $path.distrib ]] || fail "$path.distrib was left behind"
    done < "$list"
    [[ $(diversion_count "$package") == 0 ]] || fail "$package left diversions"
    pass "$package released all paths"
}

use_service_mode() {
    systemctl disable --now ssh.socket >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/ssh.service.d/00-socket.conf /etc/systemd/system/ssh.socket.d/addresses.conf
    systemctl daemon-reload
    systemctl enable --now ssh.service
    systemctl is-active --quiet ssh.service || fail "ssh.service is not active"
}

use_socket_mode() {
    systemctl disable --now ssh.service
    systemctl enable --now ssh.socket
}

expect_server_refused() {
    local reason=$1 output
    if output=$(apt-get install -y "$server_deb" 2>&1); then
        echo "$output"
        fail "server install was not refused ($reason)"
    fi
    grep -qF -- "$reason" <<<"$output" || { echo "$output"; fail "refusal does not mention: $reason"; }
    [[ $(diversion_count openssh-server-static) == 0 ]] || fail "refused install left diversions"
    [[ ! -L /usr/sbin/sshd ]] || fail "refused install took over /usr/sbin/sshd"
    dpkg --purge openssh-server-static >/dev/null
    pass "server install refused: $reason"
}

prepare() {
    step "prepare users, keys and the system sshd"
    useradd -m -s /bin/bash tester
    useradd -m -s /bin/bash pwuser
    echo 'pwuser:e2e-Passw0rd' | chpasswd
    install -d -m 0700 "$keys"
    ssh-keygen -q -t ed25519 -N '' -f "$keys/id_ed25519"
    install -d -m 0700 -o tester -g tester /home/tester/.ssh
    install -m 0600 -o tester -g tester "$keys/id_ed25519.pub" /home/tester/.ssh/authorized_keys
    head -c 1048576 /dev/urandom > /home/tester/payload
    chown tester:tester /home/tester/payload
    use_service_mode
    [[ $(getent shadow tester | cut -d: -f2) == '!'* ]] || fail "useradd did not leave tester locked"
    login "$keys/id_ed25519" || fail "baseline login with the system ssh and sshd failed"
    pass "baseline: $(ssh -V 2>&1)"
}

test_client() {
    step "client: install"
    apt-get install -y "$client_deb"
    assert_taken_over "$client_takeover" openssh-client-static
    grep -q "^OpenSSH_${VERSION}, " <<<"$(ssh -V 2>&1)" || fail "ssh -V does not report $VERSION"
    pass "$(ssh -V 2>&1)"

    step "client: the system ssh_config produces no warnings"
    if ! grep -Eiq '^[[:space:]]*GSSAPIAuthentication[[:space:]]+yes' /etc/ssh/ssh_config; then
        echo 'GSSAPIAuthentication yes' > /etc/ssh/ssh_config.d/e2e-gssapi.conf
    fi
    local config_errors
    # NOTE: -T keeps ssh from noting that the test has no terminal, which would mask real warnings.
    config_errors=$(ssh -T -G "$host" 2>&1 >/dev/null </dev/null) || fail "ssh -G failed: $config_errors"
    [[ -z $config_errors ]] || fail "ssh -G printed: $config_errors"
    pass "ssh -G is silent"

    step "client: ssh-keygen key types and signatures"
    local workdir types type
    workdir=$(mktemp -d)
    types=(ed25519 rsa)
    # NOTE: ML-DSA hybrid keys are on by default from 10.6, which is also the server package's version floor.
    [[ $WITH_SERVER == true ]] && types+=(mldsa44-ed25519)
    echo "message to sign" > "$workdir/msg"
    for type in "${types[@]}"; do
        ssh-keygen -q -t "$type" -N '' -f "$workdir/$type"
        rm -f "$workdir/msg.sig"
        ssh-keygen -q -Y sign -n file -f "$workdir/$type" "$workdir/msg"
        ssh-keygen -q -Y check-novalidate -n file -s "$workdir/msg.sig" < "$workdir/msg"
        pass "ssh-keygen $type: generate, sign, verify"
    done

    step "client: new ssh against the system sshd"
    login "$keys/id_ed25519" || fail "new ssh could not log in to the system sshd"
    pass "new ssh logs in to the system sshd $(dpkg-query -W -f '${Version}' openssh-server)"
}

test_server_refusals() {
    step "server: refused while ssh.socket is in use"
    use_socket_mode
    expect_server_refused "ssh.socket"
    use_service_mode

    step "server: refused when the new sshd rejects the configuration"
    echo 'NoSuchOptionE2E yes' > /etc/ssh/sshd_config.d/zz-e2e-bad.conf
    expect_server_refused "NoSuchOptionE2E"
    rm -f /etc/ssh/sshd_config.d/zz-e2e-bad.conf

    step "server: refused for a locked account with authorized keys"
    expect_server_refused "tester"
}

test_server_forced_install() {
    step "server: forced install with a locked account"
    local output since
    output=$(OPENSSH_STATIC_FORCE=1 apt-get install -y "$server_deb" 2>&1) || { echo "$output"; fail "forced install failed"; }
    echo "$output"
    if [[ $(getent shadow pwuser | cut -d: -f2) == "\$y\$"* ]]; then
        grep -q yescrypt <<<"$output" || fail "no yescrypt warning although pwuser has a yescrypt hash"
        pass "yescrypt warning shown"
    fi
    if grep -q AuthorizedKeysFile <<<"$output"; then
        fail "AuthorizedKeysFile warning shown although the system configuration uses the default"
    fi
    assert_taken_over "$server_takeover" openssh-server-static
    [[ $(ssh_service_exe) == "$static_root/sbin/sshd" ]] || fail "ssh.service runs $(ssh_service_exe)"
    pass "ssh.service runs the new sshd"

    since=$(date '+%Y-%m-%d %H:%M:%S')
    if login "$keys/id_ed25519"; then
        fail "locked account logged in without PAM"
    fi
    sleep 1
    grep -q 'User tester not allowed because account is locked' <<<"$(journalctl -u ssh.service --since "$since" --no-pager)" ||
        fail "sshd did not log the locked account"
    pass "locked account refused as documented"

    step "server: password login against a yescrypt hash (informational)"
    local askpass
    askpass=$(mktemp)
    printf '#!/bin/sh\necho e2e-Passw0rd\n' > "$askpass"
    chmod 0755 "$askpass"
    if SSH_ASKPASS=$askpass SSH_ASKPASS_REQUIRE=force DISPLAY=:0 timeout 30 setsid -w \
        ssh -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$known_hosts" \
        -o PreferredAuthentications=password -o NumberOfPasswordPrompts=1 "pwuser@$host" true </dev/null; then
        echo "info: password login for pwuser succeeded"
    else
        echo "info: password login for pwuser failed"
    fi
}

test_server_functions() {
    step "server: logins after unlocking the account"
    usermod -p '*' tester
    login "$keys/id_ed25519" || fail "ed25519 login failed"
    pass "ed25519 user key"
    ssh-keygen -q -t mldsa44-ed25519 -N '' -f "$keys/id_mldsa44_ed25519"
    cat "$keys/id_mldsa44_ed25519.pub" >> /home/tester/.ssh/authorized_keys
    login "$keys/id_mldsa44_ed25519" || fail "mldsa44-ed25519 login failed"
    pass "mldsa44-ed25519 user key"
    login "$keys/id_ed25519" /usr/bin/ssh.distrib || fail "the system ssh could not log in to the new sshd"
    pass "system ssh logs in to the new sshd"

    step "server: hybrid host key"
    local key hybrid_known_hosts
    ssh-keygen -q -t mldsa44-ed25519 -N '' -f /etc/ssh/ssh_host_mldsa44_ed25519_key
    # NOTE: Any HostKey line disables the default host keys, so the existing ones must be listed too.
    for key in /etc/ssh/ssh_host_rsa_key /etc/ssh/ssh_host_ecdsa_key /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_mldsa44_ed25519_key; do
        [[ -f $key ]] && echo "HostKey $key"
    done > /etc/ssh/sshd_config.d/e2e-hostkeys.conf
    systemctl restart ssh.service
    hybrid_known_hosts=$(mktemp)
    timeout 30 ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$hybrid_known_hosts" \
        -o HostKeyAlgorithms=ssh-mldsa44-ed25519 -o IdentitiesOnly=yes -i "$keys/id_ed25519" "tester@$host" true ||
        fail "could not connect with the hybrid host key"
    grep -q ' ssh-mldsa44-ed25519 ' "$hybrid_known_hosts" || fail "known_hosts did not record a hybrid host key"
    login "$keys/id_ed25519" || fail "the existing ed25519 host key stopped working"
    pass "hybrid host key served alongside the existing host keys"

    step "server: sftp and scp"
    local batch
    batch=$(mktemp)
    echo "get payload /tmp/e2e-sftp" > "$batch"
    timeout 60 sftp "${ssh_opts[@]}" -i "$keys/id_ed25519" -b "$batch" "tester@$host"
    cmp /home/tester/payload /tmp/e2e-sftp || fail "sftp download differs"
    timeout 60 scp "${ssh_opts[@]}" -i "$keys/id_ed25519" "tester@$host:payload" /tmp/e2e-scp
    cmp /home/tester/payload /tmp/e2e-scp || fail "scp download differs"
    timeout 60 scp "${ssh_opts[@]}" -i "$keys/id_ed25519" /tmp/e2e-scp "tester@$host:uploaded"
    cmp /tmp/e2e-scp /home/tester/uploaded || fail "scp upload differs"
    pass "sftp and scp transfers match"

    step "server: reload and reinstall"
    systemctl reload ssh.service
    login_with_retry "$keys/id_ed25519" || fail "login failed after reload"
    apt-get install -y --reinstall "$client_deb" "$server_deb"
    assert_taken_over "$client_takeover" openssh-client-static
    assert_taken_over "$server_takeover" openssh-server-static
    [[ $(ssh_service_exe) == "$static_root/sbin/sshd" ]] || fail "ssh.service runs $(ssh_service_exe) after reinstall"
    login "$keys/id_ed25519" || fail "login failed after reinstall"
    pass "reload and reinstall keep the takeover working"
}

test_server_removal() {
    step "server: removal keeps open sessions and restores the system sshd"
    rm -f /etc/ssh/sshd_config.d/e2e-hostkeys.conf
    systemctl restart ssh.service
    timeout 90 ssh "${ssh_opts[@]}" -i "$keys/id_ed25519" "tester@$host" 'sleep 40' </dev/null &
    local session=$!
    sleep 2
    kill -0 "$session" 2>/dev/null || fail "the long-running session did not start"
    apt-get remove -y openssh-server-static
    assert_released "$server_takeover" openssh-server-static
    [[ $(ssh_service_exe) == /usr/sbin/sshd ]] || fail "ssh.service runs $(ssh_service_exe) after removal"
    kill -0 "$session" 2>/dev/null || fail "the open session was dropped by the removal"
    wait "$session" || fail "the open session ended with an error"
    login "$keys/id_ed25519" || fail "login to the restored system sshd failed"
    pass "system sshd restored, open session survived"
}

test_client_removal() {
    step "client: removal restores the system client"
    apt-get remove -y openssh-client-static
    assert_released "$client_takeover" openssh-client-static
    if grep -q "^OpenSSH_${VERSION}, " <<<"$(ssh -V 2>&1)"; then
        fail "ssh still reports $VERSION after removal"
    fi
    login "$keys/id_ed25519" || fail "the system ssh could not log in after removal"
    [[ $(dpkg-divert --list | grep -c 'by openssh-.*-static$' || true) == 0 ]] || fail "diversions left after removal"
    pass "system client restored: $(ssh -V 2>&1)"
}

prepare
test_client
if [[ $WITH_SERVER == true ]]; then
    test_server_refusals
    test_server_forced_install
    test_server_functions
    test_server_removal
fi
test_client_removal
step "all end-to-end checks passed"
