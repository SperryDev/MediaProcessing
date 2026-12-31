"""Builds places365-resnet50.onnx from the Places365 ResNet-50 weights (CSAILVision, CC BY).

Input: [1,3,224,224] RGB, ImageNet-normalised (what ImageAnalyzer sends).
Output: [1,365] logits in the order of places365.txt.
"""
import hashlib
import os
import pickle
import sys
import types
import urllib.request

import torch
from torch import nn

URL = 'http://places2.csail.mit.edu/models_places365/resnet50_places365.pth.tar'
SHA256 = '46529c86902bd0cfb0ea562a30b2850c28d2620d96282b3db9c318e1d774f6c5'


class Bottleneck(nn.Module):
    def __init__(self, inputs, width, stride):
        super().__init__()
        out = width * 4
        self.conv1 = nn.Conv2d(inputs, width, 1, bias=False)
        self.bn1 = nn.BatchNorm2d(width)
        self.conv2 = nn.Conv2d(width, width, 3, stride, 1, bias=False)
        self.bn2 = nn.BatchNorm2d(width)
        self.conv3 = nn.Conv2d(width, out, 1, bias=False)
        self.bn3 = nn.BatchNorm2d(out)
        self.downsample = None
        if stride != 1 or inputs != out:
            self.downsample = nn.Sequential(nn.Conv2d(inputs, out, 1, stride, bias=False), nn.BatchNorm2d(out))

    def forward(self, x):
        keep = x if self.downsample is None else self.downsample(x)
        x = torch.relu(self.bn1(self.conv1(x)))
        x = torch.relu(self.bn2(self.conv2(x)))
        return torch.relu(self.bn3(self.conv3(x)) + keep)


class ResNet50(nn.Module):
    """Layer names match the published weights."""

    def __init__(self, classes):
        super().__init__()
        self.conv1 = nn.Conv2d(3, 64, 7, 2, 3, bias=False)
        self.bn1 = nn.BatchNorm2d(64)
        self.maxpool = nn.MaxPool2d(3, 2, 1)
        inputs = 64
        for index, (width, blocks) in enumerate(((64, 3), (128, 4), (256, 6), (512, 3)), 1):
            layer = []
            for block in range(blocks):
                layer.append(Bottleneck(inputs, width, 2 if block == 0 and index > 1 else 1))
                inputs = width * 4
            setattr(self, f'layer{index}', nn.Sequential(*layer))
        self.fc = nn.Linear(inputs, classes)

    def forward(self, x):
        x = self.maxpool(torch.relu(self.bn1(self.conv1(x))))
        x = self.layer4(self.layer3(self.layer2(self.layer1(x))))
        return self.fc(x.mean((2, 3)))


def weights(cache):
    os.makedirs(cache, exist_ok=True)
    path = os.path.join(cache, os.path.basename(URL))
    if not os.path.exists(path):
        urllib.request.urlretrieve(URL, path + '.part')
        os.replace(path + '.part', path)
    with open(path, 'rb') as file:
        if hashlib.file_digest(file, 'sha256').hexdigest() != SHA256:
            raise SystemExit(f'{path} does not match its hash; delete it and run again.')
    return path


# The weights are an old-style pickle, which can run code. Only what a table of tensors needs is allowed.
ALLOWED = {('collections', 'OrderedDict'), ('torch', 'FloatStorage'), ('torch', 'LongStorage'),
           ('torch._utils', '_rebuild_tensor'), ('torch._utils', '_rebuild_tensor_v2'),
           ('torch._utils', '_rebuild_parameter')}


class TensorsOnly(pickle.Unpickler):
    def find_class(self, module, name):
        if (module, name) not in ALLOWED:
            raise pickle.UnpicklingError(f'{module}.{name} is not allowed in model weights')
        return super().find_class(module, name)


SAFE = types.SimpleNamespace(__name__='pickle', Unpickler=TensorsOnly,
                             load=lambda file, **options: TensorsOnly(file, **options).load())


def main(output, cache):
    os.makedirs(output, exist_ok=True)
    saved = torch.load(weights(cache), map_location='cpu', weights_only=False, pickle_module=SAFE,
                       encoding='latin1')
    model = ResNet50(365)
    state = {name.removeprefix('module.'): value for name, value in saved['state_dict'].items()}
    missing, unexpected = model.load_state_dict(state, strict=False)
    # The weights predate the batch counter.
    if unexpected or any(not name.endswith('num_batches_tracked') for name in missing):
        raise SystemExit(f'Unexpected weights: missing {missing}, unexpected {unexpected}')
    path = os.path.join(output, 'places365-resnet50.onnx')
    torch.onnx.export(model.eval(), torch.zeros(1, 3, 224, 224), path,
                      input_names=['pixel_values'], output_names=['logits'], dynamo=False)
    print(path)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
