## Project Summary
- A dockerized local LLM: llama.cpp `llama-server` in router mode, serving the presets listed in `LLAMA_PRESETS` (from `llama/presets/`) one at a time behind an OpenAI-compatible API.
- Extracted from ../local_runner. Primarily for local experimentation.
- Docker needs sudo on this machine.
- `bin/llamabox` is the launcher (up/down/status/load/unload/logs/pull); keep it bash 3.2-compatible like pibox's and update the README table when adding commands.
