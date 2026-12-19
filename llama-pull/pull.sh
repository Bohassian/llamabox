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

# Prints the files that make up a model: just $1, or, when $1 is the first
# shard of a split GGUF (name-00001-of-0000N.gguf), all N shards.
model_files() {
  case "$1" in
    *-00001-of-[0-9][0-9][0-9][0-9][0-9].gguf) ;;
    *) echo "$1"; return ;;
  esac
  base="${1%-00001-of-*}"
  total="${1##*-of-}"
  total="${total%.gguf}"
  # Strip leading zeros so the shell doesn't read it as octal.
  n="$(echo "$total" | sed 's/^0*//')"
  i=1
  while [ "$i" -le "$n" ]; do
    printf '%s-%05d-of-%s.gguf\n' "$base" "$i" "$total"
    i=$((i + 1))
  done
}

for name in $presets; do
  (
    . "/llama/presets/${name}.env"
    dest="/models/${MODEL_REPO}/${MODEL_REVISION}"
    files="$(model_files "$MODEL_FILE")"
    # The optional vision projector comes from the same repo and revision.
    if [ -n "${MMPROJ_FILE:-}" ]; then
      files="${files}
${MMPROJ_FILE}"
    fi
    missing=""
    for f in $files; do
      [ -f "${dest}/${f}" ] || missing="${missing} ${f}"
    done
    if [ -z "$missing" ]; then
      echo "${name}: present, skipping download: ${dest}/${MODEL_FILE}"
      exit 0
    fi
    echo "${name}: downloading ${MODEL_REPO}@${MODEL_REVISION}:${missing}"
    # Retry: big downloads hit transient errors (e.g. Xet "CAS Client Error")
    # that hf doesn't retry itself. Files that finished stay in place and are
    # skipped on the next attempt.
    attempt=1
    # shellcheck disable=SC2086
    until hf download "${MODEL_REPO}" $missing \
      --revision "${MODEL_REVISION}" \
      --local-dir "${dest}"; do
      if [ "$attempt" -ge 5 ]; then
        echo "${name}: download failed after ${attempt} attempts" >&2
        exit 1
      fi
      echo "${name}: download failed (attempt ${attempt}), retrying in 30s" >&2
      attempt=$((attempt + 1))
      sleep 30
    done
    echo "${name}: download complete."
  )
done
