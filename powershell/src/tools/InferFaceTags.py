#!/usr/bin/env python3
import argparse
import json
import os
import sys
from typing import Any, Dict, List, Optional


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description='Detect faces and output MWG region metadata.')
    parser.add_argument('--input-file', type=str, help='Path to JSON array of file paths.')
    parser.add_argument('--json-paths', type=str, help='JSON array of file paths.')
    parser.add_argument('--model-path', type=str, default=None,
                        help='Ignored for InsightFace compatibility.')
    parser.add_argument('--provider', type=str, choices=['auto', 'cpu', 'gpu'], default='auto')
    parser.add_argument('--confidence-threshold', type=float, default=0.5)
    return parser.parse_args()


def load_paths(args: argparse.Namespace) -> List[str]:
    data = None
    if args.input_file:
        with open(args.input_file, 'r', encoding='utf-8') as fh:
            data = fh.read().strip()
    elif args.json_paths:
        data = args.json_paths.strip()
    else:
        data = sys.stdin.read().strip()

    if not data:
        return []

    try:
        paths = json.loads(data)
    except json.JSONDecodeError:
        paths = [line.strip() for line in data.splitlines() if line.strip()]

    if not isinstance(paths, list):
        raise ValueError('Input must be a JSON array of paths or newline-delimited paths.')

    return [str(p) for p in paths]


def get_providers(provider: str) -> Optional[List[str]]:
    if provider == 'gpu':
        return ['CUDAExecutionProvider', 'CPUExecutionProvider']
    if provider == 'cpu':
        return ['CPUExecutionProvider']
    return None


def safe_get(obj: Any, key: str, default: Any = None) -> Any:
    if isinstance(obj, dict):
        return obj.get(key, default)
    return getattr(obj, key, default)


def clamp(value: float, minimum: float = 0.0, maximum: float = 1.0) -> float:
    return max(minimum, min(maximum, value))


def detect_faces(path: str, app: Any, threshold: float) -> Dict[str, Any]:
    if not os.path.isfile(path):
        return {'status': 'error', 'faceCount': 0, 'regions': [], 'error': 'file not found'}

    try:
        from PIL import Image
        import numpy as np
    except ImportError as exc:
        return {'status': 'error', 'faceCount': 0, 'regions': [], 'error': str(exc)}

    try:
        with Image.open(path) as img:
            img = img.convert('RGB')
            width, height = img.size
            img_np = np.asarray(img)

        faces = app.get(img_np)
        if faces is None:
            faces = []

        regions: List[Dict[str, float]] = []
        for face in faces:
            score = safe_get(face, 'det_score', 0.0)
            if score is None:
                continue
            try:
                score = float(score)
            except (TypeError, ValueError):
                continue
            if score < threshold:
                continue

            bbox = safe_get(face, 'bbox', None)
            if bbox is None or len(bbox) != 4:
                continue

            x1, y1, x2, y2 = [float(v) for v in bbox]
            cx = (x1 + x2) / 2.0 / width
            cy = (y1 + y2) / 2.0 / height
            w = (x2 - x1) / width
            h = (y2 - y1) / height

            regions.append({
                'x': round(clamp(cx), 6),
                'y': round(clamp(cy), 6),
                'w': round(clamp(w), 6),
                'h': round(clamp(h), 6),
            })

        return {'status': 'ok', 'faceCount': len(regions), 'regions': regions}
    except (OSError, ValueError, TypeError) as exc:
        return {'status': 'error', 'faceCount': 0, 'regions': [], 'error': str(exc)}


def main() -> None:
    args = parse_args()

    try:
        from insightface.app import FaceAnalysis
    except ImportError as exc:
        print(json.dumps([{'status': 'error', 'faceCount': 0, 'regions': [], 'error': str(exc)}]))
        sys.exit(1)

    providers = get_providers(args.provider)
    app_kwargs: Dict[str, Any] = {'name': 'buffalo_sc'}
    if providers is not None:
        app_kwargs['providers'] = providers

    app = FaceAnalysis(**app_kwargs)
    app.prepare(ctx_id=0 if args.provider == 'gpu' else -1, det_size=(640, 640))

    try:
        paths = load_paths(args)
    except (ValueError, json.JSONDecodeError, OSError) as exc:
        print(json.dumps([{'status': 'error', 'faceCount': 0, 'regions': [], 'error': f'Failed to load input: {exc}'}]))
        sys.exit(1)

    results: List[Dict[str, Any]] = []
    for path in paths:
        entry = detect_faces(path, app, args.confidence_threshold)
        entry['path'] = path
        ordered_entry: Dict[str, Any] = {'path': entry.pop('path')}
        ordered_entry.update(entry)
        results.append(ordered_entry)

    json.dump(results, sys.stdout)


if __name__ == '__main__':
    main()
