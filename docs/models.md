# Models

Checked 2026-12-31 (licences re-checked; two unresolved, see below). `src/Analysis/src/models.json` is the list the program downloads from; its
hashes ship with the program. Only entries with a source, licence and hash are in it.

## In the manifest

| Model | Source | Licence | Note |
|---|---|---|---|
| Phi-3.5 mini Q4_K_M (text) | `bartowski/Phi-3.5-mini-instruct-GGUF` | MIT | Same bytes as the module's file |
| NudeNet 320n | `deepghs/nudenet_onnx` | Unresolved: model card says Apache-2.0; base YOLOv8 is AGPL-3.0 | Treat as AGPL-3.0 until cleared |
| SegFormer-B2 clothes | `mattmdjaga/segformer_b2_clothes` | Unresolved: GitHub says MIT; HF tag `other`; NVIDIA SegFormer terms may apply | Treat as non-commercial until cleared |
| YuNet face detection | `opencv/face_detection_yunet` | MIT | Replaces InsightFace `buffalo_sc` (research use only) |

## Runtime choices

- ONNX Runtime: the DirectML package. It runs on any DirectX 12 GPU and the CPU, with no CUDA DLLs.
- LLM: LLamaSharp with the CPU and Vulkan backends, text only. No vision model.

## Decided by the user (2026-12-28)

| Model | Decision |
|---|---|
| NSFW | NudeNet 320n (AGPL-3.0), 18 region labels. Recorded from the GitHub release `v3.4-weights`; downloaded from the `deepghs/nudenet_onnx` mirror, whose bytes have the same hash (GitHub asks anonymous clients to sign in) |
| Art | Built from CLIP and embedded (see below), or the user's own by path |
| Scene | Built from Places365 and embedded, or the user's own by path. Labels ship from `CSAILVision/places365` (MIT) |
| Outfit | SegFormer-B2 clothes, non-commercial licence, personal use |

## Downloaded detection models (NSFW, outfit, face)

Nothing is embedded in the assembly. `MediaProcessing.Cli install` downloads these from `models.json` into the model
folder (`%LOCALAPPDATA%\MediaProcessing\models`) and checks each SHA-256. A model not yet downloaded is also fetched
on first use. A path under `modelPaths`, or a different `modelFolder`, overrides it.

## Downloaded models (art and scene)

No model is built any more. `MediaProcessing.Cli install` downloads every model in `models.json` and checks each
SHA-256. Python is no longer needed.

| Model | Source | Licence | Size |
|---|---|---|---|
| Art | Xenova ONNX export of `openai/clip-vit-base-patch32` (revision `6b7c5237`), zero-shot prompts in `art-prompts.json` | MIT (`github.com/openai/CLIP`) | 352 MB |
| Scene | `places365_resnet18.onnx` from `TurdiyevIslombek/koz-models` (release `models-v1`): ResNet-18 trained on Places365, converted to ONNX; input 0-255 with normalisation and softmax inside | CC BY (credit the [Places project](http://places2.csail.mit.edu) and the conversion repo, MIT) | 45 MB |

The scene model is ResNet-18, not the ResNet-50 we built before. On 23 sample pictures it agreed with the ResNet-50 on
the top scene group for 19 (83%) and on the art gate for 22 (96%); top-1 labels agreed for 13. Labels can differ.

Checked 2026-12-29: 9 of 9 art pictures tagged `art`; of 14 ordinary photos, 13 untagged and 1
`art:borderline`. Photos of paintings, sketches, tattoos and sculptures count as art. Those prompts were added
after seeing the art pictures, so this is not an independent measure. Scene tags on the same 9 pictures were
plausible places (art studio, gallery, museum); its accuracy is unmeasured.

## Local files (module)

| File | SHA-256 | Bytes |
|---|---|---|
| art-encoder.onnx (downloaded) | `fd6e1402a588279d1723c7534d4bcba5bc0b14b47dfab0e46f8c47b8270d7d40` | 351685709 |
| nsfw_image_detection.onnx | `432763a6899ebc418c55f784b98f90565e5fc694c778d2ffcb0294b12f6a7404` | 88500985 |
| places365-resnet18.onnx (downloaded) | `f3ff46af262967b00a3f8cd69f415b722ea8e4c7cbfbdf8bdec67defcd40f124` | 45446901 |
