#!/usr/bin/env bash
set -Eeuo pipefail

# -----------------------------------------------------------------------------
# cleanup_tfg_cases.sh
# Desfà els casos de diagnòstic preparats per prepare_tfg_cases.sh.
# No elimina la infraestructura de diagnòstic ni els scripts sudoers; només reverteix
# les incidències simulades.
#
# S'ha d'executar amb sudo o com a root.
# -----------------------------------------------------------------------------

if [[ "${EUID}" -ne 0 ]]; then
  echo "[ERROR] Executa aquest script amb sudo: sudo $0"
  exit 1
fi

LAB_DIR="/opt/tfg-lab"
LOG_DIR="${LAB_DIR}/logs"
RUN_DIR="/run/tfg-lab"
TEST_DISK="/mnt/testdisk"
DISK_FILL_FILE="${TEST_DISK}/tfg_disk_full_fillfile.bin"

mkdir -p "${LOG_DIR}" "${RUN_DIR}"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

kill_from_pidfile() {
  local pidfile="$1"
  local name="$2"

  if [[ -f "${pidfile}" ]]; then
    local pid
    pid="$(cat "${pidfile}" 2>/dev/null || true)"
    if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
      log "Aturant ${name} amb PID ${pid}..."
      kill "${pid}" 2>/dev/null || true
      sleep 2
      if kill -0 "${pid}" 2>/dev/null; then
        log "${name} no ha acabat amb SIGTERM. Forçant SIGKILL..."
        kill -9 "${pid}" 2>/dev/null || true
      fi
    fi
    rm -f "${pidfile}"
  fi
}

unit_exists() {
  local unit="$1"
  systemctl cat "${unit}" >/dev/null 2>&1
}

log "Inici de la neteja dels casos de diagnòstic del TFG."

# -----------------------------------------------------------------------------
# 1. Alliberar bloqueig d'APT/DPKG
# -----------------------------------------------------------------------------
log "Alliberant el bloqueig d'APT/DPKG si està actiu..."
kill_from_pidfile "${RUN_DIR}/apt-lock.pid" "bloqueig APT/DPKG"

# Neteja addicional per si el procés ha quedat sense fitxer PID
pkill -f "${LAB_DIR}/scripts/hold_apt_lock.py" 2>/dev/null || true
sleep 1

# -----------------------------------------------------------------------------
# 2. Aturar consum elevat de memòria
# -----------------------------------------------------------------------------
log "Aturant stress-ng si està actiu..."
kill_from_pidfile "${RUN_DIR}/stress-ng.pid" "stress-ng"
pkill -f "stress-ng --vm" 2>/dev/null || true
sleep 1

# -----------------------------------------------------------------------------
# 3. Alliberar disc de proves
# -----------------------------------------------------------------------------
log "Eliminant el fitxer de farciment del disc de proves..."
rm -f "${DISK_FILL_FILE}"
if mountpoint -q "${TEST_DISK}"; then
  df -h "${TEST_DISK}" || true
fi

# -----------------------------------------------------------------------------
# 4. Recuperar nginx
# -----------------------------------------------------------------------------
log "Reiniciant nginx..."
if unit_exists nginx.service; then
  systemctl reset-failed nginx.service || true
  if systemctl start nginx.service; then
    log "nginx s'ha iniciat correctament."
  else
    log "[AVÍS] nginx no s'ha pogut iniciar. Revisa ${LOG_DIR}/cleanup_nginx_status.log."
  fi
  systemctl status nginx.service --no-pager > "${LOG_DIR}/cleanup_nginx_status.log" 2>&1 || true
else
  log "nginx.service no existeix; no es realitza cap acció."
fi

# -----------------------------------------------------------------------------
# 5. Eliminar servei fallit tfg-broken
# -----------------------------------------------------------------------------
log "Eliminant el servei de prova tfg-broken..."
if unit_exists tfg-broken.service; then
  systemctl stop tfg-broken.service >/dev/null 2>&1 || true
  systemctl disable tfg-broken.service >/dev/null 2>&1 || true
fi
rm -f /etc/systemd/system/tfg-broken.service
rm -f /usr/local/bin/tfg-broken-start
systemctl daemon-reload
systemctl reset-failed tfg-broken.service >/dev/null 2>&1 || true

# -----------------------------------------------------------------------------
# 6. Resum de l'estat final
# -----------------------------------------------------------------------------
log "Estat final resumit:"
echo
if mountpoint -q "${TEST_DISK}"; then
  echo "=== Disc de proves ==="
  df -h "${TEST_DISK}" || true
  echo
fi

echo "=== nginx ==="
systemctl is-active nginx.service 2>/dev/null || true
echo

echo "=== Memòria ==="
free -h || true
echo

echo "=== Processos apt/dpkg/stress rellevants ==="
ps aux | grep -E 'apt|dpkg|stress-ng|hold_apt_lock' | grep -v grep || true

log "Neteja finalitzada. La VM hauria de tornar a un estat operatiu normal."
