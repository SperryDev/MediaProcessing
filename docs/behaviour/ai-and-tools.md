# AI models, tools and behaviour rules (PowerShell baseline)

Tags: [keep] carry over as-is; [change] redesign candidate; [bug] defect in current code.
Paths are repo-relative. Line numbers refer to the files as they stand in this worktree.

## Models

- [change] Art classifier is an ONNX file at `src/requirements/models/art-classifier.onnx`, default path resolved in `src/helpers/system/ArtClassificationModel.ps1:39`; a configured `ai.models.artClassification.modelPath` overrides it (`ArtClassificationModel.ps1:27-36`). C#: the art model is the CLIP ViT-B/32 image encoder (Xenova ONNX, MIT), downloaded at install from `models.json` and SHA-256 checked. Its 512-d embedding is scored in `ArtPrompts.cs` against committed prompt embeddings (`art-prompts.json`, from `tools/build-art-prompts.py`). Nothing is built at install for art.
- [bug] Art model manifest entry points at the Microsoft ResNet-50 ImageNet export (1000 classes), not an art/not-art classifier (`src/requirements/models/model-manifest.json`, `artClassifier.downloadUrl`). `Invoke-OnnxInference` scores any output that is not 1- or 2-wide as 0.0 (`src/helpers/system/OnnxInference.ps1:413`), so such a model yields score 0 for every image.
- [change] Scene classifier is Places365 ResNet-50 at `src/requirements/models/places365-resnet50.onnx` (`src/helpers/system/SceneClassificationModel.ps1:17`). C#: model delivery and runtime changed.
- [bug] `Classify-SceneMedia` does not read `sceneClassifier.enabled`; it runs whenever the model file is present (`src/steps/Classify-SceneMedia.ps1:47`). Defaults say disabled (`src/helpers/system/GlobalSettings.ps1:371`).
- [change] Outfit classifier is SegFormer-B2 clothes export at `src/requirements/models/outfit-classifier.onnx` (`src/helpers/system/OutfitClassificationModel.ps1:39`); 18 output classes, 512x512 input (`src/steps/Detect-OutfitMedia.ps1:301`). C#: model delivery and runtime changed.
- [bug] When `Test-OutfitPlaceholderModel` returns true, the outfit score comes from filename substrings (`ootd|mirror_selfie|fitting_room` = 0.92, `not_outfit` = 0.12, else 0.35) (`src/steps/Detect-OutfitMedia.ps1:266-282`, `468-483`). This path is reachable in production.
- [bug] NSFW: Python path uses the pip `nudenet` default model; `--model-path` is accepted and ignored (`src/tools/InferNsfwImage.py:41-42`, `188`). The manifest's NSFW URL (`model-manifest.json`, `nsfw`) is a different file the Python path never loads.
- [bug] Face detection uses InsightFace `buffalo_sc` via Python (`src/tools/InferFaceTags.py:126`); `--model-path` is ignored (`InferFaceTags.py:13-14`). No ONNX face model is loaded. The manifest entry `faceDetection` has empty `sha256` and a `TODO` download URL (`model-manifest.json`).
- [bug] LLM is always the bundled Phi-3.5 GGUF path, ignoring any configured path (`src/helpers/system/LocalLlmWrapper.ps1:7-17`). The completion function returns fixed placeholder text when reflection-based inference fails (`LocalLlmWrapper.ps1:136-147`).
- [change] Model manifest is fetched from a hard-coded GitHub raw URL with a 10 s timeout, cache and repo fallback (`src/helpers/system/ModelManager.ps1:8`, `82`). C#: model delivery and runtime changed.
- [keep] Downloads are verified against manifest SHA-256 before the temp file is moved into place (`ModelManager.ps1:367-377`).
- [change] Trust root is the same remote as the models: the manifest hashes come from the network at runtime (`ModelManager.ps1:8`).
- [keep] Wait timeouts per model: nsfw/art/scene/outfit/face 300 s, onnxRuntime 600 s, llm 1800 s (`ModelManager.ps1:27-35`).
- [change] Memory reserve per model from manifest `memoryBytes`: nsfw 512 MB, art 512 MB, scene 100 MB, face 256 MB, outfit 512 MB, llm 4 GB (`model-manifest.json`; defaults `ModelManager.ps1:562`). C#: model delivery and runtime changed.
- [change] ONNX Runtime package tiers (cpu, gpu, directml) with per-DLL SHA-256 are declared in `model-manifest.json` (`onnxPackages`); GPU tier includes CUDA and TensorRT providers. C#: model delivery and runtime changed.

