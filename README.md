# llamabox

A local LLM in Docker: llama.cpp's `llama-server` behind an OpenAI-compatible API at `http://127.0.0.1:8700/v1`.

- Serves several models, **one at a time**. Each request names its model; the server loads it on demand and unloads the previous one.
- Models run split between GPU and system RAM, so a 35B MoE model (48 GiB on disk) runs on a 12 GB card.

## Prerequisites

- An NVIDIA GPU with 12 GB+ of VRAM, and 48 GB+ of system RAM. Numbers in this README come from a 12 GB RTX 4070.
- `curl` and `jq`, for the launcher.
- Docker with Compose v2 and the NVIDIA container toolkit:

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
  docker run --rm --gpus all nvidia/cuda:13.0.0-base-ubuntu22.04 nvidia-smi
  ```

## Quick start

```bash
cp .env.example .env                              # pick models: LLAMA_PRESETS
docker volume create llamabox-models              # once
ln -s "$PWD/bin/llamabox" ~/.local/bin/llamabox   # or run bin/llamabox directly
llamabox up                                       # first run downloads each model (~52 GB for qwen4)
```

- If your user isn't in the `docker` group, set `LLAMABOX_DOCKER=sudo docker` in `.env`.
- The server starts with no model loaded. The first request for a model loads it: ~10–60 s from the page cache, longer from disk.
- When you're done: `llamabox unload` frees the RAM and keeps the server up; `llamabox down` stops it. It doesn't restart after a reboot.

## The launcher

`bin/llamabox` wraps `docker compose` and the server's model API. It works from any directory and reads settings from the environment, then `.env`.

| Command | Does |
|---|---|
| `llamabox up` | Start the server, downloading any missing model first. Waits until it answers. Also applies `.env` changes. |
| `llamabox down` | Stop and remove the container. The models volume is kept. |
| `llamabox status` | Running or not, each model's state, and memory use. |
| `llamabox load <id>` | Load a model now and wait for it (e.g. before starting a client). |
| `llamabox unload [<id>]` | Free the loaded model's RAM. The next request reloads it. |
| `llamabox logs` | Follow the server log. Extra args go to `docker compose logs`. |
| `llamabox pull <preset>...` | Download presets without serving them. |
| `llamabox backup [<preset>...]` | Copy models to the NFS share (all of them, or just these presets). See [Backing up models](#backing-up-models). |
| `llamabox restore [<preset>...]` | Copy models back from the share into the volume. |

`<id>` is a model id such as `qwen4-35b-a3b` (a preset's `ALIAS`), not a preset name.

## Models

Each file in `llama/presets/` is one model. `LLAMA_PRESETS` in `.env` (comma-separated) chooses which ones the server offers.

| Preset | Model id | Model | Notes |
|---|---|---|---|
| `qwen4-35b-a3b` | `qwen4-35b-a3b` | Qwen4-35B-A3B (MoE), UD-Q6_K_XL (28 GiB + 20 GiB engram, read from disk) | Thinks; built for agentic coding; reads images (vision projector, 0.84 GiB) |
| `inkling-2-mini` | `inkling-2-mini` | Inkling 2 Mini (looped MoE), UD-IQ4_XS (15 GiB) | Thinks; meant as a review subagent. `OFFLOAD=auto`: ~31 tok/s on the 4070 |
| `mistral-5-nano` | `mistral-5-nano` | Mistral 5 Nano preview (MoE, 95B, 7B active), UD-Q3_K_XL (46.5 GiB) | Thinks; reads images (vision projector, 3.1 GiB, in RAM: slower image encoding). Experimental preview. ~27 tok/s, ~540 tok/s prompt processing on the 4070 (slower until the experts are cached after a restart) |

What a preset sets:

| Key | Meaning |
|---|---|
| `MODEL_REPO`, `MODEL_REVISION`, `MODEL_FILE` | The pinned GGUF on Hugging Face. Stored under `/models/<repo>/<revision>/`, so a new pin downloads a fresh copy. For a split GGUF, name the `-00001-of-0000N` shard; every shard is downloaded. |
| `MMPROJ_FILE` | Optional. The vision projector GGUF, from the same repo and revision. Lets the model read images in requests. It's loaded on the GPU, so it takes VRAM. |
| `ALIAS` | The model id clients send. Unique across presets. |
| `CONTEXT_LENGTH` | Context window, in tokens. |
| `OFFLOAD` | `experts` (MoE: needs `N_CPU_MOE`), `layers` (dense: needs `N_GPU_LAYERS`), or `auto` (llama.cpp sizes the split to free VRAM at load time). |
| `N_CPU_MOE` | `experts` only: how many layers keep their MoE experts in system RAM. Lower is faster until VRAM runs out. |
| `N_GPU_LAYERS` | `layers` only: how many whole layers go on the GPU. Higher is faster until VRAM runs out. |
| `TEMP`, `TOP_P`, `TOP_K`, `MIN_P` | Sampling defaults, from the model card. |
| `EXTRA_ARGS` | Extra `llama-server` flags for this model, e.g. `--reasoning-format deepseek` to return thinking as `reasoning_content`. |

Flags shared by every model (q8_0 KV cache, flash attention, `--jinja` for tool calls, one slot) are in `llama/start.sh`.

### Adding a model

1. **Write a preset.** Copy a file in `llama/presets/` to `<name>.env` and edit it. Pin `MODEL_REVISION` to a commit hash, not `main`.
2. **Download and restart.** Add `<name>` to `LLAMA_PRESETS` in `.env`, then `llamabox up`. Check with `llamabox status`.
3. **Register it with your clients.** Clients that keep their own model list need an entry with the new `ALIAS` as its id, usually with its context window (`CONTEXT_LENGTH`), max output length and whether it reasons. Restart them afterwards.

To remove a model, take it out of `LLAMA_PRESETS` and run `llamabox up`. Its file stays in the volume until you delete it.

## Using it

Point any OpenAI-compatible client at `http://127.0.0.1:8700/v1`, with any API key. Every request must set `model` to a model id; asking for a different one switches models.

