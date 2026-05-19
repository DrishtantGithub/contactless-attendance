# Contactless Fingerprint Authentication System

An AI/ML-driven contactless fingerprint capture and authentication system. The system enables touchless fingerprint-based authentication using a standard smartphone or webcam — no physical fingerprint scanner required.

---

## Overview

This system replaces contact-based fingerprint scanners with a phone camera pipeline backed by a multi-stage AI stack:

- **Capture** a finger photograph
- **Detect & crop** the fingerprint region automatically using YOLO
- **Segment & enhance** the image to isolate and sharpen ridge patterns
- **Extract minutiae** (ridge endings and bifurcations) as a biometric template
- **Match** against stored templates using graph-based fingerprint matching
- **Log results** with timestamp and confidence score

---

## Repository Structure

```
├── app.py                  # Flask API server — all endpoints and matching logic
├── biometric_engine.py     # Core pipeline: model definitions + processing functions
├── matching.py             # Threshold-based matcher (lightweight reference)
├── database.py             # SQLite schema and connection helpers
├── config.py               # Model paths and folder configuration
├── transition_knuckles.py  # MediaPipe-based real-time hand and liveness detection
│
├── models/
│   ├── best-new.pt                    # YOLO v8 — finger detection
│   ├── best_f1.pth                    # MinutiaeNet — minutiae extraction
│   ├── u2net_320x320_float32.tflite   # U²-Net — finger segmentation
│   ├── zero_dce_model.h5              # Zero-DCE — low-light enhancement
│   └── bright_spot_detection.pt       # Glare / bright spot detection
│
├── uploads/                # Runtime: uploaded fingerprint images
└── outputs/                # Runtime: processed output images
    ├── cropped/
    ├── preprocessed/
    └── results/
```

---

## Pipeline Architecture

### Full Contactless Pipeline

```
Raw Photo (phone camera)
        │
        ▼
┌───────────────────────────────────────┐
│  Stage 1 — Finger Detection           │
│  Model: YOLO v8 (best-new.pt)         │
│                                       │
│  • Detects finger bounding box        │
│  • Crops to fingerprint region only   │
│  • Confidence threshold: 0.1          │
└──────────────────┬────────────────────┘
                   │
                   ▼
┌───────────────────────────────────────┐
│  Stage 2 — Segmentation               │
│  Model: U²-Net TFLite (320×320)       │
│                                       │
│  • Generates binary foreground mask   │
│  • Isolates finger from background    │
│    and skin-coloured surroundings     │
│  • Applies convex hull cleanup        │
│  • Creates white-background           │
│    foreground image for enhancement   │
└──────────────────┬────────────────────┘
                   │
                   ▼
┌───────────────────────────────────────┐
│  Stage 3 — Enhancement                │
│                                       │
│  Luminescence check (mean pixel val)  │
│                                       │
│  Dark image (luminance < 150):        │
│    Zero-DCE (zero_dce_model.h5)       │
│    Curve-based iterative enhancement  │
│    over 8 light-curve iterations      │
│                                       │
│  Bright image (luminance ≥ 150):      │
│    Adaptive Histogram Equalization    │
│                                       │
│  Then:                                │
│  • Adaptive mean thresholding         │
│  • Central ROI masking (distance      │
│    transform, 150px offset)           │
│  • Bottom crop to remove wrist area   │
└──────────────────┬────────────────────┘
                   │
                   ▼
┌───────────────────────────────────────┐
│  Stage 4 — Feature Extraction         │
│  Model: MinutiaeNet (best_f1.pth)     │
│                                       │
│  Input: grayscale 256×256             │
│                                       │
│  Architecture:                        │
│  • 7×7 initial conv                   │
│  • 2× ResBlock + stride-2 downsample  │
│  • Hourglass module (depth=3)         │
│    with SE attention blocks and       │
│    pixel-shuffle upsampling           │
│  • 3 parallel output heads:           │
│    - location_map  (sigmoid, 1ch)     │
│    - cos_map + sin_map (tanh, 2ch)    │
│    - type_map      (sigmoid, 1ch)     │
│                                       │
│  Post-processing:                     │
│  • NMS on location heatmap (window=5) │
│  • Confidence threshold: 0.3          │
│  • Scale coords back to image size    │
│                                       │
│  Output: [{x, y, direction,           │
│            type, confidence}, ...]    │
│  type ∈ {RIG, BIF}                    │
└──────────────────┬────────────────────┘
                   │
                   ▼
┌───────────────────────────────────────┐
│  Stage 5 — Template Matching          │
│  Graph-based relaxation labeling      │
│                                       │
│  1. Count ratio gate (< 0.45 → 0.0)  │
│  2. Normalize: center + scale to 200  │
│  3. Build K-NN graph (K=6) per        │
│     template; edges encoded as        │
│     (distance_bin, angle_bin,         │
│      orientation_diff)                │
│  4. Find compatible node pairs        │
│     (same type, direction ≤ 1 bin,    │
│      position ≤ 25px)                 │
│  5. Relaxation labeling (10 iters)    │
│  6. Greedy one-to-one match extraction│
│  7. Score = 2M / (|T1| + |T2|)       │
│           × count_ratio  ∈ [0, 1]    │
│                                       │
│  Decision threshold: score ≥ 0.25    │
└───────────────────────────────────────┘
```
---

