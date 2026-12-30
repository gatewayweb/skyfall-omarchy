# Tuning a model for Skyfall on Omarchy

**What this is.** A researched plan, not a finished model. No adapter has been trained for this
fork and none has been loaded into llama.cpp here: the desktop this fork was built on has an
integrated Radeon 760M (no CUDA or ROCm training stack, 30 GB of RAM). Training belongs on a
rented GPU. What the fork already has is the loader side: an optional `adapter` in a model entry,
passed to `llama-server --lora`, and `skyfall models get/remove` handling that file. That side was
exercised with a stand-in adapter file (listed, counted in the size, required for "installed",
removed with the model); no real trained adapter has been through it.

**Short answer.** Fine-tune the **text decoder** of Gemma 4 E2B with a small LoRA on Skyfall's
own prompt strings, using Omarchy screens and dictated phrasing as the local data, and leave the
vision encoder and the pointer alone. Export it either as a GGUF LoRA adapter loaded over the
existing `gemma-4-e2b` base or as a merged GGUF. The pointer is better improved with a stronger
pointing model than with training.

## What is already known

Upstream publishes only an Apple Core AI bundle (`KamilPyc/gemma-4-E2B-skyfall-coreai`), so its
weights cannot be used here, but its model card says how it was made:

- Base: `google/gemma-4-E2B-it-qat-mobile-transformers`, Google's quantization-aware mobile weights.
- A **quantization-aware LoRA** (rank 16, alpha 32) on the attention and MLP linears of the **text
  decoder only**; the vision encoder is frozen. One epoch, learning rate 2e-4, about 8.3 h on an
  M4 Pro. 30,767 training rows, 1,756 validation rows, all permissively licensed.
- Against the official base model on held-out macOS screens (UiPad test split): router accuracy
  53.1% → 99.4%, "pick none when nothing fits" 69.2% → 100%, verify 98.9% → 100%, whole tasks in
  `skyfall bench tasks` 49/52 for the base vs 50/52 (v1.0) and 49/52 (v1.1) for the tuned models.
  The model card says most of the gain comes from training on accessibility-tree rows in the exact
  prompt formats; reinforcement learning on screenshot points added little (93 → 96 of 200).

