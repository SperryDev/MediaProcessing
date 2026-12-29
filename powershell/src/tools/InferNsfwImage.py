import argparse
import json
import os
import sys
from typing import List, Dict, Any

try:
    from PIL import Image
except ImportError:
    raise SystemExit('InferNsfwImage.py requires Pillow. Install via pip install Pillow')

try:
    import numpy as np
except ImportError:
    raise SystemExit('InferNsfwImage.py requires numpy. Install via pip install numpy')

try:
    from nudenet import NudeDetector
except ImportError:
    raise SystemExit('InferNsfwImage.py requires nudenet. Install via pip install nudenet')


EXPLICIT_LABELS = {'EXPOSED_GENITALIA_F', 'EXPOSED_GENITALIA_M', 'EXPOSED_ANUS'}
TOPLESS_LABELS = {'EXPOSED_BREAST_F'}
NUDE_BEACH_CONTEXT = {'FEET_EXPOSED', 'FACE_F', 'FACE_M'}
SUGGESTIVE_LABELS = {'COVERED_BREAST_F', 'BELLY_EXPOSED', 'EXPOSED_BUTTOCKS'}
COVERED_GENITALIA_LABELS = {'COVERED_GENITALIA_F', 'COVERED_GENITALIA_M'}
IGNORED_LABELS = {'EXPOSED_ARMPITS', 'COVERED_BELLY', 'COVERED_FEET', 'COVERED_BUTTOCKS'}
DEFAULT_THRESHOLDS = {
    'explicit': 0.5,
    'topless': 0.5,
    'nude_beach': 0.5,
    'suggestive': 0.5,
}


def parse_args():
    parser = argparse.ArgumentParser(description='Classify images with NudeNet.')
    parser.add_argument('--input-file', type=str, help='Path to JSON array of file paths.')
    parser.add_argument('--json-paths', type=str, help='JSON array of file paths.')
    parser.add_argument('--model-path', type=str, default=None,
                        help='Ignored for NudeNet. Kept for compatibility.')
    parser.add_argument('--provider', type=str, choices=['auto', 'cpu', 'gpu'], default='auto')
    parser.add_argument('--confidence-threshold', type=float, default=0.5)
    parser.add_argument('--scene-type-thresholds', type=str, default=None,
                        help='JSON object mapping scene types to score thresholds.')
    parser.add_argument('--label-thresholds', type=str, default=None,
                        help='JSON object of per-label threshold overrides.')
    parser.add_argument('--exposed-breast-male', type=str, choices=['ignore', 'suggestive', 'topless'], default='ignore')
    parser.add_argument('--covered-genitalia', type=str, choices=['ignore', 'suggestive'], default='ignore')
    return parser.parse_args()


def load_paths(args):
    if args.input_file:
        with open(args.input_file, 'r', encoding='utf-8') as fh:
            data = fh.read().strip()
    elif not sys.stdin.isatty():
        data = sys.stdin.read().strip()
    elif args.json_paths:
        data = args.json_paths.strip()
    else:
        raise ValueError('No input file or JSON paths provided.')

    if not data:
        return []

    try:
        paths = json.loads(data)
    except json.JSONDecodeError:
        paths = [line.strip() for line in data.splitlines() if line.strip()]
    if not isinstance(paths, list):
        raise ValueError('Input must be a JSON array of paths or newline-delimited paths.')
    return [str(p) for p in paths]


def load_image(path: str, size=(384, 384)) -> np.ndarray:
    with Image.open(path) as img:
        img = img.convert('RGB')
        img = img.resize(size, Image.BILINEAR)
        arr = np.asarray(img).astype(np.float32) / 255.0
        arr = np.transpose(arr, (2, 0, 1))
        return arr[np.newaxis, ...]


def parse_scene_type_thresholds(raw: str):
    if not raw:
        return DEFAULT_THRESHOLDS.copy()
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError:
        return DEFAULT_THRESHOLDS.copy()
    thresholds = DEFAULT_THRESHOLDS.copy()
    for key in thresholds:
        if key in parsed:
            try:
                thresholds[key] = float(parsed[key])
            except (TypeError, ValueError):
                thresholds[key] = DEFAULT_THRESHOLDS[key]
    return thresholds


def parse_label_thresholds(raw: str):
    if not raw:
        return {}
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError:
        return {}
    thresholds = {}
    for key, value in parsed.items():
        try:
            thresholds[str(key)] = float(value)
        except (TypeError, ValueError):
            pass  # Skip invalid entries
    return thresholds


