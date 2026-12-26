#!/bin/bash
# kat serve — runs on a pod as the stdin of `ssh ... "bash -s"`.
# A pod stop wipes the container disk, so Ollama and the model are rebuilt here from the /kat
# volume every wake; nothing is downloaded. Serves on 127.0.0.1:11434 (reached through the SSH
# tunnel only) and warms the model into VRAM so the first real request is immediate.
# Prints stage timings and SERVE_OK, or MODEL_MISSING when the volume holds no usable model.
set -euo pipefail
VOL="${KAT_VOL:-/kat}"
GGUF="$VOL/models/kat-q6.gguf"
EXPECT=29208732352
MODEL=kat-abliterated
STORE=/workspace/ollama-models
LINK="$STORE/manifests-v2/ollama.com/library/$MODEL/latest"
t0=$(date +%s)
stage() { echo "  $1: $(( $(date +%s) - $2 )) s"; }
mountpoint -q "$VOL" || { echo VOLUME_NOT_MOUNTED; exit 5; }
if [ ! -s "$GGUF" ] || [ "$(stat -c%s "$GGUF")" -lt "$EXPECT" ]; then echo MODEL_MISSING; exit 3; fi
mkdir -p "$STORE" /workspace/models

# The volume serves one stream at ~180 MB/s but eight at ~700 MB/s, so the 27 GB come across
# in eight parallel ranges.
par_copy() {
  local src="$1" dst="$2" size part i
  local jobs=()
  size=$(stat -c%s "$src"); part=$(( (size + 7) / 8 ))
  truncate -s "$size" "$dst"
  for i in 0 1 2 3 4 5 6 7; do
    dd if="$src" of="$dst" bs=16M iflag=skip_bytes,count_bytes skip=$((i * part)) count="$part" \
       oflag=seek_bytes seek=$((i * part)) conv=notrunc status=none &
    jobs+=($!)
  done
  wait "${jobs[@]}"
}

restoring=""
if [ ! -x /usr/local/bin/ollama ] || [ ! -d /usr/local/lib/ollama ]; then
  if [ -f "$VOL/bundle/ollama-bundle.tgz" ]; then
    tar -xzf "$VOL/bundle/ollama-bundle.tgz" -C /usr/local > /workspace/bundle-restore.log 2>&1 &
    restoring=$!
  else
    t=$(date +%s)
    apt-get update -qq >/dev/null 2>&1 || true
    apt-get install -y -qq curl ca-certificates zstd >/dev/null 2>&1 || true
    export DEBIAN_FRONTEND=noninteractive
    curl -fsSL https://ollama.com/install.sh | sh >/dev/null
    stage ollama-install "$t"
  fi
fi

if [ ! -e "$LINK" ] && [ -s "$VOL/store/manifest_blob" ]; then
  t=$(date +%s)
  mkdir -p "$STORE/blobs" "$STORE/metadata" "$(dirname "$LINK")"
  par_copy "$GGUF" "$STORE/blobs/sha256-$(cut -d' ' -f1 "$VOL/models/kat-q6.gguf.sha256")"
  cp "$VOL"/store/blobs/sha256-* "$STORE/blobs/"
  cp "$VOL"/store/metadata/*.json "$STORE/metadata/" 2>/dev/null || true
  ln -s "../../../../blobs/$(cat "$VOL/store/manifest_blob")" "$LINK"
  stage model-from-volume "$t"
fi

if [ -n "$restoring" ]; then
  t=$(date +%s)
  wait "$restoring"
  stage ollama-restore "$t"
fi

export OLLAMA_MODELS="$STORE" OLLAMA_HOST=127.0.0.1:11434 OLLAMA_FLASH_ATTENTION=1 OLLAMA_KV_CACHE_TYPE=q8_0
export OLLAMA_CONTEXT_LENGTH=65536 OLLAMA_KEEP_ALIVE=24h OLLAMA_NUM_PARALLEL=2
cd /workspace
if ! curl -s -m 2 127.0.0.1:11434/api/tags >/dev/null 2>&1; then
  setsid nohup /usr/local/bin/ollama serve >> /workspace/ollama.log 2>&1 < /dev/null &
  echo $! > /workspace/ollama.pid
  for i in $(seq 1 40); do curl -s -m 2 127.0.0.1:11434/api/tags >/dev/null 2>&1 && break; sleep 1; done
fi

if [ ! -e "$LINK" ]; then
  t=$(date +%s)
  par_copy "$GGUF" /workspace/models/kat-q6.gguf
  cat > /workspace/Modelfile <<'MF'
FROM /workspace/models/kat-q6.gguf
PARAMETER num_ctx 65536
PARAMETER temperature 0.6
PARAMETER top_p 0.95
PARAMETER repeat_penalty 1.05
PARAMETER num_predict 8192
MF
  ollama create "$MODEL" -f /workspace/Modelfile
  stage model-import "$t"
fi

t=$(date +%s)
curl -s -m 900 127.0.0.1:11434/api/generate -d "{\"model\":\"$MODEL\",\"prompt\":\"Say OK.\",\"stream\":false,\"options\":{\"num_predict\":2},\"keep_alive\":\"24h\"}" >/dev/null
stage warm-up-load "$t"
stage total "$t0"
curl -s -m 5 127.0.0.1:11434/v1/models | head -c 200; echo
echo SERVE_OK
