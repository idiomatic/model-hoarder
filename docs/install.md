# Installing archived models

How to serve archived models with local inference servers, offline, straight from the archive.

* **Limit:** written from each server's documentation on December 21, 2026, and untested: running the models these servers need takes more memory than the machines at hand have yet.[^user-install-untested]

## The archive

* **Layout:** the download script mirrors Hugging Face, so each model is a directory `<archive>/<owner>/<repo>/` holding the files the selection chose, not necessarily every file in the repository; `<archive>` below is wherever the script ran.[^memory]
* **Checking:** before serving, or after copying the archive, run `sha256sum -c */*.sha256` in its root; see [download-script.md](download-script.md#running-it).[^user-script]
* **Offline:** servers built on Hugging Face's libraries (mlx-lm, vLLM, SGLang) may contact the Hub even for a local path; set `HF_HUB_OFFLINE=1` to stop them.[^memory]
* **In place:** every server below loads the archive's files where they are, or through a symbolic link, so nothing is copied; Ollama is the exception, as `ollama create` copies the weights into its own store.[^memory]

## Choosing a server

| Variant | Servers | Platforms |
|---|---|---|
| GGUF (`*.gguf`) | llama.cpp, Ollama, LM Studio | macOS, Linux, Windows |
| MLX (`mlx-community/*` and other MLX repositories) | mlx-lm, oMLX, LM Studio | macOS on Apple silicon |
| Original weights (`*.safetensors`), FP8, AWQ, GPTQ | vLLM, SGLang | Linux with GPUs |

* **Formats:** what each variant is and why it exists is in [docs/notes-2026-12.md](notes-2026-12.md#formats).

## GGUF repositories

* **Several quantizations:** a GGUF repository such as `unsloth/<model>-GGUF` usually holds many quantizations, as files (`<model>-Q4_K_M.gguf`) or as subdirectories (`UD-Q4_K_XL/`); the archive holds only those selected.[^memory]
* **Split files:** a large quantization is split into shards named `<name>-00001-of-0000N.gguf`; llama.cpp and Ollama load the set as described below, and `llama-gguf-split --merge <first-shard> <merged>.gguf` makes a single file for servers that can't.[^llama-gguf-split]
* **Vision:** a multimodal model's image encoder is a separate `mmproj-*.gguf` in the same repository; it must be archived too for image input.[^llama-server]

## llama.cpp

[llama-server](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) serves GGUF files with an OpenAI-compatible API on port 8080.[^llama-server]

* **One model:** `llama-server -m <archive>/<owner>/<repo>/<file>.gguf`; for a split model, name the first shard (`-00001-of-0000N.gguf`).
* **Many models:** `llama-server --models-dir <dir>` starts a router that loads models on request; `<dir>` holds single GGUF files, or one subdirectory per model for shards or an `mmproj-*.gguf`, so link each archived model in rather than pointing at the archive's root.
* **Chat template:** read from the GGUF's metadata; override with `--chat-template-file <file>` if tool calls fail.
* **Offline:** `--offline` keeps it from contacting Hugging Face.

## Ollama

[Ollama](https://github.com/ollama/ollama/blob/main/docs/import.mdx) imports a model into its own store from a `Modelfile`, then serves it on port 11434.[^ollama-import]

* **Modelfile:** a file named `Modelfile` containing `FROM <archive>/<owner>/<repo>/<file>.gguf`; for a split model, `FROM <archive>/<owner>/<repo>/<name>-*.gguf`, a wildcard matching every shard.
* **Import:** `ollama create <name> -f Modelfile`, then `ollama run <name>`.
* **Original weights:** `FROM <archive>/<owner>/<repo>` imports a directory of safetensors, for architectures Ollama supports.
* **Space:** the import copies the weights into Ollama's store (`~/.ollama/models` by default), so the model takes twice the disk until the archive's copy is moved elsewhere.
* **Chat template:** if replies run on or show raw tokens, add a `TEMPLATE` from the model's card; see the [Modelfile reference](https://github.com/ollama/ollama/blob/main/docs/modelfile.mdx).[^ollama-modelfile]

## LM Studio

[LM Studio](https://lmstudio.ai/docs/app/advanced/import-model) keeps models in `~/.lmstudio/models/<publisher>/<model>/`, the same layout as the archive.[^lmstudio-import]

* **Link:** `ln -s <archive>/<owner>/<repo> ~/.lmstudio/models/<owner>/<repo>` (after `mkdir -p ~/.lmstudio/models/<owner>`); LM Studio lists it at next launch.
* **Import:** `lms import <file>.gguf` moves or copies a single GGUF in, interactively; experimental.
* **Variants:** GGUF everywhere, and MLX on Apple silicon.

## mlx-lm

[mlx-lm](https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/SERVER.md) serves an MLX model with an OpenAI-compatible API on `localhost:8080`; its docs advise against production use.[^mlx-lm-server]

* **Serve:** `HF_HUB_OFFLINE=1 mlx_lm.server --model <archive>/<owner>/<repo>`; a path, not a repository name, so it reads the archive rather than the Hugging Face cache.

## oMLX

[oMLX](https://github.com/jundot/omlx) is an MLX server for Apple silicon, run from the menu bar or the command line, with an OpenAI-compatible API on port 8000.[^omlx]

* **Model directory:** it discovers models in subdirectories of its model directory, `~/.omlx/models` by default.
* **Link:** `ln -s <archive>/<owner>/<repo> ~/.omlx/models/<repo>`, or serve a directory of such links with `omlx serve --model-dir <dir>`, which saves the setting to `~/.omlx/settings.json`.

## vLLM

[vLLM](https://docs.vllm.ai) serves original, FP8, AWQ, and GPTQ weights on GPUs, with an OpenAI-compatible API on port 8000.[^memory]

* **Serve:** `HF_HUB_OFFLINE=1 vllm serve <archive>/<owner>/<repo>`; the quantization is read from the repository's config.
* **GGUF:** experimental, through the `vllm-gguf-plugin` package: `vllm serve <file>.gguf --tokenizer <archive>/<base-owner>/<base-repo>`, with the tokenizer taken from the base model's repository, which then must be archived too (its tokenizer files at least).[^vllm-gguf]

## SGLang

[SGLang](https://docs.sglang.ai) serves the same variants as vLLM, with an OpenAI-compatible API on port 30000.[^sglang]

* **Serve:** `HF_HUB_OFFLINE=1 python3 -m sglang.launch_server --model-path <archive>/<owner>/<repo>`.

## Checking a server

* **Request:** every server above speaks OpenAI's chat API; replace the port and model name:

  ```sh
  curl localhost:8080/v1/chat/completions -H 'Content-Type: application/json' \
    -d '{"model": "<name>", "messages": [{"role": "user", "content": "Say this is a test."}]}'
  ```

* **Model names:** `curl localhost:<port>/v1/models` lists what the server calls each model.

[^user-install-untested]: The user's choice, December 2026: instructions written, not tested, for lack of memory to run the models.
[^llama-gguf-split]: [llama.cpp's gguf-split README](https://github.com/ggml-org/llama.cpp/blob/master/tools/gguf-split/README.md).
[^llama-server]: [llama.cpp's server README](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md): `-m`, `--models-dir` and its directory layout, `--chat-template-file`, and `--offline`.
[^ollama-import]: [Ollama's import guide](https://github.com/ollama/ollama/blob/main/docs/import.mdx).
[^ollama-modelfile]: [Ollama's Modelfile reference](https://github.com/ollama/ollama/blob/main/docs/modelfile.mdx).
[^lmstudio-import]: [LM Studio's Import Models page](https://lmstudio.ai/docs/app/advanced/import-model).
[^mlx-lm-server]: [mlx-lm's SERVER.md](https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/SERVER.md).
[^omlx]: [oMLX's README](https://github.com/jundot/omlx).
[^vllm-gguf]: [vLLM's GGUF page](https://github.com/vllm-project/vllm/blob/main/docs/features/quantization/gguf.md).
[^sglang]: [SGLang's tutorial on sending a request](https://docs.sglang.ai/basic_usage/send_request.html).
[^user-script]: The user's direction, December 2026, on the download script's format; see [docs/download-script.md](download-script.md).
[^memory]: Suggested by an agent, with no source.
