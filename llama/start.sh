#!/bin/sh
# Entrypoint for the llama service: runs llama-server in router mode, serving
# every preset named in LLAMA_PRESETS (llama/presets/<name>.env). Each request
# picks its model by the preset's ALIAS in its "model" field; the router loads
# it on first use and, with --models-max 1, unloads the previous one first.
# Nothing is loaded until the first request.
#
# Per-model settings come from the presets (written into a models.ini here).
# Shared server flags are on the command line below; note that command-line
# flags override preset values, so nothing per-model belongs there.
set -e

ini=/tmp/models.ini
presets="$(echo "${LLAMA_PRESETS:-}" | tr ',' ' ')"
if [ -z "$presets" ]; then
  echo "llama: LLAMA_PRESETS is empty; name at least one preset from llama/presets/" >&2
  exit 1
fi

# Turns "--flag value --switch" into INI lines ("flag = value", "switch = true").
extra_to_ini() {
  while [ $# -gt 0 ]; do
    key="${1#--}"
    shift
    if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
      echo "$key = $1"
      shift
    else
      echo "$key = true"
    fi
  done
}

echo "version = 1" >"$ini"
aliases=" "
for name in $presets; do
  preset="/llama/presets/${name}.env"
  if [ ! -f "$preset" ]; then
    echo "llama: unknown preset '${name}' in LLAMA_PRESETS (no $preset)" >&2
    exit 1
  fi
  # Subshell so one preset's values can't leak into the next.
  (
    . "$preset"
    model="/models/${MODEL_REPO}/${MODEL_REVISION}/${MODEL_FILE}"
    if [ ! -f "$model" ]; then
      echo "llama: preset ${name}: model file missing ($model); run llama-pull" >&2
      exit 1
    fi
    echo "llama: ${ALIAS} <- preset ${name} (${MODEL_REPO}/${MODEL_FILE})" >&2
    echo
    # The section name is the model id clients send.
    echo "[${ALIAS}]"
    echo "model = ${model}"
    echo "ctx-size = ${CONTEXT_LENGTH}"
    # Optional vision projector: lets the model read images in requests.
    if [ -n "${MMPROJ_FILE:-}" ]; then
      mmproj="/models/${MODEL_REPO}/${MODEL_REVISION}/${MMPROJ_FILE}"
      if [ ! -f "$mmproj" ]; then
        echo "llama: preset ${name}: vision projector missing ($mmproj); run llama-pull" >&2
        exit 1
      fi
      echo "mmproj = ${mmproj}"
    fi
    case "$OFFLOAD" in
      # All layers on GPU, then push the MoE experts of the first N layers back
      # to system RAM. Lower N until VRAM is nearly full (watch nvidia-smi).
      # N is the preset's N_CPU_MOE.
      experts) echo "n-gpu-layers = 999"; echo "n-cpu-moe = ${N_CPU_MOE:?preset ${name}: OFFLOAD=experts needs N_CPU_MOE}" ;;
      # Dense model: the preset's N_GPU_LAYERS whole layers on GPU. Raise N
      # until VRAM is nearly full.
      layers) echo "n-gpu-layers = ${N_GPU_LAYERS:?preset ${name}: OFFLOAD=layers needs N_GPU_LAYERS}" ;;
      # Neither set: llama.cpp measures free VRAM at load time and picks the
      # split itself, compute buffers included.
      auto) ;;
      *) echo "llama: preset ${name} has unknown OFFLOAD '${OFFLOAD}'" >&2; exit 1 ;;
    esac
    echo "temp = ${TEMP}"
    echo "top-p = ${TOP_P}"
    echo "top-k = ${TOP_K}"
    echo "min-p = ${MIN_P}"
    # EXTRA_ARGS is deliberately unquoted so it splits into separate flags.
    # shellcheck disable=SC2086
    extra_to_ini $EXTRA_ARGS
  ) >>"$ini"
  alias="$(sed -n 's/^ALIAS=//p' "$preset")"
  case "$aliases" in
    *" $alias "*) echo "llama: ALIAS '${alias}' is used by more than one preset" >&2; exit 1 ;;
  esac
  aliases="${aliases}${alias} "
done

set -- --models-preset "$ini"
# One model in memory at a time: each holds tens of GB of RAM plus most of the
# VRAM, so loading a second one unloads the first.
set -- "$@" --models-max 1
set -- "$@" --host 0.0.0.0 --port 8700
# Default CORS reflects any origin, so any web page open in a browser on this
# box could read responses from the server. CLI and server-side clients send no
# Origin header and are unaffected.
set -- "$@" --cors-origins localhost
# One slot: context isn't split across parallel requests, and every turn of a
# conversation reuses the same prompt cache.
set -- "$@" -np 1
# Flash attention is required for KV cache quantization; q8_0 roughly halves
# KV memory with minimal quality cost.
set -- "$@" -fa on --cache-type-k q8_0 --cache-type-v q8_0
# Use the GGUF's chat template so tool calls come back as structured
# `tool_calls` rather than raw text.
set -- "$@" --jinja

exec /app/llama-server "$@"