```bash
curl -s localhost:8700/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Say hi in five words."}]}' \
  | jq -r '.choices[0].message.content'
```

Model management endpoints (what `llamabox status`, `load` and `unload` use):

| Endpoint | Does |
|---|---|
| `GET /models` | Model ids and each one's state. |
| `POST /models/load` `{"model": "<id>"}` | Start loading a model. |
| `POST /models/unload` `{"model": "<id>"}` | Unload a model. |

**Tool-call check.** The reply should have `tool_calls` set. Raw `<tool_call>` text in `content` means the chat template isn't being applied.

```bash
curl -s localhost:8700/v1/chat/completions -H 'Content-Type: application/json' -d '{
  "model": "qwen4-35b-a3b",
  "messages": [{"role":"user","content":"How do I handle input in a Node2D? Look it up first."}],
  "tools": [{"type":"function","function":{"name":"search_docs","description":"Search local docs. CALL THIS BEFORE writing code against a documented API.","parameters":{"type":"object","properties":{"query":{"type":"string"},"k":{"type":"integer"}},"required":["query"]}}}]
}' | jq '.choices[0].message | {content, tool_calls}'
```

**Image check** (models with `MMPROJ_FILE`). The reply should describe the picture. An error saying images aren't supported means the projector isn't loaded.

The image goes through a pipe, not the command line: Linux caps one argument at 128 KiB, and an encoded screenshot is often bigger.

```bash
base64 -w0 some-picture.png | jq -Rs '{
  model: "qwen4-35b-a3b",
  messages: [{role: "user", content: [
    {type: "text", text: "What is in this image?"},
    {type: "image_url", image_url: {url: ("data:image/png;base64," + .)}}]}]
}' | curl -s localhost:8700/v1/chat/completions -H 'Content-Type: application/json' -d @- \
  | jq -r '.choices[0].message.content'
```

