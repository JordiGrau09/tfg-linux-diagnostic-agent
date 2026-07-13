# TFG Linux Diagnostic Agent

Prototip d'assistència al diagnòstic d'incidències en entorns Linux amb suport d'IA.

## Objectiu

Aquest repositori conté la documentació, scripts i configuracions utilitzades per preparar una màquina virtual Debian com a laboratori de proves per al diagnòstic d'incidències Linux.

## Arquitectura general

- Host Windows amb VirtualBox.
- VM Debian com a sistema Linux objectiu.
- Xarxa NAT per a internet.
- Xarxa Host-only per a comunicació host-VM.
- Accés SSH amb usuari tècnic `diagbot`.
- Scripts de diagnòstic controlats a `/usr/local/sbin/tfg-diagnostics`.
- Permisos limitats mitjançant sudoers.

## Casos de prova

1. Disc ple.
2. Nginx caigut.
3. Servei que no arrenca correctament.
4. Consum elevat de memòria.
5. Actualitzacions bloquejades o fallides.

## Estructura

```text
scripts/              Scripts per preparar i restaurar els casos de prova.
vm/config/            Configuració de xarxa i sudoers.
vm/tfg-diagnostics/   Scripts de diagnòstic executats per diagbot.
vm/systemd/           Servei artificial tfg-broken.
docs/                 Documentació tècnica del laboratori.
```

## Estat

Fase actual: preparació de l'entorn de laboratori i definició dels punts d'entrada per a la integració posterior amb OpenClaw.
