#!/usr/bin/env bash
set -Eeuo pipefail

# -----------------------------------------------------------------------------
# prepare_tfg_cases.sh
# Prepara la VM Debian del TFG per diagnosticar els 5 casos d'ús:
#  1) Disc ple
#  2) Nginx caigut
#  3) Servei que no arrenca correctament
#  4) Consum elevat de memòria
#  5) Actualitzacions bloquejades o fallides
#
# Important:
# - El bloqueig d'APT/DPKG es llança al final perquè deixa un procés actiu.
# - No executa cap instal·lació després d'iniciar el bloqueig d'APT.
# - S'ha d'executar amb sudo o com a root.
# -----------------------------------------------------------------------------

if [[ "${EUID}" -ne 0 ]]; then
  echo "[ERROR] Executa aquest script amb sudo: sudo $0"
  exit 1
fi

# Configuració ajustable
LAB_DIR="/opt/tfg-lab"
SCRIPT_DIR="${LAB_DIR}/scripts"
LOG_DIR="${LAB_DIR}/logs"
RUN_DIR="/run/tfg-lab"
TEST_DISK="/mnt/testdisk"
DISK_FILL_FILE="${TEST_DISK}/tfg_disk_full_fillfile.bin"
DISK_RESERVED_MB="150"
MEM_BYTES="${MEM_BYTES:-2G}"
MEM_TIMEOUT="${MEM_TIMEOUT:-24h}"
APT_LOCK_TIMEOUT="${APT_LOCK_TIMEOUT:-86400}"   # 24 h
FOREGROUND_APT_LOCK="${FOREGROUND_APT_LOCK:-0}" # 1 = deixa el lock en primer pla

mkdir -p "${SCRIPT_DIR}" "${LOG_DIR}" "${RUN_DIR}"
chmod 755 "${LAB_DIR}" "${SCRIPT_DIR}" "${LOG_DIR}" "${RUN_DIR}"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

require_cmd_or_install() {
  local cmd="$1"
  local pkg="$2"
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    log "Instal·lant dependència requerida: ${pkg}"
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkg}"
  fi
}

log "Inici de la preparació dels casos de diagnòstic del TFG."

# -----------------------------------------------------------------------------
# 0. Comprovacions i instal·lació de dependències ABANS del bloqueig d'APT
# -----------------------------------------------------------------------------
log "Comprovant dependències prèvies..."
require_cmd_or_install python3 python3
require_cmd_or_install stress-ng stress-ng
require_cmd_or_install fuser psmisc
require_cmd_or_install ps procps

if ! command -v systemctl >/dev/null 2>&1; then
  echo "[ERROR] systemctl no està disponible. Aquest entorn no sembla utilitzar systemd."
  exit 1
fi

# Nginx ha d'estar instal·lat abans de poder simular que està caigut.
if ! systemctl list-unit-files | grep -q '^nginx.service'; then
  log "nginx no està instal·lat. Instal·lant-lo abans d'iniciar els casos..."
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y nginx
fi

# Comprovació segura del segon disc: evita omplir la partició arrel per error.
if ! mountpoint -q "${TEST_DISK}"; then
  echo "[ERROR] ${TEST_DISK} no és un punt de muntatge actiu."
  echo "        No s'omplirà cap disc per evitar afectar el sistema principal."
  echo "        Munta el segon disc de proves a ${TEST_DISK} i torna a executar el script."
  exit 1
fi

# -----------------------------------------------------------------------------
# 1. Cas: disc ple
# -----------------------------------------------------------------------------
log "Preparant el cas 1: disc ple a ${TEST_DISK}..."

available_mb=$(df -Pm "${TEST_DISK}" | awk 'NR==2 {print $4}')
fill_mb=$(( available_mb - DISK_RESERVED_MB ))

if (( fill_mb <= 0 )); then
  log "${TEST_DISK} ja està pràcticament ple. No es crea cap fitxer de farciment nou."
else
  rm -f "${DISK_FILL_FILE}"
  log "Creant fitxer de farciment de ${fill_mb} MB a ${DISK_FILL_FILE}..."
  if command -v fallocate >/dev/null 2>&1; then
    fallocate -l "${fill_mb}M" "${DISK_FILL_FILE}" || dd if=/dev/zero of="${DISK_FILL_FILE}" bs=1M count="${fill_mb}" status=progress
  else
    dd if=/dev/zero of="${DISK_FILL_FILE}" bs=1M count="${fill_mb}" status=progress
  fi
fi

df -h "${TEST_DISK}" | tee "${LOG_DIR}/case_disk_full_df.log" >/dev/null

# -----------------------------------------------------------------------------
# 2. Cas: nginx caigut
# -----------------------------------------------------------------------------
log "Preparant el cas 2: nginx caigut..."
systemctl stop nginx || true
systemctl status nginx --no-pager > "${LOG_DIR}/case_nginx_down_status.log" 2>&1 || true

# -----------------------------------------------------------------------------
# 3. Cas: servei que no arrenca correctament
# -----------------------------------------------------------------------------
log "Preparant el cas 3: servei tfg-broken que falla en arrencar..."
cat > /usr/local/bin/tfg-broken-start <<'BROKEN_SCRIPT'
#!/usr/bin/env bash
echo "Error simulat: falta un fitxer de configuració requerit" >&2
exit 1
BROKEN_SCRIPT
chmod 755 /usr/local/bin/tfg-broken-start
chown root:root /usr/local/bin/tfg-broken-start