Each image takes context tokens, like text. Clients need to know the model reads images: in Pi's `models.json`, add `"input": ["text", "image"]` to its entry.

### From other containers

The port is published on 127.0.0.1 only. To let containers on another Docker network reach `http://llama:8700/v1`, set in `.env`, then `llamabox up`:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.network.yml
LLAMA_NETWORK=pibox-sandbox   # any existing network
```

## Tuning

Apply changes with `llamabox up`. **If you only edited a preset file**, that doesn't restart the server: run `llamabox down && llamabox up`.

- **`N_CPU_MOE`** (per preset): how many layers keep their MoE experts in system RAM. Lower is faster until VRAM runs out; check `nvidia-smi` with a model loaded. `qwen4-35b-a3b` (40 layers) starts at 34, which leaves room for the 128k KV cache on 12 GB (each step is ~0.8 GiB of Q6 experts); lower it until VRAM runs out. The vision projector also sits in VRAM; if a load fails for lack of it, raise `N_CPU_MOE` by one or two.
- **`CONTEXT_LENGTH`** (per preset): cheap to raise on `qwen4-35b-a3b`, which keeps KV cache on only 10 of 40 layers. Clients that track the context window must match.
- **`LLAMA_MEM_LIMIT`** (default `42g`): the container's memory cap. It's also first in line for the kernel's OOM killer, so it can share a desktop machine. If `docker stats` shows it pinned at the cap, use a smaller quant rather than raising the cap.

## Backing up models

`llamabox backup` copies the models volume to an NFS share, such as a NAS, into `llamabox-models/` inside the export. It uses the same `<repo>/<revision>/` layout as the volume. `llamabox restore` copies models back, so a wiped or new machine doesn't have to download them again. Both copy only missing or changed files and never delete anything. A model you remove locally stays on the share. An interrupted copy resumes where it stopped.

Docker mounts the share only while a backup or restore runs, so the host needs no fstab entry. The NFS client (`nfs-common`) must be installed.

**On the NAS** (TrueNAS: Shares → UNIX (NFS) Shares → your share → Edit):

- **Networks/Hosts:** limit the share to this machine's IP.
- **Advanced → Mapall User / Mapall Group:** set to the user and group that own the dataset. The copy runs as root, and NFS maps root to `nobody` by default, so without this the copy fails with "Permission denied". Maproot User `root` / Group `wheel` also works but gives this machine root on the share.
- **System → Services → NFS:** running, with NFSv4 enabled. If you only enable NFSv3, set `LLAMA_BACKUP_NFS_OPTS=nfsvers=3`.

**In `.env`:**

```bash
LLAMA_BACKUP_NFS_HOST=192.168.1.10   # the NAS (an IP is safest)
LLAMA_BACKUP_NFS_PATH=/mnt/data      # the exported path
```

Then:

```bash
llamabox backup                  # everything in the volume
llamabox backup qwen4-35b-a3b    # one preset
llamabox restore                 # everything on the share
```

The first backup is large (~52 GB for qwen4). Over gigabit Ethernet that takes about 8 minutes.

## Layout

| Path | What |
|---|---|
| `bin/llamabox` | The launcher. |
| `docker-compose.yml` | `llama` (the server) and `llama-pull` (one-shot downloader it waits for). |
| `docker-compose.network.yml` | Optional overlay to join an external network. |
| `docker-compose.backup.yml` | Overlay for `backup`/`restore`: the NFS volume and the copy job. The launcher adds it. |
| `.env.example` | Settings; copy to `.env`. |
| `llama/start.sh` | Entrypoint: builds the model list from the presets, sets shared server flags. |
| `llama/presets/` | One file per model. |
| `llama-pull/` | Downloader image (`huggingface_hub`, pinned, and rsync), `pull.sh` (downloads), and `sync.sh` (backup/restore). |

## License

Licensed under the GNU General Public License, version 3 or (at your option) any later version (`GPL-3.0-or-later`). See [LICENSE](LICENSE) for the full text.
