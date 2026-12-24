#!/bin/bash
# The phone's connection against a real OpenSSH server. ONLY in a throwaway Linux container, as root: it makes a user
# (aerehost) and starts two servers on 127.0.0.1 and 127.0.0.2, port 2222. Never on a Mac.
set -euo pipefail
[ "$(uname)" = Linux ] && [ "$(id -u)" = 0 ] && [ -x /usr/sbin/sshd ] || { echo "Needs Linux, root and openssh-server."; exit 2; }
cd "$(dirname "$0")"
swift build
bin=$(swift build --show-bin-path); run=/tmp/aere-ssh-test; helpers="/opt/Aere Browser.app/Contents/Helpers"
stop() { for pid in "$run"/sshd*.pid; do [ -f "$pid" ] && kill "$(cat "$pid")" 2>/dev/null || true; done; [ -n "${deaf:-}" ] && kill "$deaf" 2>/dev/null || true; }
stop; rm -rf "$run"; mkdir -p "$run/state" "$helpers" /run/sshd; trap stop EXIT
id aerehost >/dev/null 2>&1 || useradd -m -s /bin/bash aerehost
usermod -p '*' aerehost
install -m755 "$bin/fake-mac" "$helpers/aere"
libraries=$(dirname "$(ldd "$bin/fake-mac" | awk '/libswiftCore/ {print $3}')")
ssh-keygen -q -t ed25519 -N '' -f "$run/hostkey"; ssh-keygen -q -t ed25519 -N '' -f "$run/hostkey2"
touch "$run/state/log"; install -d -o aerehost -m700 /home/aerehost/.ssh
"$bin/prepare" > /home/aerehost/.ssh/authorized_keys
chown aerehost /home/aerehost/.ssh/authorized_keys; chmod 600 /home/aerehost/.ssh/authorized_keys; chown -R aerehost "$run/state"
# Keys only, as macOS's own server for a key Aere put there, and stricter where it helps the test.
server() {
  cat > "$run/sshd$1.conf" <<C
Port 2222
ListenAddress $2
HostKey $run/hostkey$1
PidFile $run/sshd$1.pid
UsePAM no
PasswordAuthentication no
ClientAliveInterval 1
ClientAliveCountMax 2
RekeyLimit 1M
LogLevel DEBUG1
SetEnv LD_LIBRARY_PATH=$libraries
C
  /usr/sbin/sshd -f "$run/sshd$1.conf" -E "$run/sshd$1.log"
}
server "" 127.0.0.1
server 2 127.0.0.2
python3 -c 'import socket,time
s=socket.create_server(("127.0.0.4",2223)); time.sleep(300)' & deaf=$!
timeout 120 "$bin/check"
