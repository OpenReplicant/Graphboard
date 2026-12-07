#!/bin/sh
# Inkling 2 Mini on llama-server, this machine only, from an image already here. Settings measured on a GTX 1070 in
# the owner's Substrate project (DECISIONS.md S-169).
#   scripts/serve-inkling.sh alone     the 7 looping layers (6-12) on the card, ~6.2 GB: nothing else on the GPU
#   scripts/serve-inkling.sh shared    everything on the CPU, ~0.1 GB: beside a decision model
# Stop with: docker stop graphboard-inkling
set -e
mode=${1:-alone}
[ $# -eq 0 ] || shift        # anything further goes to llama-server, and wins over the settings below
case "$mode" in
  alone)  place="-ngl 999 -ot blk\.([0-5]|1[3-9]|2[0-3])\.ffn_.*_exps.*=CPU" ;;
  shared) place="-ngl 0" ;;
  *) echo "say alone or shared" >&2; exit 2 ;;
esac
model=${MODEL:-Inkling-2-Mini-Unbound-v3.1-Q4_K_M.gguf}
set -f                       # the pattern above is for llama-server, not for the shell
exec docker run -d --rm --name graphboard-inkling --pull never --gpus all --network host \
  -v "${MODELS:-$HOME/user_data/models}:/models:ro" ghcr.io/ggml-org/llama.cpp:server-cuda12-b12627 \
  -m "/models/$model" --alias inkling --host 127.0.0.1 --port "${PORT:-8094}" --jinja $place --no-op-offload \
  -t 6 -c 16384 -b 512 -ub 128 -ctk q4_0 -ctv q4_0 -fa on --temp 0.6 --top-p 1.0 \
  --chat-template-kwargs '{"reasoning_effort":"none"}' "$@"