## Preprocessing

- [keep] Generic ONNX path: decode, RGB order, scale to [0,1] by /255, no mean/std normalisation, stretch to model H x W, dynamic axis falls back to 224 (`src/helpers/system/OnnxInference.ps1:238-240`, `351-353`, `503-505`).
- [bug] ImageNet-trained art model and Places365 expect mean/std normalisation; none is applied (`OnnxInference.ps1:503-505`; `SceneClassificationModel.ps1:586-588`, `805-807`). C#: scene uses ImageNet mean/std; art uses CLIP mean/std (the CLIP image encoder); outfit uses plain /255 (rule a30).
- [change] Stretch to square input without aspect preservation or crop (`SceneClassificationModel.ps1:569-570`, `787-788`; `OnnxInference.ps1` bitmap draw).
- [change] Parallel inference is capped by `ThrottleLimit`; batch size forced to 1 per run call (`OnnxInference.ps1:244`, `258-261`). C#: model delivery and runtime changed.
- [keep] Outfit preprocessing: 512x512 bitmap, /255 scale, same channel order (`Detect-OutfitMedia.ps1:301-335`).
- [keep] Outfit heuristic inputs: aspect ratio and entropy from ImageMagick (`Detect-OutfitMedia.ps1:155-156`, `259`).
- [change] `load_image` in the NSFW script (384 px resize) is never called; NudeNet resizes internally (`src/tools/InferNsfwImage.py:77-83`).
- [change] Blur: ImageMagick grayscale, Laplacian convolve, variance read from `fx:u.variance`; retry with `standard_deviation^2*255*255` on non-zero exit (`src/steps/Detect-BlurImages.ps1:115-127`). C#: model delivery and runtime changed.
- [change] NSFW on video uses the first frame only (`src/steps/Detect-NsfwImages.ps1:162`).
- [keep] Face: RGB conversion, InsightFace detection size 640x640 (`src/tools/InferFaceTags.py:131`).

## Thresholds

- [keep] Art: confidence 0.6 passed to inference (`src/steps/Detect-ArtMedia.ps1:60`); settings default 0.6 (`GlobalSettings.ps1:416`).
- [bug] Art borderline: code fallback is 0.65 (`Detect-ArtMedia.ps1:3`, `61`); settings default is 0.45 (`GlobalSettings.ps1:370`, `417`, `471`). Score >= borderline is accepted directly; below goes to LLM (`Detect-ArtMedia.ps1:192-203`).
- [bug] Art unavailable branch is unreachable: model check throws first (`Detect-ArtMedia.ps1:93-95`) before the borderline fallback (`137-144`).
- [change] Art overlay original found by near-duplicate Hamming distance <= 8 (`Detect-ArtMedia.ps1:399`). C#: dropped.
- [keep] Art scene gate: records whose scene group is not indoor-cultural, indoor-domestic or general are marked not-art without inference (`Detect-ArtMedia.ps1:117`, `129-134`).
- [change] Scene: no confidence gate; top-1 group is assigned regardless of score, which then drives the art gate (`SceneClassificationModel.ps1:507`, `518-520`).
- [keep] Outfit threshold 0.45 (`Detect-OutfitMedia.ps1:1`, `195`); base score = min(1, clothing fraction x 4) (`Detect-OutfitMedia.ps1:459`).
- [keep] Outfit boosts: portrait +0.05, entropy < 5.5 +0.05, face y < 0.40 +0.05, mirror/selfie filename +0.08, fashion filename token +0.08, fitting-room software +0.08; capped at 1.0 (`Detect-OutfitMedia.ps1:155-156`, `171-174`, `178-179`, `189-194`).
- [bug] Outfit filename boosts can push a non-outfit image over threshold on filename alone (`Detect-OutfitMedia.ps1:178-179`).
- [change] Outfit gate: NSFW flagged/positive or art status = art skips inference (`Detect-OutfitMedia.ps1:86-106`). Outfit runs without a face region or face model; the C# port keeps it on (decided 2026-12-30).
- [change] Blur: variance >= 60 usable; 15 <= variance < 60 borderline sent to LLM; < 15 unrecoverable (`Detect-BlurImages.ps1:6-7`, `141-153`). C#: model delivery and runtime changed.
- [bug] Borderline LLM result without an explicit `intentional-blur` flag is treated as unrecoverable; placeholder LLM output never contains that flag, so every borderline image is rejected (`Detect-BlurImages.ps1:185-199`, `LocalLlmWrapper.ps1:215`).
- [keep] NSFW default confidence 0.5 (`src/helpers/system/ContentModeration.ps1:19`; `GlobalSettings.ps1:359`).
- [keep] NSFW scene-type thresholds in settings: explicit 0.5, topless 0.5, nude_beach 0.5, suggestive 0.65 (`ContentModeration.ps1:21-24`).
- [change] Python script defaults all scene thresholds to 0.5 (`InferNsfwImage.py:29-34`), differing from settings.
- [bug] Label thresholds fall back to the suggestive threshold for every label, including explicit and topless (`InferNsfwImage.py:131`).
- [bug] NSFW score is the max over all detections, including ignored and below-threshold labels (`InferNsfwImage.py:207`).
- [keep] Scene-type precedence: explicit > topless (nude_beach when belly and context present) > suggestive > safe (`InferNsfwImage.py:138-170`).
- [change] `--confidence-threshold` is parsed but unused in the NSFW script (`InferNsfwImage.py:44`).
- [change] Generic ONNX positive if score >= threshold (`OnnxInference.ps1:427`, `577`).
- [keep] Face region threshold 0.5 (`InferFaceTags.py:16`; `src/helpers/system/FaceDetection.ps1:37`).

