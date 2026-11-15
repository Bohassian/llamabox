#!/bin/sh
# Downloads the GGUF for every preset named in LLAMA_PRESETS (see
# llama/presets/) into /models/<repo>/<revision>/. Keyed by revision so
# bumping the pin pulls a fresh copy instead of silently reusing an old one.
# Presets already present are skipped without touching the network.
set -e

presets="$(echo "${LLAMA_PRESETS:-}" | tr ',' ' ')"
if [ -z "$presets" ]; then
  echo "llama-pull: LLAMA_PRESETS is empty" >&2
  exit 1
fi

# Check every name first so a typo fails before any long download.
for name in $presets; do
  if [ ! -f "/llama/presets/${name}.env" ]; then
    echo "llama-pull: unknown preset '${name}' (no /llama/presets/${name}.env)" >&2
    exit 1
  fi
done

for name in $presets; do
  (
    . "/llama/presets/${name}.env"
    dest="/models/${MODEL_REPO}/${MODEL_REVISION}"
    if [ -f "${dest}/${MODEL_FILE}" ]; then
      echo "${name}: present, skipping download: ${dest}/${MODEL_FILE}"
      exit 0
    fi
    echo "${name}: downloading ${MODEL_REPO}@${MODEL_REVISION}: ${MODEL_FILE}"
    hf download "${MODEL_REPO}" "${MODEL_FILE}" \
      --revision "${MODEL_REVISION}" \
      --local-dir "${dest}"
    echo "${name}: download complete."
  )
done
