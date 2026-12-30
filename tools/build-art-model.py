"""Builds art-classifier.onnx from CLIP.

Input: [1,3,224,224] RGB, ImageNet-normalised (what ImageAnalyzer sends).
Output: [1,2] logits, index 0 = not art, index 1 = art. Photos of artwork count as art.
"""
import os
import sys

import torch
from transformers import CLIPModel, CLIPTokenizer

NAME = 'openai/clip-vit-base-patch32'
REVISION = '3d74acf9a28c67741b2f4f2ea7635f0aaf6f0268'
NOT_ART = ['a photograph', 'a photo of a person', 'a photo of a place',
           'a snapshot taken with a camera', 'a screenshot']
ART = ['a painting', 'a drawing', 'a pencil sketch', 'a digital illustration', 'a cartoon',
       'a photo of a painting', 'a photo of a drawing in a sketchbook', 'a photo of a tattoo',
       'a photo of a sculpture']


def channels(values):
    return torch.tensor(values).view(1, 3, 1, 1)


class Art(torch.nn.Module):
    def __init__(self, clip, tokenizer):
        super().__init__()
        self.vision = clip.vision_model
        self.projection = clip.visual_projection
        with torch.no_grad():
            self.register_buffer('not_art', self.embed(clip, tokenizer, NOT_ART))
            self.register_buffer('art', self.embed(clip, tokenizer, ART))
            self.register_buffer('scale', clip.logit_scale.exp())
        self.register_buffer('in_mean', channels([0.485, 0.456, 0.406]))
        self.register_buffer('in_std', channels([0.229, 0.224, 0.225]))
        self.register_buffer('clip_mean', channels([0.48145466, 0.4578275, 0.40821073]))
        self.register_buffer('clip_std', channels([0.26862954, 0.26130258, 0.27577711]))

    @staticmethod
    def embed(clip, tokenizer, prompts):
        tokens = tokenizer(prompts, padding=True, return_tensors='pt')
        features = clip.text_projection(clip.text_model(**tokens).pooler_output)
        return features / features.norm(dim=-1, keepdim=True)

    def forward(self, pixels):
        pixels = (pixels * self.in_std + self.in_mean - self.clip_mean) / self.clip_std
        image = self.projection(self.vision(pixel_values=pixels).pooler_output)
        image = image / image.norm(dim=-1, keepdim=True)
        scores = [torch.logsumexp(self.scale * image @ group.T, -1) for group in (self.not_art, self.art)]
        return torch.stack(scores, -1)


def main(output, cache):
    os.makedirs(output, exist_ok=True)
    clip = CLIPModel.from_pretrained(NAME, revision=REVISION, cache_dir=cache).eval()
    tokenizer = CLIPTokenizer.from_pretrained(NAME, revision=REVISION, cache_dir=cache)
    path = os.path.join(output, 'art-classifier.onnx')
    torch.onnx.export(Art(clip, tokenizer).eval(), torch.zeros(1, 3, 224, 224), path,
                      input_names=['pixel_values'], output_names=['logits'], dynamo=False)
    print(path)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