A community LoRA (`YonghaoZhao`'s bilingual model) shows the same recipe works with ordinary
Hugging Face tools on `google/gemma-4-E2B-it`: PEFT LoRA, rank 8, alpha 16, learning rate 8e-5,
one epoch, 14,998 rows, about 0.24% of parameters trainable, text decoder only. It matched the
unfinetuned base on the 52 English tasks (49/52) and improved Chinese and mixed-language
requests. Its published `train_lora.py` scores exact first-token logits the way Skyfall does,
which makes a good starting point for our training script.

The lesson for this fork: tuning clearly fixes **routing** (decline, ask, press, answer), **`none`**
decisions and **verification**; pointing on screenshots is a separate, harder vision problem.

**Not planner failures, seen on nyx (December 30, 2026).** Chrome had been started without
`--force-renderer-accessibility`, so `skyfall ax-dump` showed 0 elements; "Search for a new computer
monitor" and "filter to LG" on Amazon became Ctrl+F (the browser's Find) because Skyfall could not
see the page's search box or LG filter, while "search amazon for computer monitors" worked through
the deterministic URL table. Installing is a deterministic order too, not a planner skill a LoRA
can teach: "install t3 code" now resolves through Omarchy's own install menu catalog and package
names through `omarchy-pkg-add` or `omarchy-pkg-aur-add` (README). Enable the browser flag (README)
before recording Chrome trees or blaming the planner. The pointer here was also switched from
`holo-3.1-0.8b` to `holo-3.1-4b`, which costs no training.

## Options, in order

1. **LoRA on the Gemma 4 E2B text decoder** — recommended first move.
   - Base: `google/gemma-4-E2B-it` (about 10.3 GB, standard `transformers` + `peft`; the community
     recipe is known to work). `google/gemma-4-E2B-it-qat-mobile-transformers` is upstream's exact
     base (2.5 GB) but needs custom fake-quantization code for quantization-aware training; only
     worth it if plain LoRA plateaus.
   - Rank 16, alpha 32, dropout 0.05, on `model.language_model.layers.*.self_attn.{q,k,v,o}_proj`
     and `...mlp.{gate,up,down}_proj`; vision and audio towers frozen.
   - Loss on the answer only (`completion + "<turn|>"`, prompt tokens masked), one epoch, learning
     rate 2e-4 with cosine decay and a warmup, max length 1536–4096 (long accessibility trees
     exist), batch 8–16 with gradient accumulation. The community script is a working template;
     change the model path, target modules and dataset.
   - Hardware: one rented 24 GB GPU (L4, A10G, RTX 4090 or similar), roughly a few hours and a few
     dollars. About 25 GB of disk for the HF checkpoint, merged output and conversion.
2. **A stronger pointer instead of training one.** `holo-3.1-0.8b` finds 59 of 115 pictures
   (39 of the 51 ordinary ones); `holo-3.1-4b` finds 80 (47 of 51). Switching the pointer
   (`skyfall models use gemma-4-e2b --pointer holo-3.1-4b`) costs no training. Training a pointer
   would be a separate image-text LoRA on a different model family with screenshot data; upstream's
   tuned model still missed about half of its screenshot targets, so do not expect a small LoRA to
   solve this.
3. **E4B with the same recipe** if E2B cannot reach the accuracy wanted. More VRAM and slower.
4. **Full fine-tuning or QAT-aware training on the mobile weights** — only for matching upstream
   exactly; much more work, not needed for a first Omarchy model.
5. **No training at all** — deterministic orders in `DesktopOrders.swift` and the Omarchy install
   catalog already handle most fixed desktop commands, and the published E2B is decent. Tuning pays
   off on the requests that fall through to the model: Omarchy app names and controls, dictated
   phrasing, and saying "no" / "ask" / "none" instead of guessing.

## Data

Everything is trained on the exact strings Skyfall sends to the model. They are defined in Swift
and must be read from there, not retyped:

| Question | Prefix | Suffix | Answer |
|---|---|---|---|
| Pick a control | `prefixText(lines)` (`Model.swift`) | `suffixText(task)` | one candidate id (a single letter) or `none` |
| Verify a pick | the same element list | `verifySuffixText(task,label,role)` | `yes` or `no` |
| Route a request | `routerPrefixText(appName,summary,useLetters)` (`Router.swift`) | `suffixText(task)` | one route word |
| Second opinion | `secondOpinionQuestion(context)` (`SecondOpinion.swift`) | — | `yes` or `no` |
| Answer / chat | Gemma chat template via `/v1/chat/completions` | — | free text |

`prefixLines` produces `A AXButton "Search"` style rows from accessibility elements, so public
accessibility-tree datasets have the right shape.

### What exists today (checked December 2026)

Nothing ready-made is Omarchy's own. What can be used without recording anything new:

- **macOS accessibility trees:** `macpaw-research/Screen2AX-Tree` (Apache-2.0, 1,127 screenshots
  with a serialized AX tree: role, name, position, size, children). Its role/name pairs convert
  straight into `id role "label"` candidate lists for decide and verify prompts; it carries no
  requests or correct answers, so target ids, `none` rows and verify negatives have to be made
  from the trees. `macpaw-research/Screen2AX-Task` (Apache-2.0, 5,933 rows) has a command, a
  target box and a visual description but no tree, and is a separate set of screenshots. Its
  commands are useful request phrasing. `Screen2AX-Element` and `Screen2AX-Group` are bounding-box
  detection sets and do not help a text-only LoRA.
- **UiPad** (`macpaw-research/UiPad`, MIT): 1,056 screen question/answer rows over 352 macOS
  screens (68% with AX JSON). Mostly screen QA, not Skyfall's router/decide/verify formats;
  upstream used its test split for evaluation.
- **Web accessibility trees:** `LangAGI-Lab/Mind2Web-axtree-cleaned-lite` (7,272 rows: cleaned
  accessibility tree, confirmed task, target action, positive/negative candidates), derived from
  Mind2Web (CC-BY-4.0). A third-party conversion with no licence field of its own, so check its
  provenance before shipping anything from it. It uses HTML roles rather than AT-SPI roles, so
  the roles need mapping, but it is the closest public source of browser task rows.
- **Nothing public for Linux or AT-SPI desktops.** Searches of Hugging Face for AT-SPI, Linux
  accessibility trees and Ubuntu accessibility data found none. OSWorld (`xlangai/ubuntu_osworld`,
  Apache-2.0) ships Ubuntu VM snapshots and tasks but no recorded accessibility trees; producing
  them means running the VM snapshots.
- **In this repo, for measuring only:** 16 recorded macOS trees (447 element lines) under
  `tests/fixtures/` (5), `bench/natural/trees/` (6), `bench/everyday/` (4) and `bench/speed/` (1);
  52 simulated tasks in `swift/Sources/SkyfallTaskBench/Tasks.swift` (21 dev, 12 test, 10 heldout,
  9 fresh); 62 spoken commands in `bench/natural/manifest.json`; 11 everyday cases; 40 dev and
  40 test second-opinion cases; 540 synthesized voice clips (30 commands) in `bench/voice/`.
  Apart from the `dev` tasks, these are the test set, not training data.
- **The action log** (`~/.local/share/Skyfall/action-log.jsonl`) has 350 rows with 54 distinct
  requests from December 29–30 (269 done, 65 stopped, 15 paused, 1 paused with held inputs).
  It records request, app, action, target, result and time only — no trees or screenshots. Most
  requests are synthetic bench or test prompts; a handful are real desktop requests (workspace
  switching, volume, Wi-Fi, opening apps). Useful as a hint of what people say and which apps
  they use, not as a training set by itself.

**Live AT-SPI on this desktop:** Omarchy's Qt apps do expose trees (`omacalc` 21 elements with
button names, `folio` 17), so recording them with `skyfall ax-dump --pid` works. `omawrite` showed
only its window, `foot` showed nothing, and Google Chrome showed 0 elements until it is started
with `--force-renderer-accessibility` (`bin/install --browsers` adds that flag). So an Omarchy
set has to be recorded here, mainly from Qt apps and a browser started with that flag.