## Labels

- [bug] Art style from filename tokens: `meme` in name gives meme status plus overlay label; `painting` gives `art:painting`; `social[_-]?overlay` and `ai[_-]?generated` add labels (`Detect-ArtMedia.ps1:290-302`). Matches substrings such as "memento".
- [change] Art status map: art*, positive -> art; meme -> meme; negative, screenshot, other -> not-art (`Detect-ArtMedia.ps1:330-336`). C#: dropped.
- [change] Art flags: has-social-overlay, possibly-ai-generated, original-found (`Detect-ArtMedia.ps1:343-350`, `405-407`). C#: dropped.
- [keep] Scene labels: top-3 Places365 names, leading `/x/` removed, `_` and `/` replaced by `-` (`SceneClassificationModel.ps1:511-516`).
- [keep] Scene groups: indoor-cultural, indoor-domestic, indoor-work, outdoor-nature, outdoor-urban, food-object, vehicle; unmapped -> general (`SceneClassificationModel.ps1:48-116`, `520`).
- [keep] NSFW label sets: explicit (EXPOSED_GENITALIA_F/M, EXPOSED_ANUS), topless (EXPOSED_BREAST_F), nude_beach context (FEET_EXPOSED, FACE_F/M), suggestive (COVERED_BREAST_F, BELLY_EXPOSED, EXPOSED_BUTTOCKS), covered genitalia, ignored (`InferNsfwImage.py:23-28`).
- [keep] NSFW keywords: NSFW, NSFW:Explicit/Topless/NudeBeach/Suggestive, NSFW:Male/Female from detection counts (`Detect-NsfwImages.ps1:233-280`).
- [change] Dead branch: both arms return 'safe' (`Detect-NsfwImages.ps1:218`).
- [change] Outfit flags: full-body (legs class present and clothing > 5%, or face in upper 40%), dressed-up (belt/scarf), mirror-selfie, fashion-context, fitting-room (`Detect-OutfitMedia.ps1:462-463`, `173`, `178-179`, `191`). C#: dropped.
- [keep] Blur keywords: pipeline:quality:unrecoverable-blur; skip-list pipeline:quality:filter-effects and pipeline:quality:intentional-blur (`Detect-BlurImages.ps1:75`, `213`).
- [bug] Invoke-AiEnrichment requests no `scan-detect` task, so its response branch is dead (`src/steps/Invoke-AiEnrichment.ps1:85-163`, `220-229`).

## Fields written

