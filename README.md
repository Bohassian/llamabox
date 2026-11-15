# llamabox

A local LLM in Docker: llama.cpp's `llama-server` serving one chat model behind an OpenAI-compatible API at `http://127.0.0.1:8080/v1`. The model runs split between GPU and system RAM, so an 80B MoE model fits on a 12 GB card.

| Service | Role |
|---|---|
| `llama` | `llama-server` with the model picked by `LLAMA_PRESET`. |
| `llama-pull` | One-shot: downloads that preset's pinned GGUF from Hugging Face if it isn't already in the models volume, then exits. `llama` waits for it. |

## Prerequisites

- An NVIDIA GPU with at least 12 GB of VRAM and roughly 48 GB+ of system RAM; the MoE presets hold ~37 GB of weights in RAM. The numbers in this README come from a 12 GB RTX 4070.
- Docker with the NVIDIA container toolkit:

  ```bash
  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
    | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
  curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
    | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
    | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
  sudo apt update && sudo apt install -y nvidia-container-toolkit
  sudo nvidia-ctk runtime configure --runtime=docker
  sudo systemctl restart docker

  # Verify
  docker info | grep -i runtime
  docker run --rm --gpus all nvidia/cuda:13.0.0-base-ubuntu22.04 nvidia-smi
  ```

## Quick start

```bash
cp .env.example .env
docker compose build llama-pull        # needs PyPI once
docker compose up -d                   # first run downloads the model (~45 GB)
docker compose logs -f llama           # wait for "server is listening"
curl -s http://localhost:8080/health   # want: {"status":"ok"}
```

`docker compose ps` shows `llama` as `healthy` once the model has loaded (~10–60 s from the page cache or disk).

Stop it when you're done, since it holds the weights in RAM: `docker compose stop llama`. It uses `restart: "no"`, so it doesn't come back after a reboot.

## Models

`LLAMA_PRESET` in `.env` picks the model from `llama/presets/`. The first three share the same 80B-A3B MoE architecture (Q4_K_M, ~45 GB each), so memory, speed and tuning carry over between them:

| Preset | Model id (`ALIAS`) | Model | Use |
|---|---|---|---|
| `instruct` | `qwen3-next-80b-a3b` | Qwen3-Next-80B-A3B-Instruct | General; no thinking |
| `coder-next` | `qwen3-coder-next` | Qwen3-Coder-Next | Coding-agent tuned; no thinking |
| `thinking` | `qwen3-next-80b-a3b-thinking` | Qwen3-Next-80B-A3B-Thinking | Always thinks first; slower per step, better on hard problems |
| `qwen3.8-27b` | `qwen3.8-27b` | Qwen3.8-27B (dense, UD-IQ4_XS, ~14.3 GB) | Thinks by default; 64k context. Doesn't fit in 12 GB VRAM, so it runs several times slower than the MoE presets |

Each preset pins its GGUF (repo + revision) and sets that model's context length, offload mode (`OFFLOAD=experts` for MoE, `layers` for dense), model id and recommended sampling. `llama/start.sh` holds the server flags shared by all of them (q8_0 KV cache, flash attention, `--jinja` for tool calls, one slot). The thinking presets return their reasoning as `reasoning_content`, separate from `content`.

**Switching:** set `LLAMA_PRESET` in `.env`, then `docker compose up -d`. If that preset isn't downloaded yet, llama-pull fetches it first. To download one without switching to it:

```bash
LLAMA_PRESET=coder-next docker compose run --rm llama-pull
```

**Adding a preset:** copy one in `llama/presets/` and change the pin, `ALIAS`, context and sampling.

Downloads are stored under `/models/<repo>/<revision>/` in the `LLAMA_MODELS_VOLUME` volume, so bumping a pin fetches a fresh copy rather than reusing an old one.

## Using it

Any OpenAI-compatible client works with base URL `http://127.0.0.1:8080/v1` and any API key. llama-server ignores the `model` field in requests and always serves the current preset; `GET /v1/models` reports its id.

```bash
curl -s http://localhost:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Say hi in five words."}]}' | jq -r '.choices[0].message.content'
```

Tool-call check: `tool_calls` should be populated and `content` empty. If `content` contains raw `<tool_call>` text instead, the chat template isn't being parsed.

```bash
curl -s http://localhost:8080/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "messages": [{"role":"user","content":"How do I handle input in a Node2D? Look it up first."}],
  "tools": [{"type":"function","function":{"name":"search_docs","description":"Search local docs. CALL THIS BEFORE writing code against a documented API.","parameters":{"type":"object","properties":{"query":{"type":"string"},"k":{"type":"integer"}},"required":["query"]}}}]
}' | jq '.choices[0].message | {content, tool_calls}'
```

### From other containers

The port is published on 127.0.0.1 only. To let containers on another Docker network reach the server at `http://llama:8080/v1`, set in `.env`:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.network.yml
LLAMA_NETWORK=pibox-sandbox   # any existing network
```

The network has to exist before `docker compose up`.

## Tuning

`LLAMA_N_CPU_MOE` is the main speed knob for the MoE presets: the number of the 48 MoE expert layers kept in system RAM. Lower it and `docker compose up -d` to put more on the GPU; stop while `nvidia-smi` still shows some VRAM free. On a 12 GB card, 43 leaves ~2 GB headroom at 128k context and runs at roughly 220 tok/s prompt processing and 31–35 tok/s generation. For raw speed numbers, run `llama-bench` from the full image against the same file.

For the dense `qwen3.8-27b` preset, `LLAMA_N_GPU_LAYERS` (of 64) is the knob instead: raise it until `nvidia-smi` shows VRAM nearly full. Every layer left in RAM is read from system memory on every token, so generation speed is bounded by RAM bandwidth.

Context length is set per preset (`CONTEXT_LENGTH`). It's cheap to raise on Qwen3-Next (KV cache on only 12 of 48 layers) but not on Qwen3.8-27B, where KV memory comes out of the same VRAM as the GPU layers. Clients that track the context window must match.

The container is capped at `LLAMA_MEM_LIMIT` and marked as the kernel's first OOM victim, so it can share a machine you're also working on. If `docker stats` shows it pinned at the cap, use a smaller quant rather than raising the cap.

## Layout

| Path | What |
|---|---|
| `docker-compose.yml` | `llama` + `llama-pull`. |
| `docker-compose.network.yml` | Optional overlay to join an external network. |
| `.env.example` | Settings; copy to `.env`. |
| `llama/start.sh` | Entrypoint: loads the preset, builds the `llama-server` flags. |
| `llama/presets/` | One file per model. |
| `llama-pull/` | GGUF downloader image (`huggingface_hub`, pinned). |