Sources, in the order they should be added:

- **Omarchy's own screens.** Record accessibility trees of apps installed here (files, terminal,
  browser, settings, calculator, editors) with `skyfall ax-dump`, then write requests for controls
  in them. Add what people actually say here, including Voxtype transcripts of dictated requests
  (spoken phrasing, digits, no punctuation). The action log
  (`~/.local/share/Skyfall/action-log.jsonl`) records what was asked and what ran, which helps
  label successes; label failures by hand. Generate decide rows (correct id and `none` when nothing
  fits), verify rows (yes and no), router rows and refusal/ask rows. Keep private content out:
  redact or synthesize labels rather than shipping personal notes or mail.
- **Public rows** — `macpaw-research/Screen2AX-Tree` and `Screen2AX-Task` (both Apache-2.0) and,
  for browser pages, the Mind2Web accessibility-tree conversion, for decide, verify and router
  rows. They are macOS screens or web pages, so keep Omarchy rows in the mix; do not let the model
  learn only macOS app names.
- **Replay rows** so general answers do not collapse: `OpenAssistant/oasst1` English prompts with
  the base model's own answers, and Skyfall's own answer/question rows.
- **Balance `none`, `decline` and `ask`.** The base model's weak spots were saying `none` (69.2%)
  and routing `decline` (15.4%) and `ask` (0%); include plenty of examples where the right answer
  is a refusal or a question, and negative verify rows.
- **Never train on `test`, `heldout` or `fresh`** in `swift/Sources/SkyfallTaskBench/Tasks.swift`,
  or on the everyday cases; they are the measuring stick. The `dev` split is the only task-bench
  data allowed in training.

Volume: upstream used 30,767 rows, the community run 14,998. A first Omarchy set of roughly
5–15k rows (public rows plus a few hundred to a few thousand real Omarchy rows, weighted toward
what the fork gets wrong) is a reasonable start; let validation decide whether more helps.

## Training and export

These commands are the recipe, not something that was run on this machine. Run them on a rented
GPU box with Python 3.12 and a recent `torch`, `transformers`, `peft`, `datasets` and `accelerate`.

1. Train the LoRA with completion-only loss. Keep a validation split and print exact first-token
   accuracy per question type (router / decide / verify, and per route) before and after, as the
   community `train_lora.py` does; that mirrors how Skyfall scores candidates.
