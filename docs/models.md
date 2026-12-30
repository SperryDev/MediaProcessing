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
| Art | `art-classifier.onnx` built locally from CLIP (see below) or the user's own, set by path, never downloaded |
| Scene | The user's own `places365-resnet50.onnx`, set by path. Labels ship from `CSAILVision/places365` (MIT) |
| Outfit | SegFormer-B2 clothes, non-commercial licence, personal use |

## Art classifier build

```powershell
tools/New-ArtModel.ps1 -OutputRoot <folder>
```

Turns `openai/clip-vit-base-patch32` (MIT, `github.com/openai/CLIP`) into `art-classifier.onnx`
(352 MB): zero-shot prompts baked into the graph, output 1 = art. Photos of paintings, sketches,
tattoos and sculptures count as art. Set `modelPaths.art` to the file. It is not hosted or committed.

Checked 2026-12-29: 9 of 9 art pictures tagged `art`; of 14 ordinary photos, 13 untagged and 1
`art:borderline`. The photo-of-artwork prompts were added after seeing the art pictures, so this is
not an independent measure.

## Local files (module)

| File | SHA-256 | Bytes |
|---|---|---|
| art-classifier.onnx | `dc6e6030b1df8f102a1883f0b91192085182e3b173d31a1ee247fbe5b1b3e192` | 100686 |
| art-classifier.onnx.data | `769ce22bb487eb6b7537f5756c667b93e6f9651c34623b6567948cfa55d4f23a` | 44957696 |
| nsfw_image_detection.onnx | `432763a6899ebc418c55f784b98f90565e5fc694c778d2ffcb0294b12f6a7404` | 88500985 |
| places365-resnet50.onnx | `682dc874719bec56d3c78080680d682e55458557f50ead0f62a2ccc33328b36b` | 97132069 |
