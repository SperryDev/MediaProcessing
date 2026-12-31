"""Writes the art prompt embeddings that the app scores image embeddings against.

Run once when the prompts change. Needs Python with torch and transformers, and the CLIP weights
(downloaded on first run). Output: src/Analysis/src/art-prompts.json, read by ArtPrompts.cs.
The prompts and the revision are the ones the retired art builder used, so scores match the old model.
Usage: build-art-prompts.py <output-json> <hf-cache-folder>
"""
import json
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


def embed(clip, tokenizer, prompts):
    tokens = tokenizer(prompts, padding=True, return_tensors='pt')
    with torch.no_grad():
        features = clip.text_projection(clip.text_model(**tokens).pooler_output)
    features = features / features.norm(dim=-1, keepdim=True)
    return [[round(float(v), 8) for v in row] for row in features]


def main(output, cache):
    clip = CLIPModel.from_pretrained(NAME, revision=REVISION, cache_dir=cache).eval()
    tokenizer = CLIPTokenizer.from_pretrained(NAME, revision=REVISION, cache_dir=cache)
    data = {
        'model': NAME,
        'revision': REVISION,
        'scale': round(float(clip.logit_scale.exp()), 6),
        'notArt': embed(clip, tokenizer, NOT_ART),
        'art': embed(clip, tokenizer, ART),
    }
    with open(output, 'w', encoding='utf-8', newline='\n') as file:
        json.dump(data, file, indent=1)
        file.write('\n')
    print(output)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