def classify_scene(detections: List[Dict[str, Any]], scene_thresholds: Dict[str, float], label_thresholds: Dict[str, float], exposed_breast_male: str, covered_genitalia: str) -> (str, List[str], Dict[str, float]):
    scored_labels = []
    for detection in detections:
        label = detection.get('class')
        score = detection.get('score', 0.0)
        if not isinstance(label, str):
            continue
        try:
            score = float(score)
        except (TypeError, ValueError):
            continue
        # Apply per-label threshold override if present, otherwise use scene threshold
        effective_threshold = label_thresholds.get(label, scene_thresholds.get('suggestive', 0.5))
        if score >= effective_threshold:
            scored_labels.append((label, score))

    # Build detections dict for all fired labels (including ignored ones)
    detections_dict = {label: score for label, score in scored_labels}

    explicit = [label for label, score in scored_labels if label in EXPLICIT_LABELS]
    if explicit:
        return 'explicit', sorted(set(explicit)), detections_dict

    topless = [label for label, score in scored_labels if label in TOPLESS_LABELS]
    if topless:
        has_belly = any(label == 'BELLY_EXPOSED' for label, score in scored_labels)
        has_context = any(label in NUDE_BEACH_CONTEXT for label, score in scored_labels)
        if has_belly and has_context:
            matched = sorted({label for label, score in scored_labels if (label in TOPLESS_LABELS or label == 'BELLY_EXPOSED' or label in NUDE_BEACH_CONTEXT)})
            return 'nude_beach', matched, detections_dict
        return 'topless', sorted(set(topless)), detections_dict

    suggestive = [label for label, score in scored_labels if label in SUGGESTIVE_LABELS]

    # Handle configurable labels
    if exposed_breast_male != 'ignore':
        exposed_breast_m = [label for label, score in scored_labels if label == 'EXPOSED_BREAST_M']
        if exposed_breast_m:
            if exposed_breast_male == 'topless':
                return 'topless', sorted(set(exposed_breast_m)), detections_dict
            elif exposed_breast_male == 'suggestive':
                suggestive.extend(exposed_breast_m)

    if covered_genitalia != 'ignore':
        covered_genitalia_labels = [label for label, score in scored_labels if label in COVERED_GENITALIA_LABELS]
        if covered_genitalia_labels:
            suggestive.extend(covered_genitalia_labels)

    if suggestive:
        return 'suggestive', sorted(set(suggestive)), detections_dict

    return 'safe', [], detections_dict


def main():
    args = parse_args()
    paths = load_paths(args)
    if len(paths) == 0:
        print('[]')
        return

    scene_thresholds = parse_scene_type_thresholds(args.scene_type_thresholds)
    label_thresholds = parse_label_thresholds(args.label_thresholds)
    detector_kwargs = {}
    if args.provider == 'gpu':
        detector_kwargs['providers'] = ['CUDAExecutionProvider', 'CPUExecutionProvider']
    elif args.provider == 'cpu':
        detector_kwargs['providers'] = ['CPUExecutionProvider']

    detector = NudeDetector(**detector_kwargs)
    results = []

    for input_path in paths:
        record = {
            'path': input_path,
            'status': 'error',
            'score': 0.0,
            'labels': [],
            'sceneType': 'safe',
            'detections': {}
        }
        try:
            if not os.path.isfile(input_path):
                raise FileNotFoundError(input_path)
            detections = detector.detect(input_path)
            if not isinstance(detections, list):
                raise ValueError('Unexpected NudeNet detection output')
            scene_type, labels, detections_dict = classify_scene(detections, scene_thresholds, label_thresholds, args.exposed_breast_male, args.covered_genitalia)
            score = max((float(item.get('score', 0.0)) for item in detections if isinstance(item, dict)), default=0.0)
            if scene_type == 'safe':
                record['status'] = 'negative'
                record['score'] = 0.0
            else:
                record['status'] = 'positive'
                record['score'] = score
            record['labels'] = labels
            record['sceneType'] = scene_type
            record['detections'] = detections_dict
        except Exception:
            record['status'] = 'error'
            record['score'] = 0.0
            record['labels'] = []
            record['sceneType'] = 'safe'
            record['detections'] = {}
        results.append(record)

    json.dump(results, sys.stdout)


if __name__ == '__main__':
    main()
