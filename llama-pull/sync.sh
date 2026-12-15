#!/bin/sh
# Copies models between the models volume (/models) and the NFS backup share
# (mounted at /nas), keeping the volume's layout: <repo>/<revision>/.
#
#   sync.sh backup  [preset...]   volume -> share
#   sync.sh restore [preset...]   share -> volume
#
# With no presets, copies everything. Only copies files that are missing or
# differ in size or time; never deletes, so a model removed on one side stays
# on the other.
set -e

backup_dir=/nas/llamabox-models

mode="${1:-}"
[ $# -gt 0 ] && shift
case "$mode" in
  backup)
    src=/models
    dst="$backup_dir"
    mkdir -p "$backup_dir"
    ;;
  restore)
    src="$backup_dir"
    dst=/models
    if [ ! -d "$backup_dir" ]; then
      echo "llama-sync: nothing backed up yet (no ${backup_dir} on the share)" >&2
      exit 1
    fi
    ;;
  *)
    echo "usage: sync.sh backup|restore [preset...]" >&2
    exit 2
    ;;
esac

# Each preset's directory, relative to $src. "." means everything.
dirs=""
for name in "$@"; do
  if [ ! -f "/llama/presets/${name}.env" ]; then
    echo "llama-sync: unknown preset '${name}' (no /llama/presets/${name}.env)" >&2
    exit 1
  fi
  dir="$(. "/llama/presets/${name}.env" && echo "${MODEL_REPO}/${MODEL_REVISION}")"
  if [ ! -d "${src}/${dir}" ]; then
    echo "llama-sync: ${name}: not in ${src} (${dir})" >&2
    exit 1
  fi
  dirs="${dirs} ${dir}"
done
[ -n "$dirs" ] || dirs="."

# -rlt rather than -a: owners and modes don't survive an NFS share that maps
# every user to one, and don't matter here. --partial-dir lets an interrupted
# 45 GB copy resume without leaving a truncated file under its real name.
# *.incomplete are hf's unfinished downloads.
srcs=""
for dir in $dirs; do
  srcs="${srcs} ${src}/./${dir}/"
done
echo "llama-sync: ${mode}: ${src} -> ${dst}"
# shellcheck disable=SC2086
rsync -rlt --relative --partial-dir=.rsync-partial --exclude='*.incomplete' \
  --info=name1,progress2 $srcs "${dst}/"
echo "llama-sync: ${mode} complete."
