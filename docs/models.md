# Models

Checked 2026-12-28. `src/Analysis/src/models.json` is the list the program downloads from; its
hashes ship with the program. Only entries with a source, licence and hash are in it.

## In the manifest

| Model | Source | Licence | Note |
|---|---|---|---|
| Phi-3.5 mini Q4_K_M (text) | `bartowski/Phi-3.5-mini-instruct-GGUF` | MIT | Same bytes as the module's file |
| NudeNet 320n | `deepghs/nudenet_onnx` | AGPL-3.0 | See below |
| SegFormer-B2 clothes | `mattmdjaga/segformer_b2_clothes` | NVIDIA, non-commercial | See below |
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

## Embedded detection models (NSFW, outfit, face)

The build downloads these from `models.json` and checks each SHA-256 (`tools/Get-DetectionModels.ps1`), then
embeds them in the Analysis assembly. On first use a model is copied to the model folder as `<name>-bundled.onnx`,
because ONNX Runtime loads from a file. A path under `modelPaths`, or a different `modelFolder`, overrides the
embedded model. The download remains as the fallback for a build without the embedded copy.

## Built models (art and scene)

```powershell
dotnet build MediaProcessing.slnx
```

A build makes any model missing from `artifacts/models`, with `tools/New-ArtModel.ps1` and
`tools/New-SceneModel.ps1` (Python 3.13, about 1.5 GB of downloads), and the Analysis assembly embeds what it
finds there. `-p:BuildModels=false` skips the building, for a machine without Python. The program writes an
embedded model to the model folder to load it; a path in `modelPaths` wins. Nothing built is committed.

| Model | Built from | Licence | Size |
|---|---|---|---|
| Art | `openai/clip-vit-base-patch32`, zero-shot prompts in the graph, output 1 = art | MIT (`github.com/openai/CLIP`) | 352 MB |
| Scene | Places365 ResNet-50, `places2.csail.mit.edu` | CC BY: credit the [Places project](http://places2.csail.mit.edu) | 97 MB |

With these the package is about 450 MB, over the 250 MB limit of nuget.org.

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
