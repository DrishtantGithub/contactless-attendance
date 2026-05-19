import os

BASE_DIR = os.path.dirname(os.path.abspath(__file__))

UPLOAD_FOLDER = os.path.join(BASE_DIR, "uploads")
OUTPUT_FOLDER = os.path.join(BASE_DIR, "outputs")
DB_PATH = os.path.join(BASE_DIR, "attendance.db")

YOLO_MODEL_PATH = os.path.join(BASE_DIR, "models", "best_float32.tflite")
U2NET_MODEL_PATH = os.path.join(BASE_DIR, "models", "u2net_320x320_float32.tflite")
ZERO_DCE_MODEL_PATH = os.path.join(BASE_DIR, "models", "zero_dce_model.h5")
MINUTIAE_MODEL_PATH = os.path.join(BASE_DIR, "models", "best_f1.pth")
