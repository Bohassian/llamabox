# One-shot GGUF downloader for the llama service. Built once (needs PyPI),
# then only talks to huggingface.co when the pinned model file is missing.
# Also runs llamabox backup/restore (sync.sh), hence rsync.
# Pinned by digest (multi-arch index) so a rebuild can't pull different
# Python or Debian packages. This digest published 2026-11-24.
FROM python:3.12-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64

RUN apt-get update \
  && apt-get install -y --no-install-recommends rsync \
  && rm -rf /var/lib/apt/lists/*

# Pinned. Bump deliberately, to a release at least 14 days old.
# 2.6.0 released 2026-12-04; it hardens downloads against a bad server.
ARG HF_HUB_VERSION=2.6.0
RUN pip install --no-cache-dir "huggingface_hub==${HF_HUB_VERSION}"

COPY pull.sh /usr/local/bin/pull.sh
COPY sync.sh /usr/local/bin/sync.sh
ENTRYPOINT ["/bin/sh", "/usr/local/bin/pull.sh"]