- [change] Keywords via `Set-PendingMeta -AppendKeywords`: pipeline:ai-tagged, pipeline:quality:<flag>, pipeline:place:<cat>, pipeline:ai-nsfw + NSFW, pipeline:ai-captioned, pipeline:ai-scanned-print, pipeline:quality:meme + meme, pipeline:ai-corrupt, pipeline:ai-ocr (`src/steps/Invoke-AiEnrichment.ps1:185-269`). C#: dropped.
- [keep] Caption fields IPTC:Caption-Abstract and XMP:Description, written by AI captioning (`Invoke-AiEnrichment.ps1:212-215`) and art classification (`Detect-ArtMedia.ps1:442-447`).
- [keep] Caption requested only when neither IPTC:Caption-Abstract nor XMP:Description exists (`Invoke-AiEnrichment.ps1:152`).
- [change] Record properties from enrichment: aiNsfw, aiScannedPrint, aiScanEraEstimate, aiSceneCategory, aiQualityAssessed, aiSemanticCorrupt, aiSemanticCorruptReason, aiOcrText (`Invoke-AiEnrichment.ps1:201-271`). C#: the library store replaces the batch JSON.
- [change] Record properties from NSFW: nsfwLabels, nsfwSceneType, nsfwStatus, nsfwScore, nsfwDetections, nsfwKeywordsAdded (`Detect-NsfwImages.ps1:227-231`, `284-292`). C#: the library store replaces the batch JSON.
- [change] Record properties from scene: sceneGroup, sceneLabels (`Classify-SceneMedia.ps1:113-114`). C#: the library store replaces the batch JSON.
- [change] Record properties from art: artStatus, artStyle, artFlags, artConfidence, artClassifiedBy, artOverlayOriginalFile (`Detect-ArtMedia.ps1:130-407`). C#: the library store replaces the batch JSON.
- [change] Art pending meta: art:style:<style>, art:has-social-overlay, art:possibly-ai-generated, art:overlay-original-found, art:borderline; caption "Classified as <style> (confidence: x.xx)."; meme keyword `meme`; borderline keyword `art:borderline` (`Detect-ArtMedia.ps1:425-453`). C#: dropped.
- [change] Record properties from outfit: outfitStatus, outfitConfidence, outfitFlags, outfitClassifiedBy (`Detect-OutfitMedia.ps1:197-200`). C#: the library store replaces the batch JSON.
- [change] Record properties from blur: blurVariance, blurStatus, blurLlmConfirmed, blurMoved (`Detect-BlurImages.ps1:137-159`). C#: the library store replaces the batch JSON.
- [keep] Unrecoverable blur images are moved to `<dir>/Rejects/` and `resolvedPath` is updated; report `blur-rejects-<yyyyMMdd-HHmmss>.md` (`Detect-BlurImages.ps1:232-293`).
- [change] Defender threat record on matched file: `scanThreat` {threatName, action} (`src/steps/Invoke-DefenderScan.ps1:36-40`); batch `virusScanResults` entries (`Invoke-DefenderScan.ps1:95-108`). C#: a failure delivers or keeps the source and records an error.
- [bug] `scanThreat.detectedAt` is set to the action value, not a timestamp (`Invoke-DefenderScan.ps1:38`).
- [keep] Face regions as `XMP-mwg-rs:Regions` with normalised centre x,y and width/height, clamped to [0,1] (`src/helpers/system/FaceDetection.ps1:115-117`; `src/tools/InferFaceTags.py:99-109`).

## Encoder arguments

- [change] Vendor preference: NVIDIA h264_nvenc, hevc_nvenc, h264_qsv, hevc_qsv, libx264; AMD h264_amf, hevc_amf, libx264; Intel qsv then libx264 (`src/helpers/system/GpuDetection.ps1:164-169`). C#: the AMD list drops `qsv`, which is not an ffmpeg encoder name; a GPU with no list falls back to libx264.
- [change] Ada (compute capability >= 8.9) prepends av1_nvenc; Turing >= 7.0, Pascal > 0 are labels only (`GpuDetection.ps1:178-186`). C#: av1_nvenc is tried only on NVIDIA Ada or newer, and never on an unknown GPU.
- [keep] av1_nvenc: `-c:v av1_nvenc -preset p7 -cq 28 -b:v 0` (`GpuDetection.ps1:77`).
- [keep] h264_nvenc / hevc_nvenc: `-preset p7 -cq 19 -b:v 0` (`GpuDetection.ps1:78-79`).
- [keep] h264_amf: `-quality quality -rc cqp -qp_i 18 -qp_p 20`; hevc_amf: `-qp_i 20 -qp_p 22` (`GpuDetection.ps1:80-81`).
- [bug] h264_qsv / hevc_qsv: `-preset p1 -b:v 4M`; `p1` is an NVENC preset name, and `-b:v` forces bitrate instead of quality (`GpuDetection.ps1:82-83`).
- [keep] Default libx264: `-preset slow -crf 18` (`GpuDetection.ps1:84`, `198`).
- [change] libx264 with >= 8 logical cores: `-preset medium -crf 18 -threads <cores>` (`GpuDetection.ps1:204-207`). C#: model delivery and runtime changed.
- [change] Fallback strategy 2 replaces `-c copy` with `-c:v libx264 -preset superfast -crf 23` (`src/helpers/system/FfmpegWrapper.ps1:127`).
- [change] Fallback strategy 4 uses `-fflags +genpts -c:v libx264 -preset superfast -crf 24 -c:a aac -an` (`FfmpegWrapper.ps1:180`).