## Models

| Model | File | Framework | Purpose |
|---|---|---|---|
| YOLO v8 | `best-new.pt` | PyTorch / Ultralytics | Finger detection and crop |
| U²-Net | `u2net_320x320_float32.tflite` | TensorFlow Lite | Finger segmentation mask |
| Zero-DCE | `zero_dce_model.h5` | Keras / TensorFlow | Low-light image enhancement |
| MinutiaeNet | `best_f1.pth` | PyTorch | Minutiae extraction |
| Bright Spot Detector | `bright_spot_detection.pt` | PyTorch | Glare and overexposure detection |

---

## API Endpoints

Server runs on `http://0.0.0.0:5001`.

### Pipeline

| Method | Endpoint | Description |
|---|---|---|
| `POST` | `/process` | Full pipeline — detection, preprocessing, minutiae extraction |
| `POST` | `/detect` | Detection and crop only |
| `POST` | `/preprocess` | Preprocessing only (expects cropped image) |
| `POST` | `/minutiae` | Minutiae extraction only (expects preprocessed image) |

### Authentication

| Method | Endpoint | Description |
|---|---|---|
| `POST` | `/register` | Enrol a subject — image + name + roll + batch |
| `POST` | `/mark_attendance` | 1:1 matching by UID and batch |
| `POST` | `/test_match` | 1:N matching — ranked scores across all enrolled subjects in batch |

### Utility

| Method | Endpoint | Description |
|---|---|---|
| `GET` | `/health` | Server and model load status |
| `GET` | `/match` | Last debug data |
| `GET` | `/download/<folder>/<filename>` | Download a processed output file |

### Example Requests

```bash
# Enrol
curl -X POST http://localhost:5001/register \
  -F "image=@finger.jpg" \
  -F "name=John Doe" \
  -F "roll=2021001" \
  -F "batch=CS2021"

# 1:1 match
curl -X POST http://localhost:5001/mark_attendance \
  -F "image=@finger.jpg" \
  -F "uid=2021001" \
  -F "batch=CS2021"

# 1:N identification
curl -X POST http://localhost:5001/test_match \
  -F "image=@finger.jpg" \
  -F "batch=CS2021"
```

### Example Response

```json
{
  "success": true,
  "matched": true,
  "confidence": 0.41,
  "threshold": 0.25,
  "name": "John Doe",
  "roll": "2021001",
  "batch": "CS2021",
  "input_minutiae_count": 38,
  "stored_minutiae_count": 42
}
```

---

## Database Schema

```sql
CREATE TABLE students (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    name          TEXT,
    roll          TEXT,
    batch         TEXT,
    template_json TEXT,
    created_at    TEXT
);

CREATE UNIQUE INDEX idx_unique_roll_batch ON students(roll, batch);

CREATE TABLE attendance (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    student_id INTEGER REFERENCES students(id),
    batch      TEXT,
    timestamp  TEXT,
    confidence REAL
);
```

