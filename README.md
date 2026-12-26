# kat

One command to wake a large coder model on a RunPod GPU pod, serve it locally over
Ollama, and — the important part — **guard your money** while it runs.

```
kat up          # wake: fresh pod on the saved model, serve it, open the tunnel
kat down        # sleep: terminate the pod (billing stops), model stays on the volume
kat status      # asleep/awake, $/h, today's GPU minutes, lease state, account burn
kat ssh / logs / doctor
kat tunnel      # the SSH tunnel (runs as a systemd service)
kat idle        # timer job: renew leases, sleep an idle pod, guard the account
```

## The problem

RunPod bills by the minute and **wipes a pod's container disk when it stops** — a naive
setup either loses everything on every stop (re-downloading 27 GB each wake) or stays up
burning dollars while you're not using it. kat solves both:

- **Wipe-proof model storage** — the model lives on a RunPod *volume* no pod owns; every
  wake builds a fresh pod from it in ~3 minutes, no download.
- **Three money guards, all holding at once**:
  1. idle timer — 15 min unused = pod sleeps,
  2. a RunPod-side `stopAt` lease that only a live machine can renew (if your box dies,
     the pod still stops — no orphaned billing),
  3. a daily GPU-minute cap, with account-level burn tracking in `kat status`.

## Why

You want a 35B-class coder occasionally, not a resident bill. kat is for people who want
the model *on tap*, not *on retainer*: per-hour cost of a 48 GB GPU pod, zero cost while
asleep, and it cannot keep charging you after a crash.

## Install

```bash
pip install runpod           # or just requests — kat drives the REST API
./kat status                 # walks you through first config
```

Requires: a RunPod account with a volume (model placed once via `kat fill`, done
automatically by `kat up`), SSH key registered with RunPod, and an SSH config entry for
the pod. Copy `kat_fill.sh` and `kat_serve.sh` into kat's state dir (`~/.config/runpod/`
by default), then add `kat idle` as a systemd timer (unit files included in `systemd/`).

## Licence

MIT — see [LICENSE](LICENSE).

## Supporting this project

If kat has saved you an accidental pod bill, that's what the
[Sponsors page](https://github.com/sponsors/badboy99090) is for. Feature requests
from sponsors get priority (multi-pod profiles, other providers beyond RunPod).