## Settings and defaults

- [change] `ai.onnxRuntime.executionProvider` default `cpu` (`src/helpers/system/GlobalSettings.ps1:344`), while model providers default to `auto` (`ContentModeration.ps1:18`, `GlobalSettings.ps1:358`).
- [keep] `ai.models.nsfwDetector`: enabled true, confidence 0.5, provider auto (`GlobalSettings.ps1:355-359`; `ContentModeration.ps1:16-19`).
- [keep] `ai.models.artClassification`: enabled true, confidence 0.6, borderline 0.45 (`GlobalSettings.ps1:370`).
- [bug] See Thresholds: code fallback borderline 0.65 contradicts the 0.45 settings default (`Detect-ArtMedia.ps1:3`).
- [change] `ai.models.sceneClassifier`: enabled false, confidence 0.5 (`GlobalSettings.ps1:371`). C#: the module never applied this setting.
- [keep] `ai.models.outfitClassification`: enabled false, confidence 0.45 (`GlobalSettings.ps1:372`).
- [keep] `ai.models.faceDetection`: enabled false (`GlobalSettings.ps1:373`).
- [change] `ai.models.scanDetection.confidenceThreshold` default is the string `medium`, not numeric (`GlobalSettings.ps1:374`).
- [keep] AI enrichment settings (outside listed scope, from grep): enabled true, nsfwEnabled false (`src/helpers/core/AiEnrichment.ps1:11`, `14`, `28`).
- [change] Legacy logging aliases (`fileEnabled` <-> `logFileEnabled`, `errorEnabled` <-> `errorJsonEnabled`) are mapped in both directions (`GlobalSettings.ps1:1246-1263`, `1500-1503`). Backward-compat code; confirm before keeping.
- [change] Manifest fetch timeout 10 s; download and model wait timeouts as in Models. C#: the model list is embedded, so nothing is fetched.
- [change] Frame temp reserve 50 MB for NSFW video frames (`Detect-NsfwImages.ps1:142`). C#: model delivery and runtime changed.
- [change] Python tool defaults: `--provider auto`, `--confidence-threshold 0.5` (unused) (`InferNsfwImage.py:43-44`).

## Error handling

