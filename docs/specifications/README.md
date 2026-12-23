# Specifications

External specifications model-hoarder relies on, linked; none is collected yet.

| Specification | Source | Why it applies |
|---|---|---|
| Artificial Analysis Data API | [artificialanalysis.ai/data-api](https://artificialanalysis.ai/data-api) | Independent benchmark scores |
| Epoch AI benchmark data | [epoch.ai/benchmarks](https://epoch.ai/benchmarks) | Independent benchmark scores, as one zip |
| curl: `--variable` and `--expand-header` | [curl.se/docs/manpage.html](https://curl.se/docs/manpage.html#--variable) | The download script's gated lines; curl 8.3 or later |
| GGUF | [ggml-org/ggml: docs/gguf.md](https://github.com/ggml-org/ggml/blob/master/docs/gguf.md) | The quantized format llama.cpp and Ollama load |
| Hugging Face Hub API | [huggingface.co/docs/hub/api](https://huggingface.co/docs/hub/api) | Discovery, popularity, eval results, checksums, and download URLs |
| MLX | [ml-explore/mlx](https://github.com/ml-explore/mlx) | The format oMLX and other Apple silicon runtimes load |
| ModelScope API | [modelscope.cn/openapi/v1/models](https://modelscope.cn/openapi/v1/models); found by trial, documentation not yet located | Popularity among Chinese labs |
| models.dev | [anomalyco/models.dev](https://github.com/anomalyco/models.dev) | Model metadata, Hugging Face links, and benchmark scores, from `models/<lab>/<model>.toml` |
| OpenRouter models API | [openrouter.ai/docs: List all models](https://openrouter.ai/docs/api/api-reference/models/get-models) | Maps OpenRouter's ranked models to Hugging Face IDs |
