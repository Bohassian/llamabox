# llamabox

A local LLM in Docker: llama.cpp's `llama-server` behind an OpenAI-compatible API at `http://127.0.0.1:8080/v1`. It serves several models, one at a time: each request names its model, and the server loads it on demand (unloading the previous one). Models run split between GPU and system RAM, so an 80B MoE model fits on a 12 GB card.

| Service | Role |
|---|---|
| `llama` | `llama-server` in router mode, serving every preset listed in `LLAMA_PRESETS`. |
| `llama-pull` | One-shot: downloads the pinned GGUF of each listed preset that isn't already in the models volume, then exits. `llama` waits for it. |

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
cp .env.example .env                   # set LLAMA_PRESETS to the models you want
docker volume create llamabox-models   # once; compose never deletes it (not even `down -v`)
docker compose build llama-pull        # needs PyPI once
docker compose up -d                   # first run downloads each listed model (17-45 GB each)
docker compose logs -f llama           # lists the models it serves, then "server is listening"
curl -s http://localhost:8080/v1/models | jq '.data[].id'
```

The server starts with no model loaded, using next to no memory. The first request for a model loads it (~10–60 s from the page cache, longer from disk); later requests for the same model are immediate. Asking for a different model unloads the current one and loads the new one.

Stop the container when you're done, since a loaded model holds its weights in RAM: `docker compose stop llama`. It uses `restart: "no"`, so it doesn't come back after a reboot.

## Models

Each file in `llama/presets/` describes one model. `LLAMA_PRESETS` in `.env` (comma-separated) chooses which ones the server offers. Clients pick a model by its **model id**, the preset's `ALIAS`:

| Preset | Model id (`ALIAS`) | Model | Use |
|---|---|---|---|
| `instruct` | `qwen3-next-80b-a3b` | Qwen3-Next-80B-A3B-Instruct (Q4_K_M, ~45 GB) | General; no thinking |
| `coder-next` | `qwen3-coder-next` | Qwen3-Coder-Next (Q4_K_M, ~45 GB) | Coding-agent tuned; no thinking |
| `thinking` | `qwen3-next-80b-a3b-thinking` | Qwen3-Next-80B-A3B-Thinking (Q4_K_M, ~45 GB) | Always thinks first; slower per step, better on hard problems |
| `qwen3.8-27b` | `qwen3.8-27b` | Qwen3.8-27B (dense, UD-IQ4_XS, ~14.3 GB) | Thinks by default; 64k context. Doesn't fit in 12 GB VRAM, so it runs several times slower than the MoE presets |

The first three share the same 80B-A3B MoE architecture, so memory, speed and tuning carry over between them.

A preset pins its GGUF (`MODEL_REPO`, `MODEL_REVISION`, `MODEL_FILE`) and sets the model's context length (`CONTEXT_LENGTH`), offload mode (`OFFLOAD=experts` for MoE, `layers` for dense), model id (`ALIAS`), recommended sampling, and any extra per-model flags (`EXTRA_ARGS`, e.g. `--reasoning-format deepseek` so thinking presets return their reasoning as `reasoning_content`). On startup, `llama/start.sh` turns the listed presets into the router's model list; the server flags shared by all models (q8_0 KV cache, flash attention, `--jinja` for tool calls, one slot) are set there too.

Downloads are stored under `/models/<repo>/<revision>/` in the `LLAMA_MODELS_VOLUME` volume, so bumping a pin fetches a fresh copy rather than reusing an old one.

### Adding a model

1. **Write a preset.** Copy a file in `llama/presets/` to `<name>.env` and change the pin, `CONTEXT_LENGTH`, `OFFLOAD`, `ALIAS` and sampling. Use the model card's recommended sampling, and pin `MODEL_REVISION` to a commit hash, not `main`. `ALIAS` must be unique across presets.
2. **Download it and restart.** Add `<name>` to `LLAMA_PRESETS` in `.env`, then run `docker compose up -d`. llama-pull downloads the file, and the server restarts with the new model in its list. `docker compose logs llama` should show it, and so should `curl -s localhost:8080/v1/models`.
3. **Register it with your clients.** Clients that keep their own list of models need an entry with the new `ALIAS` as its model id, usually alongside the context window (match `CONTEXT_LENGTH`), a max output length and whether it reasons (thinking models). Most clients read that list at startup, so restart them afterwards.

To download a preset without serving it yet: `LLAMA_PRESETS=<name> docker compose run --rm llama-pull`.

To remove a model, take it out of `LLAMA_PRESETS` and run `docker compose up -d`. Its file stays in the volume until you delete it.

## Using it

Any OpenAI-compatible client works with base URL `http://127.0.0.1:8080/v1` and any API key. Every request must name a model id in its `model` field. To switch models, just ask for a different one.

```bash
curl -s http://localhost:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"qwen3-next-80b-a3b","messages":[{"role":"user","content":"Say hi in five words."}]}' \
  | jq -r '.choices[0].message.content'
```

`GET /v1/models` lists the model ids and shows which one is loaded.

Tool-call check: `tool_calls` should be populated and `content` empty. If `content` contains raw `<tool_call>` text instead, the chat template isn't being parsed.

```bash
curl -s http://localhost:8080/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "model": "qwen3-next-80b-a3b",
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

Changes to `.env` or to a preset take effect after `docker compose up -d` (or `docker compose restart llama` if only a preset file changed).

`LLAMA_N_CPU_MOE` is the main speed knob for the MoE presets: the number of the 48 MoE expert layers kept in system RAM. Lower it to put more on the GPU; stop while `nvidia-smi` still shows some VRAM free with the model loaded. On a 12 GB card, 43 leaves ~2 GB headroom at 128k context and runs at roughly 220 tok/s prompt processing and 31–35 tok/s generation. For raw speed numbers, run `llama-bench` from the full image against the same file.

For the dense `qwen3.8-27b` preset, `LLAMA_N_GPU_LAYERS` (of 64) is the knob instead: raise it until `nvidia-smi` shows VRAM nearly full. Every layer left in RAM is read from system memory on every token, so generation speed is bounded by RAM bandwidth.

Context length is set per preset (`CONTEXT_LENGTH`). It's cheap to raise on Qwen3-Next (KV cache on only 12 of 48 layers) but not on Qwen3.8-27B, where KV memory comes out of the same VRAM as the GPU layers. Clients that track the context window must match.

The container is capped at `LLAMA_MEM_LIMIT` and marked as the kernel's first OOM victim, so it can share a machine you're also working on. If `docker stats` shows it pinned at the cap, use a smaller quant rather than raising the cap.

## Layout

| Path | What |
|---|---|
| `docker-compose.yml` | `llama` + `llama-pull`. |
| `docker-compose.network.yml` | Optional overlay to join an external network. |
| `.env.example` | Settings; copy to `.env`. |
| `llama/start.sh` | Entrypoint: builds the router's model list from the presets, sets the shared `llama-server` flags. |
| `llama/presets/` | One file per model. |
| `llama-pull/` | GGUF downloader image (`huggingface_hub`, pinned). |