- [change] Enrichment: non-ok responses count as errors; NSFW failure logs a warning and increments errors, batch still written (`Invoke-AiEnrichment.ps1:176-177`, `323-327`, `330`). C#: a failure delivers or keeps the source and records an error.
- [bug] NSFW counter is inverted: increments only when `nsfwEnabled` is false (`Invoke-AiEnrichment.ps1:205-207`).
- [keep] LLM unavailable returns zero-count result with warning (`Invoke-AiEnrichment.ps1:45-49`).
- [change] Scene: unresolved path, missing inference result, or inference error are tagged `general` with empty labels and counted as errors (`Classify-SceneMedia.ps1:79-86`, `115-118`, `126-131`). C#: a failure delivers or keeps the source and records an error.
- [change] Blur scoring failure sets blurStatus `error` and continues (`Detect-BlurImages.ps1:155-162`). C#: a failure delivers or keeps the source and records an error.
- [bug] Blur overwrites an existing file of the same name in `Rejects/` without warning (`Detect-BlurImages.ps1:239-241`).
- [keep] Blur move failure logs warning and skips that file (`Detect-BlurImages.ps1:251-254`).
- [bug] Art LLM fallback defaults to not-art when the response carries no classification (`Detect-ArtMedia.ps1:378`).
- [bug] Art: ONNX result matched by index when path lookup misses (`Detect-ArtMedia.ps1:180`); overlay-search or LLM paths can change Borderline counter without matching status (`Detect-ArtMedia.ps1:382-385`).
- [change] Art: batch ONNX failure marks every candidate skipped and logs warning (`Detect-ArtMedia.ps1:206-214`). C#: a failure delivers or keeps the source and records an error.
- [bug] ONNX batch exception is swallowed without logging; batch marked error (`OnnxInference.ps1:564-566`).
- [change] Outfit: per-file exception sets outfitStatus error and continues (`Detect-OutfitMedia.ps1:204-209`). C#: a failure delivers or keeps the source and records an error.
- [bug] LLM placeholder returns status ok, so downstream treats placeholder text as real results (`src/helpers/system/LocalLlmWrapper.ps1:194`, `213-245`).
- [change] LLM unavailable returns status error per request (`LocalLlmWrapper.ps1:167-181`). C#: a failure delivers or keeps the source and records an error.
- [bug] Python NSFW failure falls back to generic ONNX inference, which returns no sceneType or labels; positives then get only the bare NSFW keyword (`src/helpers/system/ContentModeration.ps1:251-256`).
- [change] Moderation throws if Python and ONNX both fail (`ContentModeration.ps1:262-266`). C#: a failure delivers or keeps the source and records an error.
- [change] NSFW step throws when enabled and model absent (`Detect-NsfwImages.ps1:87-89`). C#: a failure delivers or keeps the source and records an error.
- [bug] Stdin takes precedence over `--json-paths` in NSFW script; a non-tty stdin without input returns empty result (`InferNsfwImage.py:58-63`).
- [bug] Face detection swallows every failure and returns an empty array (`FaceDetection.ps1:71-83`).
- [bug] Face availability returns true whenever Python is on PATH, even without insightface (`FaceDetection.ps1:20-21`); `requirements.txt` omits insightface.
- [bug] One image path is passed as a JSON scalar, not an array, so the Python helper rejects it (`FaceDetection.ps1:58-59`; `InferFaceTags.py:38-39`).
- [bug] Join separator is the literal two characters backtick-n (`FaceDetection.ps1:73`, `77`).
- [bug] `Invoke-AiEnrichment` pipes Keys to ConvertTo-Json; a single candidate serialises as a scalar, not an array (`Invoke-AiEnrichment.ps1:301`).
- [bug] FFmpeg re-encode trigger: `-or` and `-and` have equal precedence, so error-text detection only fires when `-c copy` is also present (`FfmpegWrapper.ps1:116-117`).
- [bug] FFmpeg no-audio strategy keeps the value of `-c:a`/`-b:a`/`-ac` as a stray argument (`FfmpegWrapper.ps1:153-163`).
- [change] FFmpeg not on PATH returns ExitCode 1 with message (`FfmpegWrapper.ps1:49-50`); failure reason mapped to human text (`FfmpegWrapper.ps1:211-237`). C#: a failure delivers or keeps the source and records an error.
- [bug] Defender: MpCmdRun start failure is fail-open, returning Clean true so files enter the pipeline (`src/helpers/system/SecurityScan.ps1:163-170`).
- [bug] Defender: non-zero MpCmdRun exit with no detections in the query is reported clean (`SecurityScan.ps1:229`).
- [change] Defender: no timeout on `Start-Process -Wait` (`SecurityScan.ps1:153-154`).
- [change] Defender: file-count mismatch aborts the chunk before any file enters the pipeline (`src/steps/Invoke-DefenderScan.ps1:67-69`). C#: a failure delivers or keeps the source and records an error.
- [bug] Error reports: flush exceptions are swallowed silently (`src/helpers/system/ErrorReports.ps1:114-118`).
- [bug] Error report file name has minute resolution; two runs in the same minute with the same label overwrite each other (`ErrorReports.ps1:30-31`).
- [keep] Error reports and model downloads write to a temp file and move it into place (`ErrorReports.ps1:65-67`, `108-112`; `ModelManager.ps1:366-377`).
- [keep] Model download: SHA mismatch removes temp file and reports error (`ModelManager.ps1:367-371`).
- [change] Python NSFW script: per-file exception sets status error and continues (`InferNsfwImage.py:217-222`). C#: a failure delivers or keeps the source and records an error.
- [change] Face script: insightface import failure exits 1 with error record; app setup errors are not caught (`InferFaceTags.py:120-131`).
- [bug] `src/requirements/requirements.txt` lists numpy, Pillow, nudenet, onnxruntime but not insightface, which `InferFaceTags.py` needs.