2. Export in one of two forms.

   **Adapter only (fast iteration).** The installed llama.cpp on this desktop is build
   `b1b770d90d` (Nov 2026); its `convert_lora_to_gguf.py` and `conversion_gemma.py` know Gemma 4
   (`Gemma4ForConditionalGeneration`). Use the scripts from the same llama.cpp commit (or newer):

   ```sh
   python convert_lora_to_gguf.py --base /path/to/gemma-4-E2B-it \
     --outfile skyfall-omarchy-e2b-lora.gguf /path/to/lora_output --outtype f16
   ```

   This produces a small adapter file. Skyfall passes it to `llama-server --lora` on top of the
   ordinary `gemma-4-e2b` base. The adapter was trained against the float base while the GGUF base
   is Google's QAT `q4_0`; that approximation usually works but must be checked on the benches. If
   quality drops, use the merged export.

   **Merged GGUF (final model).** Merge the adapter into the HF weights, convert and quantize:

   ```sh
   python convert_hf_to_gguf.py merged_hf --outtype f16 --outfile skyfall-omarchy-e2b-f16.gguf
   llama-quantize skyfall-omarchy-e2b-f16.gguf skyfall-omarchy-e2b-Q4_0.gguf Q4_0
   ```

   The vision encoder was not trained, so the existing `gemma-4-E2B-mmproj.gguf` can stay as the
   eyes file; only the text weights change.

3. Add the model as your own entry in `~/.config/skyfall/models.json` (the fields are
   `ModelOption` in `swift/Sources/SkyfallCore/Linux/ModelCatalog.swift`). Either host the adapter
   GGUF somewhere HTTPS (Hugging Face works) and let `skyfall models get skyfall-omarchy-e2b`
   download and verify it, or put the file in `~/.local/share/skyfall/models/` yourself with the
   right name and byte size. `skyfall models get` skips a file whose size already matches, and
   `sha256` is checked for downloaded files.

   ```json
   {
     "planner": "skyfall-omarchy-e2b",
     "own": [{
       "id": "skyfall-omarchy-e2b",
       "name": "Skyfall Omarchy E2B",
       "note": "Gemma 4 E2B with a LoRA tuned on Skyfall prompts and Omarchy screens",
       "license": "Apache-2.0",
       "weights": { "name": "gemma-4-E2B-qat-q4_0.gguf", "url": "https://huggingface.co/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/675cff42a74c774d6cb76f76d8eacb49b48c9b93/gemma-4-E2B_q4_0-it.gguf", "sha256": "fa401b55b07ee70a54c6dae3903c783a6e65064312529ea57175cb5f8dec6634", "bytes": 3349516256 },
       "eyes": { "name": "gemma-4-E2B-mmproj.gguf", "url": "https://huggingface.co/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/675cff42a74c774d6cb76f76d8eacb49b48c9b93/gemma-4-E2B-it-mmproj.gguf", "sha256": "021059cce659fe7f9170d5599761d7bbaf644b798dab9503aca30dc43e6beb14", "bytes": 986833664 },
       "adapter": { "name": "skyfall-omarchy-e2b-lora.gguf", "url": "https://huggingface.co/YOUR-ACCOUNT/skyfall-omarchy-e2b/resolve/main/skyfall-omarchy-e2b-lora.gguf", "sha256": "PUT-THE-ADAPTER-SHA256-HERE", "bytes": 0 },
       "turns": "gemma", "pointing": "gemma", "imageTokens": 1120, "canPlan": true
     }]
   }
   ```

   Replace the adapter's URL, SHA-256 and byte count with the real file's before using the entry.
   `skyfall models use skyfall-omarchy-e2b --pointer holo-3.1-0.8b` then makes it the planner, and
   `skyfall models list` shows whether all three files are in place. (A merged model needs no
   `adapter`: point `weights` at the new GGUF, give its real SHA-256 and size, and use the same
   `eyes` file.)

## How to tell whether it helped

Measure before and after on the same machine, with the same settings:

- `bin/bench tasks` with `SKYFALL_PLANNER=gemma-4-e2b` and then with the tuned model. Watch the
  per-split totals (`dev`, `test`, `heldout`, `fresh`) and per-need rows. 52 tasks is small: a
  difference of a few tasks can be chance, so prefer changes that hold across splits and across
  runs with `--after-another`.
- `bin/bench second-opinion --split dev` and `--split test`: the tuned model may need a different
  `asksFrom` threshold (`ModelOption.asksFrom`), measured on `dev` and reported on `test`.
- `bin/bench everyday` and `bin/bench pointing` if the pointer changed.
- A short scripted checklist of real Omarchy requests on this desktop, including dictated ones,
  run by hand. The bench apps are simulated Mac apps, so Linux-specific gains only show up here.
- Keep the held-out splits out of training and out of threshold tuning. If a tuned model does not
  beat the base on `test`, `heldout` and `fresh`, do not ship it as the default; a LoRA that only
  memorized the training screens is worse than the base model.
