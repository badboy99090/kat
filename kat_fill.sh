#!/bin/bash
# kat fill — runs once on a pod as the stdin of `ssh ... "bash -s"`.
# Puts on the /kat volume everything a wake needs, so a wake never downloads anything:
#   models/kat-q6.gguf            the weights (Hugging Face is read once, into the pod's own disk)
#   models/kat-q6.gguf.sha256     their digest, used to re-check the copy and to name the blob
#   store/                        Ollama's manifest for the model, minus the weights blob
#   bundle/ollama-bundle.tgz      the Ollama binary + runners as the installer laid them down
# The volume copy is re-read and checked by sha256, which also times how fast the volume serves
# the 27 GB. Prints stage timings and FILL_OK.
set -euo pipefail
VOL="${KAT_VOL:-/kat}"
EXPECT=29208732352
MODEL=kat-abliterated
STORE=/workspace/ollama-models
URL="https://huggingface.co/mradermacher/KAT-Coder-V2.5-Dev-35B-A3B-MTP-ABLITERATED-i1-GGUF/resolve/main/KAT-Coder-V2.5-Dev-35B-A3B-MTP-ABLITERATED.i1-Q6_K.gguf"
export DEBIAN_FRONTEND=noninteractive
mountpoint -q "$VOL" || { echo VOLUME_NOT_MOUNTED; exit 5; }
apt-get update -qq >/dev/null 2>&1 || true
apt-get install -y -qq curl ca-certificates zstd >/dev/null 2>&1 || true
mkdir -p /workspace/models "$STORE" "$VOL/models" "$VOL/bundle" "$VOL/store"

need_local=0
vol_ok=0
if [ -s "$VOL/models/kat-q6.gguf" ] && [ -s "$VOL/models/kat-q6.gguf.sha256" ] && \
   [ "$(stat -c%s "$VOL/models/kat-q6.gguf")" -ge "$EXPECT" ]; then vol_ok=1; else need_local=1; fi
[ -s "$VOL/store/manifest_blob" ] || need_local=1

if [ "$need_local" = 1 ]; then
  t0=$(date +%s)
  cd /workspace/models
  for try in 1 2 3 4 5; do
    curl -sS -L --fail --retry 5 -C - -o kat-q6.gguf "$URL" || true
    [ "$(stat -c%s kat-q6.gguf 2>/dev/null || echo 0)" -ge "$EXPECT" ] && break
    echo "  hf-download retry $try"
  done
  [ "$(stat -c%s kat-q6.gguf)" -ge "$EXPECT" ] || { echo FILL_FAIL download; exit 4; }
  echo "  hf-download-27GB: $(( $(date +%s) - t0 )) s"
fi

if [ "$vol_ok" = 0 ]; then
  sha256sum /workspace/models/kat-q6.gguf > "$VOL/models/kat-q6.gguf.sha256"
  t=$(date +%s)
  cp /workspace/models/kat-q6.gguf "$VOL/models/kat-q6.gguf"
  echo "  copy-to-volume: $(( $(date +%s) - t )) s"
fi

t=$(date +%s)
cd "$VOL/models" && sha256sum -c kat-q6.gguf.sha256
echo "  volume-read-27GB: $(( $(date +%s) - t )) s"
cd /workspace

if [ ! -x /usr/local/bin/ollama ]; then
  curl -fsSL https://ollama.com/install.sh | sh >/dev/null
fi
if [ ! -s "$VOL/bundle/ollama-bundle.tgz" ]; then
  t=$(date +%s)
  tar -czf "$VOL/bundle/ollama-bundle.tgz" -C /usr/local bin/ollama lib/ollama
  echo "  ollama-bundle-write: $(( $(date +%s) - t )) s"
fi

LINK="$STORE/manifests-v2/ollama.com/library/$MODEL/latest"
if [ ! -s "$VOL/store/manifest_blob" ]; then
  t=$(date +%s)
  export OLLAMA_MODELS="$STORE" OLLAMA_HOST=127.0.0.1:11434
  if ! curl -s -m 2 127.0.0.1:11434/api/tags >/dev/null 2>&1; then
    setsid nohup /usr/local/bin/ollama serve >> /workspace/ollama.log 2>&1 < /dev/null &
    for i in $(seq 1 40); do curl -s -m 2 127.0.0.1:11434/api/tags >/dev/null 2>&1 && break; sleep 1; done
  fi
  printf 'FROM /workspace/models/kat-q6.gguf\nPARAMETER num_ctx 65536\nPARAMETER temperature 0.6\nPARAMETER top_p 0.95\nPARAMETER repeat_penalty 1.05\nPARAMETER num_predict 8192\n' > /workspace/Modelfile
  ollama create "$MODEL" -f /workspace/Modelfile
  readlink "$LINK" | xargs basename > "$VOL/store/manifest_blob"
  cd "$STORE" && find . -type f ! -size +100M -exec cp --parents {} "$VOL/store/" \;
  cd /workspace
  echo "  ollama-manifest: $(( $(date +%s) - t )) s"
fi

du -sh "$VOL/models" "$VOL/store" "$VOL/bundle"
find "$VOL/store" -type f
echo FILL_OK
