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

## Built models (scene)

```powershell
MediaProcessing.Cli install
```

The install builds the scene model when it is missing from the model folder, with `models-tools\New-SceneModel.ps1`
(Python 3.13, about 1.5 GB of downloads). Until it has run, scene is not asked for; a path in `modelPaths` wins.
Nothing built is committed.

The art model is not built. It is the CLIP ViT-B/32 image encoder, downloaded from `models.json` and SHA-256 checked,
and the art prompts are committed as `art-prompts.json`.

| Model | Source | Licence | Size |
|---|---|---|---|
| Art (downloaded) | Xenova ONNX export of `openai/clip-vit-base-patch32` (revision `6b7c5237`) | MIT (`github.com/openai/CLIP`) | 352 MB |
| Scene (built) | Places365 ResNet-50, `places2.csail.mit.edu` | CC BY: credit the [Places project](http://places2.csail.mit.edu) | 97 MB |

Checked 2026-12-29: 9 of 9 art pictures tagged `art`; of 14 ordinary photos, 13 untagged and 1
`art:borderline`. Photos of paintings, sketches, tattoos and sculptures count as art. Those prompts were added
after seeing the art pictures, so this is not an independent measure. Scene tags on the same 9 pictures were
plausible places (art studio, gallery, museum); its accuracy is unmeasured.

## Local files (module)

| File | SHA-256 | Bytes |
|---|---|---|
| art-classifier.onnx | `dc6e6030b1df8f102a1883f0b91192085182e3b173d31a1ee247fbe5b1b3e192` | 100686 |
| art-classifier.onnx.data | `769ce22bb487eb6b7537f5756c667b93e6f9651c34623b6567948cfa55d4f23a` | 44957696 |
| nsfw_image_detection.onnx | `432763a6899ebc418c55f784b98f90565e5fc694c778d2ffcb0294b12f6a7404` | 88500985 |
| places365-resnet50.onnx | `682dc874719bec56d3c78080680d682e55458557f50ead0f62a2ccc33328b36b` | 97132069 |
