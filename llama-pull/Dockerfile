# One-shot GGUF downloader for the llama service. Built once (needs PyPI),
# then only talks to huggingface.co when the pinned model file is missing.
# Also runs llamabox backup/restore (sync.sh), hence rsync.
FROM python:3.12-slim-bookworm

RUN apt-get update \
  && apt-get install -y --no-install-recommends rsync \
  && rm -rf /var/lib/apt/lists/*

# Pinned. Bump deliberately.
ARG HF_HUB_VERSION=2.4.0
RUN pip install --no-cache-dir "huggingface_hub==${HF_HUB_VERSION}"

COPY pull.sh /usr/local/bin/pull.sh
COPY sync.sh /usr/local/bin/sync.sh
ENTRYPOINT ["/bin/sh", "/usr/local/bin/pull.sh"]