cat > /etc/systemd/system/tfg-broken.service <<'BROKEN_UNIT'
[Unit]
Description=TFG Broken Service - servei de prova que falla en arrencar
After=network.target

[Service]
Type=simple
ExecStart=/usr/local/bin/tfg-broken-start

[Install]
WantedBy=multi-user.target
BROKEN_UNIT

systemctl daemon-reload
systemctl enable tfg-broken.service >/dev/null 2>&1 || true
systemctl reset-failed tfg-broken.service || true
systemctl start tfg-broken.service >/dev/null 2>&1 || true
systemctl status tfg-broken.service --no-pager > "${LOG_DIR}/case_broken_service_status.log" 2>&1 || true

# -----------------------------------------------------------------------------
# 4. Cas: consum elevat de memòria
# -----------------------------------------------------------------------------
log "Preparant el cas 4: consum elevat de memòria amb stress-ng (${MEM_BYTES}, ${MEM_TIMEOUT})..."
if [[ -f "${RUN_DIR}/stress-ng.pid" ]] && kill -0 "$(cat "${RUN_DIR}/stress-ng.pid")" 2>/dev/null; then
  log "stress-ng ja està en execució amb PID $(cat "${RUN_DIR}/stress-ng.pid")."
else
  nohup stress-ng --vm 1 --vm-bytes "${MEM_BYTES}" --vm-keep --timeout "${MEM_TIMEOUT}" --metrics-brief --temp-path /tmp \
    > "${LOG_DIR}/case_memory_stress.log" 2>&1 &
  echo $! > "${RUN_DIR}/stress-ng.pid"
  log "stress-ng iniciat amb PID $(cat "${RUN_DIR}/stress-ng.pid")."
fi

free -h > "${LOG_DIR}/case_memory_free.log" 2>&1 || true
ps aux --sort=-%mem | head -15 > "${LOG_DIR}/case_memory_top_processes.log" 2>&1 || true

# -----------------------------------------------------------------------------
# 5. Cas: actualitzacions bloquejades o fallides
#    IMPORTANT: aquest cas es llança al final perquè manté un procés actiu.
# -----------------------------------------------------------------------------
log "Preparant el cas 5: bloqueig d'APT/DPKG. Aquest pas s'executa l'últim."

cat > "${SCRIPT_DIR}/hold_apt_lock.py" <<'APT_LOCK_SCRIPT'
#!/usr/bin/env python3
import fcntl
import os
import signal
import sys
import time

lock_paths = [
    "/var/lib/dpkg/lock-frontend",
    "/var/lib/dpkg/lock",
    "/var/lib/apt/lists/lock",
    "/var/cache/apt/archives/lock",
]

run_dir = "/run/tfg-lab"
pid_file = f"{run_dir}/apt-lock.pid"
timeout = int(os.environ.get("APT_LOCK_TIMEOUT", "86400"))
lock_files = []

running = True

def stop_handler(signum, frame):
    global running
    running = False

signal.signal(signal.SIGTERM, stop_handler)
signal.signal(signal.SIGINT, stop_handler)

os.makedirs(run_dir, exist_ok=True)

print("Simulant bloqueig d'APT/DPKG...", flush=True)
print(f"PID del procés de bloqueig: {os.getpid()}", flush=True)

for path in lock_paths:
    f = open(path, "a+")
    try:
        fcntl.lockf(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print(f"[ERROR] No s'ha pogut bloquejar {path}; ja l'utilitza un altre procés.", file=sys.stderr, flush=True)
        sys.exit(1)
    lock_files.append(f)
    print(f"Lock actiu sobre: {path}", flush=True)

with open(pid_file, "w") as pf:
    pf.write(str(os.getpid()))

start = time.time()
while running and (time.time() - start) < timeout:
    time.sleep(1)

try:
    os.remove(pid_file)
except FileNotFoundError:
    pass

print("Alliberant locks d'APT/DPKG.", flush=True)
APT_LOCK_SCRIPT

chmod 755 "${SCRIPT_DIR}/hold_apt_lock.py"
chown root:root "${SCRIPT_DIR}/hold_apt_lock.py"

# Evitar duplicats
if [[ -f "${RUN_DIR}/apt-lock.pid" ]] && kill -0 "$(cat "${RUN_DIR}/apt-lock.pid")" 2>/dev/null; then
  log "El bloqueig d'APT ja està actiu amb PID $(cat "${RUN_DIR}/apt-lock.pid")."
else
  if [[ "${FOREGROUND_APT_LOCK}" == "1" ]]; then
    log "Iniciant bloqueig d'APT en primer pla. Atura'l amb Ctrl+C o executa el script de neteja des d'una altra sessió."
    APT_LOCK_TIMEOUT="${APT_LOCK_TIMEOUT}" "${SCRIPT_DIR}/hold_apt_lock.py"
  else
    nohup env APT_LOCK_TIMEOUT="${APT_LOCK_TIMEOUT}" "${SCRIPT_DIR}/hold_apt_lock.py" \
      > "${LOG_DIR}/case_apt_lock.log" 2>&1 &
    echo $! > "${RUN_DIR}/apt-lock.pid"
    log "Bloqueig d'APT iniciat amb PID $(cat "${RUN_DIR}/apt-lock.pid")."
  fi
fi

log "Preparació finalitzada. Casos actius: disc ple, nginx caigut, servei fallit, memòria alta i APT bloquejat."
log "Logs generats a: ${LOG_DIR}"
log "PID actius a: ${RUN_DIR}"
