# MediaProcessing Model Registry

Model binaries are **not stored in git**. They are downloaded automatically at pipeline start by `ModelManager.ps1` when a model is enabled in `Global-Batch.json` settings.

---

## How models are managed

- **Version manifest:** `src/requirements/models/model-manifest.json` is the authoritative registry. It lists each model's expected SHA-256 hash and download URL.
- **Automatic download:** On pipeline start, `Invoke-ModelPreflight` compares each on-disk model's hash against the manifest. If the hash differs (or the file is absent), a background `ThreadJob` downloads the model to `$env:TEMP`, verifies the hash, then moves it into `src/requirements/models/`.
- **Offline cache:** The last successfully fetched remote manifest is cached at `src/requirements/models/model-manifest.cached.json`. This file is git-ignored.
- **Custom paths:** If you configure a non-null `modelPath` in your `Global-Batch.json` settings for a model, `ModelManager` skips that model entirely — you are responsible for keeping it current.
- **Triggering a manual download:** Enable the relevant model in `Global-Batch.json` and run any pipeline step that uses it (e.g. `Detect-NsfwImages`). `Invoke-ModelPreflight` will start the download in the background.
- **Updating the manifest:** When a new model version is available, update the `sha256` and `downloadUrl` fields in `model-manifest.json` and commit. The next pipeline run will detect the hash mismatch and download the new version.

---

## Model registry

### nsfw_image_detection.onnx

**Model:** NudeNet detector v2 (ONNX, quantized)
**Source:** [notAI-tech/NudeNet on HuggingFace](https://huggingface.co/notAI-tech/NudeNet)
**License:** MIT
**Input:** 384×384 RGB image tensor
**Output classes:** `EXPOSED_*`, `COVERED_*` region labels with confidence scores
**Used by:** `src/steps/Detect-NsfwImages.ps1`
**Size:** ~85 MB

---

### art-classifier.onnx

**Model:** microsoft/resnet-50 fine-tuned on WikiArt + custom art/meme/photo/screenshot dataset
**Source:** [microsoft/resnet-50 on HuggingFace](https://huggingface.co/microsoft/resnet-50)
**License:** MIT
**Input:** 224×224 RGB image tensor, ImageNet normalized (mean=[0.485,0.456,0.406], std=[0.229,0.224,0.225])
**Output classes:** `art`, `meme`, `photo`, `screenshot`
**Style sub-classes:** `painting`, `drawing`, `digital-illustration`, `vector`, `pixel-art`, `sculpture`, `photo-of-art`, `art-photo`
**Used by:** `src/steps/Detect-ArtMedia.ps1`
**Model path:** `src/requirements/models/art-classifier.onnx` (override with `processing.artClassification.modelPath` in settings)
**Size:** ~100 MB

---

### outfit-classifier.onnx

**Model:** custom outfit-detection classifier for fashion and apparel content
**Source:** TBD
**License:** TBD
**Input:** 224×224 RGB image tensor
**Output classes:** `outfit`, `no-outfit`, `fashion-accessory`
**Used by:** `src/steps/Detect-OutfitMedia.ps1`
**Model path:** `src/requirements/models/outfit-classifier.onnx` (override with `processing.outfitDetection.modelPath` in settings)
**Size:** ~100 MB

---

### face-detection.onnx

**Model:** TBD — not yet wired to a pipeline step
**Source:** TBD
**License:** TBD
**Used by:** `src/helpers/system/FaceDetection.ps1` (schema-only, currently unwired)
**Size:** ~50 MB

---

### places365-resnet50.onnx

**Model:** ResNet-50 scene classifier trained on Places365
**Source:** TBD
**License:** TBD
**Input:** 224×224 RGB image tensor, ImageNet normalized
**Output classes:** scene labels grouped into high-level categories (e.g., indoor/outdoor)
**Used by:** `src/steps/Detect-ArtMedia.ps1` (scene-gate pre-classification)
**Model path:** `src/requirements/models/places365-resnet50.onnx`
**Size:** ~100 MB

---

### phi-3.5-mini-instruct-Q4_K_M.gguf

**Model:** Microsoft Phi-3.5 Mini Instruct, 4-bit GGUF quantization (Q4_K_M)
**Source:** [microsoft/Phi-3.5-mini-instruct-gguf on HuggingFace](https://huggingface.co/microsoft/Phi-3.5-mini-instruct-gguf)
**License:** MIT
**Runtime:** LLamaSharp (C# binding for llama.cpp)
**Used by:** `src/steps/Invoke-AiEnrichment.ps1`
**Size:** ~2.3 GB
**Note:** A `.sha256` sidecar file (`phi-3.5-mini-instruct-Q4_K_M.gguf.sha256`) is written alongside this model to cache its hash (avoids a ~10s re-hash on every pipeline start). Both files are git-ignored.

---

## Sidecar hash cache format

For the LLM model only, `ModelManager.ps1` writes a sidecar file:

```
<sha256-hex-lowercase> <LastWriteTime-ticks>
```

Single line, space-separated. If the model file's `LastWriteTime` ticks match the sidecar, the cached hash is returned without recomputing.

