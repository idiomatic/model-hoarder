# Benchmarks

The benchmarks model-hoarder reads, shows, or watches: what each measures, its versions, and how many models models.dev reports it for. Update it when the models.dev submodule is refreshed, the index's columns change, or a benchmark comes into view.[^user-catalog]

## Coverage

* **Counted:** open-weight models in [vendor/models.dev](../vendor/models.dev) with an entry, by name (ignoring case) and version, at submodule commit `8290d399` (December 22, 2026); `model-hoarder benchmarks` lists every entry.[^user-catalog]
* **Recount:** `model-hoarder benchmarks | awk -F'\t' 'NR>1{m[tolower($3)"\t"$4"\t"$1"/"$2]=1} END{for(k in m){split(k,a,"\t"); c[a[1]"\t"a[2]]++} for(b in c) print c[b]"\t"b}' | sort -rn`.[^memory]

## Catalog

| Benchmark | Version | Models | Measures | Source | Code | Used |
|---|---|--:|---|---|:-:|---|
| GPQA Diamond | | 98 | Graduate-level science multiple choice, 198 questions | [paper](https://arxiv.org/abs/2311.12022) | [![idavidrein/gpqa](github.svg)](https://github.com/idavidrein/gpqa) | index column; opencode.ai |
| SWE-bench Verified | | 40 | Resolving real GitHub issues in Python repositories; 500 human-checked tasks | [swebench.com](https://www.swebench.com) | [![SWE-bench/SWE-bench](github.svg)](https://github.com/SWE-bench/SWE-bench) | index column |
| DeepSWE | 1.1 | 40 | Long-horizon coding agents on 113 original tasks in 91 repositories and 5 languages, run on mini-swe-agent | [deepswe.datacurve.ai](https://deepswe.datacurve.ai) | [![datacurve-ai/deep-swe](github.svg)](https://github.com/datacurve-ai/deep-swe) | opencode.ai; the notes |
| DeepSWE | none | 9 | As 1.1, version unstated | | [![datacurve-ai/deep-swe](github.svg)](https://github.com/datacurve-ai/deep-swe) | |
| Terminal-Bench | 2.1 | 32 | Agents completing tasks in a terminal | [tbench.ai](https://www.tbench.ai) | [![harbor-framework/terminal-bench-2](github.svg)](https://github.com/harbor-framework/terminal-bench-2) | index column; opencode.ai |
| Terminal-Bench | 4.0 | 24 | As 2.1, later task set | | [![harbor-framework/terminal-bench](github.svg)](https://github.com/harbor-framework/terminal-bench) | |
| Terminal-Bench | 4.1 | 23 | As 2.1, later task set | | [![harbor-framework/terminal-bench](github.svg)](https://github.com/harbor-framework/terminal-bench) | the notes, as v4 |
| Terminal-Bench | 2.0 | 4 | As 2.1, earlier task set | | [![harbor-framework/terminal-bench-2](github.svg)](https://github.com/harbor-framework/terminal-bench-2) | |
| SWE-bench Pro | none | 29 | Harder, longer software-engineering tasks than SWE-bench | | [![scaleapi/SWE-bench_Pro-os](github.svg)](https://github.com/scaleapi/SWE-bench_Pro-os) | opencode.ai |
| SWE-bench Pro | 2, 1 | 7, 4 | |  | [![scaleapi/SWE-bench_Pro-os](github.svg)](https://github.com/scaleapi/SWE-bench_Pro-os) | |
| Humanity's Last Exam | | 28 | Expert-written questions across many fields | [lastexam.ai](https://lastexam.ai) | [![centerforaisafety/hle](github.svg)](https://github.com/centerforaisafety/hle) | index column, as HLE; opencode.ai |
| BrowseComp | | 15 | Agents finding hard-to-find facts by browsing the web | [OpenAI](https://openai.com/index/browsecomp/) | [![openai/simple-evals](github.svg)](https://github.com/openai/simple-evals) | opencode.ai |
| Agents' Last Exam | | 12 | Agents doing long-horizon professional work across 55 subdomains, graded against hidden references | [agents-last-exam.org](https://agents-last-exam.org) | [![rdi-berkeley/agents-last-exam](github.svg)](https://github.com/rdi-berkeley/agents-last-exam) | the notes, as ALE-cli |
| ProgramBench | | 7 | Agents rebuilding a program from only its binary and documentation; 200 tasks | [programbench.com](https://programbench.com) | [![facebookresearch/ProgramBench](github.svg)](https://github.com/facebookresearch/ProgramBench) | the notes |
| GDPval-AA | 2, v2, 2.1, none | 4, 1, 2, 3 | Artificial Analysis's run of GDPval: economically valuable work tasks | [Artificial Analysis](https://artificialanalysis.ai) | [![ArtificialAnalysis/Stirrup](github.svg)](https://github.com/ArtificialAnalysis/Stirrup) | the notes, as v2.1 |
| FrontierFinance | | 0 | Agents answering 220 expert-written investment-research questions, graded against 11,543 rubrics | [samaya.ai](https://samaya.ai/benchmarks/frontier-finance) | [![samaya-ai/frontier-finance](github.svg)](https://github.com/samaya-ai/frontier-finance) | the notes |
| StepCodeBench | | 0 | StepFun's in-house software-engineering tasks in 553 repositories and 33 languages; the tasks are private | [StepFun](https://www.stepfun.com/step-5-preview) | | the notes |
| DRACO | | 0 | Deep-research agents' reports on 100 tasks in 10 domains, graded by expert rubrics | [Perplexity](https://www.perplexity.ai/hub/blog/evaluating-deep-research-performance-in-the-wild-with-the-draco-benchmark) | [HF](https://huggingface.co/datasets/perplexity-ai/draco) | the notes |

* **Used:** "index column" is a column of the archive's index ([download-script.md](download-script.md#index)); "opencode.ai" is that site's benchmark picker's six, as the user saw them on December 22, 2026, presumably from models.dev; "the notes" is the user's list of benchmarks to evaluate models by, in [notes-2026-12.md](notes-2026-12.md).[^user-catalog]
* **Measures:** as an agent recalls them, from each benchmark's own page where linked; "Unknown" where no source was at hand.[^memory]
* **Code:** the benchmark's repository, shown as GitHub's mark ([github.svg](github.svg), from Primer Octicons, MIT License) to keep the column narrow, its tasks and harness, each checked to exist on December 23, 2026; a later version's row links its own repository where it moved, as Terminal-Bench 2 and 4; for GDPval-AA, Artificial Analysis's harness, Stirrup; for DRACO, its Hugging Face dataset, `HF`, as it has no repository of its own; blank for StepCodeBench, whose tasks are private.[^user-bench-code]
* **Unlisted:** about 100 other benchmarks, each reported for fewer models, such as SciCode (16), NL2Repo (14), and SWE-bench Multilingual (12).

[^user-catalog]: The user's request, December 22, 2026, to maintain a benchmark catalog, with opencode.ai's picker as an example; the layout and counts are an agent's.
[^memory]: Suggested by an agent, with no source.
[^user-bench-code]: The user's request, December 23, 2026, for a column linking each benchmark's source code; the links are an agent's, from each benchmark's site, paper, or a search.
