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
