from flask import Flask, request, jsonify, send_file
from flask_cors import CORS
import cv2
import numpy as np
import os
import tensorflow as tf
import keras
from keras import layers
from scipy.ndimage import distance_transform_edt
from ultralytics import YOLO
import torch
import torch.nn as nn
import torch.nn.functional as F
from scipy.ndimage import maximum_filter
import warnings
import base64
from io import BytesIO
from PIL import Image
import traceback
import json
from datetime import datetime
import sqlite3
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

warnings.filterwarnings('ignore')

app = Flask(__name__)
CORS(app)

# Configuration
UPLOAD_FOLDER = 'uploads'
OUTPUT_FOLDER = 'outputs'
CROPPED_FOLDER = os.path.join(OUTPUT_FOLDER, 'cropped')
PREPROCESSED_FOLDER = os.path.join(OUTPUT_FOLDER, 'preprocessed')
RESULTS_FOLDER = os.path.join(OUTPUT_FOLDER, 'results')

for folder in [UPLOAD_FOLDER, OUTPUT_FOLDER, CROPPED_FOLDER, PREPROCESSED_FOLDER, RESULTS_FOLDER]:
    os.makedirs(folder, exist_ok=True)

# ==================== DATABASE ====================

DATABASE = "attendance.db"

def get_connection():
    conn = sqlite3.connect(DATABASE)
    conn.execute("PRAGMA foreign_keys = ON")
    return conn

def init_db():
    conn = get_connection()
    cursor = conn.cursor()

    cursor.execute("""
        CREATE TABLE IF NOT EXISTS students (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT,
            roll TEXT,
            batch TEXT,
            template_json TEXT,
            created_at TEXT
        )
    """)
    cursor.execute("""
        CREATE UNIQUE INDEX IF NOT EXISTS idx_unique_roll_batch 
        ON students(roll, batch)
    """)

    cursor.execute("""
        CREATE TABLE IF NOT EXISTS attendance (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            student_id INTEGER,
            batch TEXT,
            timestamp TEXT,
            confidence REAL,
            FOREIGN KEY(student_id) REFERENCES students(id)
        )
    """)

    conn.commit()
    conn.close()


# Model paths
YOLO_MODEL_PATH = 'best-new.pt'
U2NET_MODEL_PATH = 'u2net_320x320_float32.tflite'
ZERO_DCE_MODEL_PATH = 'zero_dce_model.h5'
MINUTIAE_MODEL_PATH = 'best_f1.pth'

# Device configuration
device = torch.device('cuda' if torch.cuda.is_available() else 'cpu')
print(f"Using device: {device}")
LAST_DEBUG_DATA = None
# ==================== Model Architectures ====================

# Zero-DCE Model
def build_dce_net():
    input_img = keras.Input(shape=[None, None, 3])
    conv1 = layers.Conv2D(32, (3, 3), strides=(1, 1), activation="relu", padding="same")(input_img)
    conv2 = layers.Conv2D(32, (3, 3), strides=(1, 1), activation="relu", padding="same")(conv1)
    conv3 = layers.Conv2D(32, (3, 3), strides=(1, 1), activation="relu", padding="same")(conv2)
    conv4 = layers.Conv2D(32, (3, 3), strides=(1, 1), activation="relu", padding="same")(conv3)
    int_con1 = layers.Concatenate(axis=-1)([conv4, conv3])
    conv5 = layers.Conv2D(32, (3, 3), strides=(1, 1), activation="relu", padding="same")(int_con1)
    int_con2 = layers.Concatenate(axis=-1)([conv5, conv2])
    conv6 = layers.Conv2D(32, (3, 3), strides=(1, 1), activation="relu", padding="same")(int_con2)
    int_con3 = layers.Concatenate(axis=-1)([conv6, conv1])
    x_r = layers.Conv2D(24, (3, 3), strides=(1, 1), activation="tanh", padding="same")(int_con3)
    return keras.Model(inputs=input_img, outputs=x_r)

class ZeroDCE(keras.Model):
    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.dce_model = build_dce_net()
    
    def get_enhanced_image(self, data, output):
        r = [output[:, :, :, i*3:(i+1)*3] for i in range(8)]
        x = data
        for i in range(8):
            x = x + r[i] * (tf.square(x) - x)
        return x
    
    def call(self, data):
        return self.get_enhanced_image(data, self.dce_model(data))
    
    def load_weights(self, filepath, **kwargs):
        self.dce_model.load_weights(filepath, **kwargs)

# MinutiaeNet Model
class ResBlock(nn.Module):
    def __init__(self, in_ch, out_ch, stride=1):
        super().__init__()
        self.conv1 = nn.Conv2d(in_ch, out_ch, 3, stride, 1, bias=False)
        self.bn1 = nn.BatchNorm2d(out_ch)
        self.conv2 = nn.Conv2d(out_ch, out_ch, 3, 1, 1, bias=False)
        self.bn2 = nn.BatchNorm2d(out_ch)
        
        self.shortcut = nn.Sequential()
        if stride != 1 or in_ch != out_ch:
            self.shortcut = nn.Sequential(
                nn.Conv2d(in_ch, out_ch, 1, stride, bias=False),
                nn.BatchNorm2d(out_ch)
            )
        
        self.se = nn.Sequential(
            nn.AdaptiveAvgPool2d(1),
            nn.Conv2d(out_ch, out_ch // 4, 1),
            nn.ReLU(inplace=True),
            nn.Conv2d(out_ch // 4, out_ch, 1),
            nn.Sigmoid()
        )
    
    def forward(self, x):
        out = F.relu(self.bn1(self.conv1(x)))
        out = self.bn2(self.conv2(out))
        out = out * self.se(out)
        out += self.shortcut(x)
        return F.relu(out)

class HourglassModule(nn.Module):
    def __init__(self, channels, depth=3):
        super().__init__()
        self.depth = depth
        
        self.down_blocks = nn.ModuleList()
        self.down_sample = nn.ModuleList()
        
        for i in range(depth):
            in_ch = channels if i == 0 else channels * (2 ** (i-1))
            out_ch = channels * (2 ** i) if i > 0 else channels
            self.down_blocks.append(ResBlock(in_ch, out_ch))
            self.down_sample.append(nn.Conv2d(out_ch, out_ch, 2, stride=2))
        
        bottleneck_ch = channels * (2 ** (depth-1)) if depth > 1 else channels
        self.bottleneck = ResBlock(bottleneck_ch, bottleneck_ch)
        
        self.up_sample = nn.ModuleList()
        self.up_blocks = nn.ModuleList()
        self.skip_conv = nn.ModuleList()
        
        for i in range(depth):
            target_level = depth - 1 - i
            in_ch = channels * (2 ** (depth-1)) if i == 0 else channels * (2 ** (depth - i))
            out_ch = channels * (2 ** target_level) if target_level > 0 else channels
            
            self.up_sample.append(
                nn.Sequential(
                    nn.Conv2d(in_ch, out_ch * 4, 3, padding=1),
                    nn.PixelShuffle(2),
                    nn.BatchNorm2d(out_ch),
                    nn.ReLU(inplace=True)
                )
            )
            
            self.skip_conv.append(
                nn.Sequential(
                    nn.Conv2d(out_ch * 2, out_ch, 1, bias=False),
                    nn.BatchNorm2d(out_ch)
                )
            )
            
            self.up_blocks.append(ResBlock(out_ch, out_ch))
    
    def forward(self, x):
        skip_connections = []
        for i in range(self.depth):
            x = self.down_blocks[i](x)
            skip_connections.append(x)
            x = self.down_sample[i](x)
        
        x = self.bottleneck(x)
        
        for i in range(self.depth):
            x = self.up_sample[i](x)
            skip = skip_connections[-(i+1)]
            x = torch.cat([x, skip], dim=1)
            x = self.skip_conv[i](x)
            x = self.up_blocks[i](x)
        
        return x

class AttentionModule(nn.Module):
    def __init__(self, channels):
        super().__init__()
        self.conv1 = nn.Conv2d(channels, channels, 3, padding=1)
        self.bn1 = nn.BatchNorm2d(channels)
        self.conv2 = nn.Conv2d(channels, channels, 3, padding=1)
        self.bn2 = nn.BatchNorm2d(channels)
        self.conv_att = nn.Conv2d(channels, 1, 1)
    
    def forward(self, x):
        att = F.relu(self.bn1(self.conv1(x)))
        att = F.relu(self.bn2(self.conv2(att)))
        att = torch.sigmoid(self.conv_att(att))
        return x * att + x

class MinutiaeNet(nn.Module):
    def __init__(self, base_channels=64):
        super().__init__()
        
        self.initial_conv = nn.Sequential(
            nn.Conv2d(1, base_channels, 7, padding=3, bias=False),
            nn.BatchNorm2d(base_channels),
            nn.ReLU(inplace=True)
        )
        
        self.resblock1 = ResBlock(base_channels, base_channels)
        self.down1 = nn.Sequential(
            nn.Conv2d(base_channels, base_channels, 2, stride=2),
            nn.BatchNorm2d(base_channels),
            nn.ReLU(inplace=True)
        )
        
        self.resblock2 = ResBlock(base_channels, base_channels)
        self.down2 = nn.Sequential(
            nn.Conv2d(base_channels, base_channels, 2, stride=2),
            nn.BatchNorm2d(base_channels),
            nn.ReLU(inplace=True)
        )
        
        self.hourglass = HourglassModule(base_channels, depth=3)
        
        self.location_head = nn.Sequential(
            nn.Conv2d(base_channels, base_channels // 2, 3, padding=1),
            nn.BatchNorm2d(base_channels // 2),
            nn.ReLU(inplace=True),
            nn.Conv2d(base_channels // 2, 1, 1),
            nn.Sigmoid()
        )
        
        self.attention = AttentionModule(base_channels)
        self.direction_pre = nn.Sequential(
            nn.Conv2d(base_channels, base_channels // 2, 3, padding=1),
            nn.BatchNorm2d(base_channels // 2),
            nn.ReLU(inplace=True)
        )
        self.direction_head = nn.Sequential(
            nn.Conv2d(base_channels // 2, 2, 1),
            nn.Tanh()
        )
        
        self.type_head = nn.Sequential(
            nn.Conv2d(base_channels, base_channels // 2, 3, padding=1),
            nn.BatchNorm2d(base_channels // 2),
            nn.ReLU(inplace=True),
            nn.Conv2d(base_channels // 2, base_channels // 4, 3, padding=1),
            nn.BatchNorm2d(base_channels // 4),
            nn.ReLU(inplace=True),
            nn.Conv2d(base_channels // 4, 1, 1),
            nn.Sigmoid()
        )
    
    def forward(self, x):
        x = self.initial_conv(x)
        x = self.resblock1(x)
        x = self.down1(x)
        x = self.resblock2(x)
        features = self.down2(x)
        
        features = self.hourglass(features)
        
        location_map = self.location_head(features)
        
        dir_features = self.attention(features)
        dir_features = self.direction_pre(dir_features)
        direction_map = self.direction_head(dir_features)
        
        cos_map = direction_map[:, 0:1, :, :]
        sin_map = direction_map[:, 1:2, :, :]
        norm = torch.sqrt(cos_map**2 + sin_map**2 + 1e-8)
        cos_map = cos_map / norm
        sin_map = sin_map / norm
        
        type_map = self.type_head(features)
        
        return location_map, cos_map, sin_map, type_map

# ==================== Global Models ====================
global_models = {}

def load_models():
    """Load all models at startup"""
    print("Loading models...")
    
    try:
        # Load U²-Net
        if os.path.exists(U2NET_MODEL_PATH):
            interpreter = tf.lite.Interpreter(model_path=U2NET_MODEL_PATH)
            interpreter.allocate_tensors()
            global_models['u2net'] = interpreter
            global_models['u2net_input'] = interpreter.get_input_details()
            global_models['u2net_output'] = interpreter.get_output_details()
            print("✓ U²-Net loaded")
        else:
            print(f"✗ U²-Net model not found: {U2NET_MODEL_PATH}")
        
        # Load Zero-DCE (simplified to working strategy only)
        if os.path.exists(ZERO_DCE_MODEL_PATH):
            try:
                zero_dce = ZeroDCE()
                # Build the inner dce_model first with dummy input
                dummy_input = np.zeros((1, 256, 256, 3), dtype=np.float32)
                _ = zero_dce.dce_model(dummy_input)
                # Load weights with skip_mismatch
                zero_dce.dce_model.load_weights(
                    ZERO_DCE_MODEL_PATH, 
                    by_name=True, 
                    skip_mismatch=True
                )
                global_models['zero_dce'] = zero_dce
                print("✓ Zero-DCE loaded")
            except Exception as e:
                print(f"⚠ Zero-DCE loading failed (optional): {str(e)[:100]}")
                print(f"  Preprocessing will use histogram equalization instead")
        else:
            print(f"⚠ Zero-DCE model not found (optional): {ZERO_DCE_MODEL_PATH}")
        
        # Load MinutiaeNet
        if os.path.exists(MINUTIAE_MODEL_PATH):
            try:
                model = MinutiaeNet(base_channels=64).to(device)
                checkpoint = torch.load(MINUTIAE_MODEL_PATH, map_location=device, weights_only=False)
                
                if isinstance(checkpoint, dict):
                    if 'model_state_dict' in checkpoint:
                        model.load_state_dict(checkpoint['model_state_dict'])
                    elif 'state_dict' in checkpoint:
                        model.load_state_dict(checkpoint['state_dict'])
                    elif 'model' in checkpoint:
                        model.load_state_dict(checkpoint['model'])
                    else:
                        model.load_state_dict(checkpoint)
                else:
                    model.load_state_dict(checkpoint)
                
                model.eval()
                global_models['minutiae'] = model
                print("✓ MinutiaeNet loaded")
                
            except Exception as load_error:
                print(f"✗ Failed to load MinutiaeNet: {str(load_error)}")
                traceback.print_exc()
        else:
            print(f"✗ MinutiaeNet model not found: {MINUTIAE_MODEL_PATH}")
        
        print("Model loading complete!")
        print(f"Successfully loaded models: {list(global_models.keys())}")
        
    except Exception as e:
        print(f"Error in load_models: {str(e)}")
        traceback.print_exc()

# ==================== Processing Functions ====================
#Quality check
# def check_image_quality(image):
#     gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)

#     # Binary threshold (detect bright spots / glare)
#     _, binary = cv2.threshold(gray, 200, 255, cv2.THRESH_BINARY)

#     binary_variance = binary.var()

#     print("Quality variance:", binary_variance)

#     if 10500 < binary_variance < 15000:
#         return True
#     return False

def detect_and_crop_fingerprint(image_path, conf_threshold=0.1, img_size=800):
    """Detect and crop fingerprint using YOLO"""
    model = YOLO(YOLO_MODEL_PATH, task='detect')
    
    image = cv2.imread(image_path)
    if image is None:
        raise ValueError(f"Failed to load image: {image_path}")
    
    results = model(image, save=False, imgsz=img_size, conf=conf_threshold, verbose=False)
    
    if len(results) == 0 or len(results[0].boxes) == 0:
        raise ValueError("No fingerprint detected")
    
    boxes = results[0].boxes.xyxy.cpu().numpy()
    confidences = results[0].boxes.conf.cpu().numpy()
    
    if len(boxes) == 0:
        raise ValueError("No bounding boxes found")
    
    best_idx = np.argmax(confidences)
    bbox = boxes[best_idx]
    confidence = confidences[best_idx]
    
    x_min, y_min, x_max, y_max = map(int, bbox)
    cropped = image[y_min:y_max, x_min:x_max]
    
    return cropped, float(confidence)

def get_segmentation_mask(image, interpreter, input_details, output_details, size=320, thresh=0.3):
    """U²-Net segmentation"""
    if len(image.shape) == 2:
        img = cv2.cvtColor(image, cv2.COLOR_GRAY2RGB)
    else:
        img = cv2.cvtColor(image, cv2.COLOR_BGR2RGB)
    
    h, w = img.shape[:2]
    inp = cv2.resize(img, (size, size)).astype(np.float32) / 255.0
    inp = np.expand_dims(inp, axis=0)
    
    interpreter.set_tensor(input_details[0]['index'], inp)
    interpreter.invoke()
    pred = interpreter.get_tensor(output_details[0]['index'])[0, :, :, 0]
    
    prob_resized = cv2.resize(pred, (w, h))
    mask = (prob_resized > thresh).astype(np.uint8)
    
    # ✅ NEW: Clean up mask with morphology + convex hull BEFORE applying
    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    if contours:
        largest = max(contours, key=cv2.contourArea)
        hull = cv2.convexHull(largest)
        clean_mask = np.zeros_like(mask)
        cv2.drawContours(clean_mask, [hull], -1, 1, thickness=cv2.FILLED)
        mask = clean_mask
    
    mask_3d = mask[:, :, np.newaxis]
    masked_image = np.multiply(
        cv2.cvtColor(img, cv2.COLOR_RGB2BGR) if len(image.shape) == 3 else img, 
        mask_3d
    ).astype(np.uint8)
    
    return mask, masked_image

def create_adaptive_central_roi(mask, alpha=0.25):
    """
    Use convex hull of the mask instead of distance transform ROI.
    This avoids all the jagged-edge and donut artifacts.
    """
    # Step 1: Basic morphological cleaning
    kernel = np.ones((7, 7), np.uint8)
    clean_mask = cv2.morphologyEx(mask.astype(np.uint8), cv2.MORPH_CLOSE, kernel)
    clean_mask = cv2.morphologyEx(clean_mask, cv2.MORPH_OPEN, kernel)

    # Step 2: Find contours and take convex hull
    # This gives a clean, solid fingerprint shape regardless of segmentation quality
    contours, _ = cv2.findContours(clean_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    if not contours:
        return clean_mask
    
    # Take the largest contour
    largest = max(contours, key=cv2.contourArea)
    
    # ✅ Convex hull gives a clean solid shape
    hull = cv2.convexHull(largest)
    
    hull_mask = np.zeros_like(clean_mask)
    cv2.drawContours(hull_mask, [hull], -1, 1, thickness=cv2.FILLED)
    
    # Step 3: Erode slightly inward (this replaces the alpha distance threshold)
    # Use alpha to control how much to erode inward
    h, w = hull_mask.shape
    erode_pixels = int(min(h, w) * alpha * 0.5)  # gentle erosion
    if erode_pixels > 1:
        erode_kernel = np.ones((erode_pixels, erode_pixels), np.uint8)
        hull_mask = cv2.erode(hull_mask, erode_kernel, iterations=1)
    
    return hull_mask

    # Step 5: Slightly lower alpha to be less aggressive
    threshold_value = alpha * max_dist
    central_roi = (dist >= threshold_value).astype(np.uint8)

    return central_roi



def calculate_luminescence(image):
    """Calculate average brightness"""
    gray = cv2.cvtColor(image, cv2.COLOR_RGB2GRAY)
    return gray.mean()

def adaptive_hist_equalize(image):
    """Apply histogram equalization"""
    hist, _ = np.histogram(image.flatten(), 256, [0, 256])
    cdf = hist.cumsum()
    cdf_m = np.ma.masked_equal(cdf, 0)
    cdf_m = (cdf_m - cdf_m.min()) * 255 / (cdf_m.max() - cdf_m.min())
    cdf = np.ma.filled(cdf_m, 0).astype('uint8')
    return cdf[image]

def apply_adaptive_thresholding(image, block_size=15, const=1):
    """Apply adaptive thresholding"""
    if len(image.shape) == 3:
        image_gray = cv2.cvtColor(image.astype(np.uint8), cv2.COLOR_RGB2GRAY)
    else:
        image_gray = image.astype(np.uint8)
    
    return cv2.adaptiveThreshold(image_gray, 255, cv2.ADAPTIVE_THRESH_MEAN_C,
                                 cv2.THRESH_BINARY, block_size, const)

def preprocess_fingerprint(cropped_image, bottom_cut_fraction=0.0, lum_threshold=150):
    """Preprocess fingerprint"""
    interpreter = global_models['u2net']
    input_details = global_models['u2net_input']
    output_details = global_models['u2net_output']
    
    # Segmentation
    mask, masked_image = get_segmentation_mask(cropped_image, interpreter, 
                                           input_details, output_details,
                                           thresh=0.3) 
    
    # Convert to RGB
    if len(cropped_image.shape) == 2:
        im_rgb = cv2.cvtColor(cropped_image, cv2.COLOR_GRAY2RGB)
    else:
        im_rgb = cv2.cvtColor(cropped_image, cv2.COLOR_BGR2RGB)
    
    # Foreground extraction
    white_bg = np.ones_like(im_rgb) * 255
    mask_3d = mask[:, :, np.newaxis]
    foreground = np.where(mask_3d, im_rgb, white_bg).astype(np.uint8)
    
    # Enhancement
    luminescence = calculate_luminescence(foreground)
    
    if luminescence < lum_threshold and 'zero_dce' in global_models:
        zero_dce = global_models['zero_dce']
        img_norm = foreground.astype("float32") / 255.0
        img_batch = np.expand_dims(img_norm, axis=0)
        enhanced = zero_dce(img_batch)
        enhanced = tf.cast(enhanced[0] * 255, dtype=tf.uint8).numpy()
    else:
        gray = cv2.cvtColor(foreground, cv2.COLOR_RGB2GRAY)
        enhanced = adaptive_hist_equalize(gray)
        enhanced = cv2.cvtColor(enhanced, cv2.COLOR_GRAY2RGB)
    
    # Thresholding
    thresholded = apply_adaptive_thresholding(enhanced, 15, 1)
    inv_img = 255 - thresholded
    inv_img[mask == 0] = 255
    
    # Central ROI
    central_roi = create_adaptive_central_roi(mask, alpha=0.25)
    
    # Apply ROI
    final_result = inv_img.copy()
    final_result[central_roi == 0] = 255

    # ✅ SMART BOTTOM CROP: find last row with actual fingerprint content
    # instead of blindly cutting 150px
    if bottom_cut_fraction > 0:
        h = final_result.shape[0]
        bottom_cut_pixels = int(h * bottom_cut_fraction)
        crop_height = max(1, h - bottom_cut_pixels)
        final_result = final_result[:crop_height, :]
    else:
        # Auto-detect: find last row that has fingerprint content (non-white pixels)
        row_has_content = np.any(final_result < 200, axis=1)
        last_content_row = np.where(row_has_content)[0]
        
        if len(last_content_row) > 0:
            last_row = last_content_row[-1]
            # Add a small padding below last content row
            padding = int(final_result.shape[0] * 0.02)  # 2% padding
            crop_height = min(final_result.shape[0], last_row + padding + 1)
            final_result = final_result[:crop_height, :]
    
    return final_result




# ==================== NEW: Minutiae Preprocessing Functions (from notebook) ====================

def create_fingerprint_mask(img, kernel_size=11):
    """Create fingerprint mask using morphological operations (ADDED FROM NOTEBOOK)"""
    _, binary = cv2.threshold(img, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (kernel_size, kernel_size))
    mask = cv2.morphologyEx(binary, cv2.MORPH_CLOSE, kernel)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, kernel)
    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    if contours:
        largest_contour = max(contours, key=cv2.contourArea)
        mask = np.zeros_like(mask)
        cv2.drawContours(mask, [largest_contour], -1, 255, -1)
    return (mask > 0).astype(np.float32)

def enhance_fingerprint(img):
    """Enhanced fingerprint preprocessing with Gabor filters (ADDED FROM NOTEBOOK)"""
    mean = np.mean(img)
    std = np.std(img)
    normalized = (img - mean) / (std + 1e-5)
    normalized = np.clip((normalized + 3) / 6 * 255, 0, 255).astype(np.uint8)
    clahe = cv2.createCLAHE(clipLimit=3.0, tileGridSize=(8, 8))
    enhanced = clahe.apply(normalized)
    ksize = 21
    sigma = 3.0
    gabor_sum = np.zeros_like(enhanced, dtype=np.float32)
    for theta in np.arange(0, np.pi, np.pi / 8):
        kernel = cv2.getGaborKernel((ksize, ksize), sigma, theta, 8, 0.5, 0)
        filtered = cv2.filter2D(enhanced, cv2.CV_32F, kernel)
        gabor_sum += np.abs(filtered)
    gabor_sum = gabor_sum / 8
    gabor_sum = np.clip(gabor_sum, 0, 255).astype(np.uint8)
    enhanced = cv2.addWeighted(enhanced, 0.6, gabor_sum, 0.4, 0)
    return enhanced

def preprocess_image_for_minutiae(img, target_size=(256, 256)):
    """Preprocess for minutiae detection (UPDATED TO MATCH NOTEBOOK)"""
    if len(img.shape) == 3:
        img = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    
    # Apply mask creation and enhancement (from notebook)
    original_shape = img.shape
    mask = create_fingerprint_mask(img)
    img_enhanced = enhance_fingerprint(img)
    
    # Resize
    img_resized = cv2.resize(img_enhanced, target_size)
    img_normalized = img_resized.astype(np.float32) / 255.0
    img_tensor = torch.FloatTensor(img_normalized).unsqueeze(0).unsqueeze(0)
    
    return img_tensor

def extract_minutiae_from_heatmap(location_map, cos_map, sin_map, type_map, 
                                  threshold=0.3, nms_size=5, scale_x=4.0, scale_y=4.0):
    """Extract minutiae from prediction maps with dynamic scaling"""
    location_map = np.asarray(location_map)
    cos_map = np.asarray(cos_map)
    sin_map = np.asarray(sin_map)
    type_map = np.asarray(type_map)
    
    local_max = maximum_filter(location_map, size=nms_size) == location_map
    detected = (location_map > threshold) & local_max
    
    y_coords, x_coords = np.where(detected)
    
    minutiae = []
    h, w = location_map.shape
    
    for i in range(len(x_coords)):
        x = int(x_coords[i])
        y = int(y_coords[i])
        
        if not (0 <= y < h and 0 <= x < w):
            continue
        
        try:
            direction = float(np.arctan2(sin_map[y, x], cos_map[y, x]))
            type_val = 1 if float(type_map[y, x]) > 0.5 else 0
            confidence = float(location_map[y, x])
            
            minutiae.append({
                'x': int(x * scale_x),  # Dynamic scaling
                'y': int(y * scale_y),  # Dynamic scaling
                'direction': direction,
                'type': 'BIF' if type_val == 1 else 'RIG',
                'confidence': confidence
            })
        except (IndexError, TypeError, ValueError):
            continue
    
    return minutiae

def detect_minutiae(preprocessed_image, threshold=0.3, nms_size=5):
    """Detect minutiae using MinutiaeNet with dynamic scaling"""
    model = global_models['minutiae']
    
    # Get original image dimensions
    if len(preprocessed_image.shape) == 3:
        orig_h, orig_w = preprocessed_image.shape[:2]
    else:
        orig_h, orig_w = preprocessed_image.shape
    
    img_tensor = preprocess_image_for_minutiae(preprocessed_image)
    img_tensor = img_tensor.to(device)
    
    with torch.no_grad():
        pred_loc, pred_cos, pred_sin, pred_type = model(img_tensor)
    
    loc_map = pred_loc[0, 0].cpu().numpy()
    cos_map = pred_cos[0, 0].cpu().numpy()
    sin_map = pred_sin[0, 0].cpu().numpy()
    type_map = pred_type[0, 0].cpu().numpy()
    
    # Calculate dynamic scaling: heatmap (64x64) → original preprocessed image size
    h_map, w_map = loc_map.shape
    scale_x = orig_w / w_map
    scale_y = orig_h / h_map
    
    minutiae = extract_minutiae_from_heatmap(
        loc_map, cos_map, sin_map, type_map,
        threshold=threshold, nms_size=nms_size,
        scale_x=scale_x, scale_y=scale_y
    )
    
    return minutiae
    
#Debug matching
def normalize_and_scale_pair(t1, t2, target=300):
    def normalize(t):
        mean_x = sum(m["x"] for m in t) / len(t)
        mean_y = sum(m["y"] for m in t) / len(t)
        return [{**m, "x": m["x"] - mean_x, "y": m["y"] - mean_y} for m in t]

    def scale(t):
        xs = [m["x"] for m in t]
        ys = [m["y"] for m in t]
        span = max(max(xs)-min(xs), max(ys)-min(ys), 1)
        factor = target / span
        return [{**m, "x": m["x"]*factor, "y": m["y"]*factor} for m in t]

    t1 = scale(normalize(t1))
    t2 = scale(normalize(t2))

    return t1, t2


import math
import base64
from io import BytesIO

def generate_debug_plot(t1, t2):
    t1, t2 = normalize_and_scale_pair(t1, t2)

    fig, axes = plt.subplots(1, 3, figsize=(15, 5))

    def draw(ax, template, color, title):
        xs = [m["x"] for m in template]
        ys = [-m["y"] for m in template]

        ax.scatter(xs, ys, c=color, s=25)

        for m in template:
            dx = 12 * math.cos(m["direction"])
            dy = 12 * math.sin(m["direction"])
            ax.annotate(
                "",
                xy=(m["x"]+dx, -m["y"]-dy),
                xytext=(m["x"], -m["y"]),
                arrowprops=dict(arrowstyle="->", color=color, lw=0.8)
            )

        ax.set_title(title)
        ax.set_aspect('equal')

    draw(axes[0], t1, "blue", "Input")
    draw(axes[1], t2, "red", "Stored")

    # overlay
    ax = axes[2]
    ax.scatter([m["x"] for m in t1], [-m["y"] for m in t1],
               c="blue", s=25, alpha=0.6, label="Input")
    ax.scatter([m["x"] for m in t2], [-m["y"] for m in t2],
               c="red", s=25, alpha=0.6, label="Stored")
    ax.legend()
    ax.set_title("Overlay")

    plt.tight_layout()

    # convert to base64
    buffer = BytesIO()
    plt.savefig(buffer, format="png")
    plt.close(fig)

    return base64.b64encode(buffer.getvalue()).decode()
# ==================== TEMPLATE MATCHING ====================

import math
import random

def normalize_minutiae(template):
    if not template:
        return template

    mean_x = sum(m["x"] for m in template) / len(template)
    mean_y = sum(m["y"] for m in template) / len(template)

    normalized = []
    for m in template:
        normalized.append({
            "x": m["x"] - mean_x,
            "y": m["y"] - mean_y,
            "direction": m["direction"],
            "type": m["type"],
            "confidence": m["confidence"]
        })

    return normalized

def estimate_transform(m1, m2):
    theta = m2["direction"] - m1["direction"]

    cos_t = math.cos(theta)
    sin_t = math.sin(theta)

    tx = m2["x"] - (m1["x"] * cos_t - m1["y"] * sin_t)
    ty = m2["y"] - (m1["x"] * sin_t + m1["y"] * cos_t)

    return theta, (tx, ty)

def apply_transform(template, theta, translation):
    cos_t = math.cos(theta)
    sin_t = math.sin(theta)
    tx, ty = translation

    transformed = []

    for m in template:
        x_new = m["x"] * cos_t - m["y"] * sin_t + tx
        y_new = m["x"] * sin_t + m["y"] * cos_t + ty

        transformed.append({
            "x": x_new,
            "y": y_new,
            "direction": m["direction"] + theta,
            "type": m["type"],
            "confidence": m["confidence"]
        })

    return transformed

def count_matches(t1, t2, distance_threshold=15, angle_threshold_deg=20):

    matches = 0
    angle_threshold = math.radians(angle_threshold_deg)

    for m1 in t1:
        for m2 in t2:

            dx = m1["x"] - m2["x"]
            dy = m1["y"] - m2["y"]
            distance = math.sqrt(dx * dx + dy * dy)

            if distance > distance_threshold:
                continue

            angle_diff = abs(m1["direction"] - m2["direction"])

            if angle_diff > math.pi:
                angle_diff = 2 * math.pi - angle_diff

            if angle_diff < angle_threshold:
                matches += 1
                break

    return matches


# ==============================
# MCC PARAMETERS
# ==============================

R                = 70                    # cylinder radius in pixels
NS               = 8                     # spatial grid size (NS x NS)
ND               = 6                     # directional sectors
SIGMA_S          = 9.0                   # spatial Gaussian sigma
SIGMA_D          = math.radians(22.5)    # directional Gaussian sigma
MU_PSI           = 0.001
TAU_PSI          = 400.0
MIN_VALID_CELLS  = 4

# Matching parameters
SIM_THRESHOLD    = 0.50   # minimum cosine sim for a cylinder pair to count as a match
                           # (raised from implicit 0 — filters weak matches)
TYPE_PENALTY     = 0.20   # subtract this if minutiae types differ (ending vs bifurcation)
RECIPROCAL       = True   # only count mutually best-matching cylinder pairs
OVERLAP_WEIGHT   = True   # weight final score by fraction of matched cylinders


# ==============================
# HELPERS
# ==============================

def angle_diff(a, b):
    d = a - b
    while d >  math.pi: d -= 2 * math.pi
    while d < -math.pi: d += 2 * math.pi
    return d


def psi(x, mu=MU_PSI, tau=TAU_PSI):
    return 1.0 / (1.0 + math.exp(-tau * (x - mu)))


def build_cylinder(m, template):
    cell_size = (2 * R) / NS
    half = R
    cylinder = np.zeros((NS, NS, ND), dtype=np.float32)
    valid_cells = 0

    cos_t = math.cos(m["direction"])
    sin_t = math.sin(m["direction"])

    for i in range(NS):
        for j in range(NS):
            lx = -half + (i + 0.5) * cell_size
            ly = -half + (j + 0.5) * cell_size

            if lx*lx + ly*ly > R*R:
                continue

            valid_cells += 1
            gx = m["x"] + lx * cos_t - ly * sin_t
            gy = m["y"] + lx * sin_t + ly * cos_t

            for n in template:
                if n is m:
                    continue
                dx = n["x"] - gx
                dy = n["y"] - gy
                if dx*dx + dy*dy > R*R:
                    continue

                contrib_s = math.exp(-(dx*dx + dy*dy) / (2 * SIGMA_S * SIGMA_S))
                delta_d = angle_diff(n["direction"], m["direction"])
                delta_d_pos = delta_d % (2 * math.pi)
                k = min(int(delta_d_pos / (2 * math.pi / ND)), ND - 1)
                sector_centre = (k + 0.5) * 2 * math.pi / ND
                contrib_d = math.exp(
                    -(angle_diff(delta_d_pos, sector_centre) ** 2)
                    / (2 * SIGMA_D * SIGMA_D)
                )
                cylinder[i, j, k] += psi(contrib_s * contrib_d)

    if valid_cells < MIN_VALID_CELLS:
        return None
    return cylinder.flatten()


def build_cylinders(template):
    result = []
    for m in template:
        cyl = build_cylinder(m, template)
        if cyl is not None:
            result.append((m, cyl))
    return result


# ==============================
# GRAPH MATCHING PARAMETERS
# ==============================

K_NEIGHBORS = 6

DIST_BIN_SIZE = 15

ANGLE_BINS = 16
ORIENTATION_BINS = 16

DIST_THRESHOLD = 1
ANGLE_THRESHOLD = 1
ORIENT_THRESHOLD = 1

RELAX_ITER = 10


# ==============================
# HELPERS
# ==============================

def euclidean(p1, p2):

    return math.sqrt(
        (p1["x"] - p2["x"])**2 +
        (p1["y"] - p2["y"])**2
    )


def circular_diff(a, b, bins):

    diff = abs(a - b)

    return min(diff, bins - diff)


def angle_to_bin(theta, bins):

    theta = theta % (2 * math.pi)

    return int(
        theta / (2 * math.pi) * bins
    )


# ==============================
# GRAPH CONSTRUCTION
# ==============================

def find_k_nearest(points, idx, k):

    dists = []

    for j in range(len(points)):

        if j == idx:
            continue

        d = euclidean(
            points[idx],
            points[j]
        )

        dists.append((d, j))

    dists.sort()

    return [j for _, j in dists[:k]]


def compute_edge(p1, p2):

    dx = p2["x"] - p1["x"]
    dy = p2["y"] - p1["y"]

    distance = math.sqrt(dx*dx + dy*dy)

    angle = math.atan2(dy, dx)

    distance_bin = int(
        distance / DIST_BIN_SIZE
    )

    angle_bin = angle_to_bin(
        angle,
        ANGLE_BINS
    )

    dir1 = angle_to_bin(
        p1["direction"],
        ORIENTATION_BINS
    )

    dir2 = angle_to_bin(
        p2["direction"],
        ORIENTATION_BINS
    )

    orientation_diff = (
        dir2 - dir1
    ) % ORIENTATION_BINS

    return (
        distance_bin,
        angle_bin,
        orientation_diff
    )


def build_graph(template):

    edges = {}

    for i in range(len(template)):

        neighbors = find_k_nearest(
            template,
            i,
            K_NEIGHBORS
        )

        for j in neighbors:

            edges[(i, j)] = compute_edge(
                template[i],
                template[j]
            )

    return edges


# ==============================
# NODE COMPATIBILITY
# ==============================

def node_compatible(n1, n2):

    # ==============================
    # TYPE CHECK
    # ==============================

    if n1["type"] != n2["type"]:
        return False

    # ==============================
    # ORIENTATION CHECK
    # ==============================

    dir1 = angle_to_bin(
        n1["direction"],
        ORIENTATION_BINS
    )

    dir2 = angle_to_bin(
        n2["direction"],
        ORIENTATION_BINS
    )

    if circular_diff(
        dir1,
        dir2,
        ORIENTATION_BINS
    ) > ORIENT_THRESHOLD:

        return False

    # ==============================
    # SPATIAL CHECK (tightened from 45 → 25)
    # ==============================

    dx = n1["x"] - n2["x"]
    dy = n1["y"] - n2["y"]

    dist = math.sqrt(dx*dx + dy*dy)

    if dist > 25:
        return False

    return True


def get_candidates(template1, template2):

    candidates = []

    for i, n1 in enumerate(template1):

        for j, n2 in enumerate(template2):

            if node_compatible(n1, n2):

                candidates.append((i, j))

    return candidates


# ==============================
# EDGE COMPATIBILITY
# ==============================

def edge_compatible(e1, e2):

    d1, a1, o1 = e1
    d2, a2, o2 = e2

    if abs(d1 - d2) > DIST_THRESHOLD:
        return 0

    if circular_diff(
        a1,
        a2,
        ANGLE_BINS
    ) > ANGLE_THRESHOLD:
        return 0

    if circular_diff(
        o1,
        o2,
        ORIENTATION_BINS
    ) > ORIENT_THRESHOLD:
        return 0

    score = math.exp(
        -(
            abs(d1 - d2)
            + circular_diff(a1, a2, ANGLE_BINS)
            + circular_diff(o1, o2, ORIENTATION_BINS)
        )
    )

    return score


# ==============================
# RELAXATION LABELING
# ==============================

def relaxation_labeling(
    edges1,
    edges2,
    candidates
):

    P = {
        c: 1.0
        for c in candidates
    }

    for _ in range(RELAX_ITER):

        P_new = {}

        for (i, j) in candidates:

            total = 0

            for (k, l) in candidates:

                if i == k or j == l:
                    continue

                if (
                    (i, k) in edges1
                    and
                    (j, l) in edges2
                ):

                    comp = edge_compatible(
                        edges1[(i, k)],
                        edges2[(j, l)]
                    )

                    total += (
                        P[(k, l)] * comp
                    )

            P_new[(i, j)] = total

        norm = (
            sum(P_new.values()) + 1e-6
        )

        for key in P_new:

            P_new[key] /= norm

        P = P_new

    return P


# ==============================
# FINAL MATCH EXTRACTION
# ==============================

def extract_matches(P):

    sorted_pairs = sorted(
        P.items(),
        key=lambda x: x[1],
        reverse=True
    )

    used_i = set()
    used_j = set()

    matches = []

    for (i, j), score in sorted_pairs:

        if score < 0.001:
            continue

        if (
            i not in used_i
            and
            j not in used_j
        ):

            matches.append(
                (i, j, score)
            )

            used_i.add(i)
            used_j.add(j)

    return matches


# ==============================
# GRAPH MATCH
# ==============================

def match_templates(template1, template2):

    if not template1 or not template2:
        return 0.0

    # ==============================
    # COUNT RATIO EARLY EXIT
    # Reject if one template has less than
    # 45% the minutiae count of the other
    # ==============================

    count_ratio = min(len(template1), len(template2)) / max(len(template1), len(template2))

    if count_ratio < 0.45:
        return 0.0

    # ==============================
    # NORMALIZE
    # ==============================

    template1 = normalize_minutiae(template1)
    template2 = normalize_minutiae(template2)

    # ==============================
    # SCALE BOTH TEMPLATES
    # ==============================

    def scale_to_range(template, target=200):

        if not template:
            return template

        xs = [m["x"] for m in template]
        ys = [m["y"] for m in template]

        span = max(
            max(xs) - min(xs),
            max(ys) - min(ys),
            1
        )

        scale = target / span

        scaled = []

        for m in template:

            scaled.append({
                **m,
                "x": m["x"] * scale,
                "y": m["y"] * scale
            })

        return scaled

    template1 = scale_to_range(template1)
    template2 = scale_to_range(template2)

    # ==============================
    # BUILD GRAPHS
    # ==============================

    edges1 = build_graph(template1)
    edges2 = build_graph(template2)

    # ==============================
    # CANDIDATE MATCHES
    # ==============================

    candidates = get_candidates(
        template1,
        template2
    )

    if not candidates:
        return 0.0

    # ==============================
    # MINIMUM CANDIDATES GATE
    # If too few nodes can even be paired,
    # it's almost certainly a non-match
    # ==============================

    min_candidates = max(4, int(0.15 * min(len(template1), len(template2))))

    if len(candidates) < min_candidates:
        return 0.0

    # ==============================
    # RELAXATION LABELING
    # ==============================

    P = relaxation_labeling(
        edges1,
        edges2,
        candidates
    )

    # ==============================
    # EXTRACT MATCHES
    # ==============================

    matches = extract_matches(P)

    if not matches:
        return 0.0

    # ==============================
    # FINAL SCORE
    # Apply count ratio as a soft penalty
    # so mismatched-size templates score lower
    # even when they pass the hard cutoff
    # ==============================

    score = (
        2 * len(matches)
    ) / (
        len(template1) + len(template2)
    )

    score *= count_ratio

    return float(
        max(0.0, min(1.0, score))
    )

def create_visualization(preprocessed_img, minutiae):
    """Create visualization with minutiae overlaid (MATCHING NOTEBOOK COLORS)"""
    if len(preprocessed_img.shape) == 2:
        vis_img = cv2.cvtColor(preprocessed_img, cv2.COLOR_GRAY2BGR)
    else:
        vis_img = preprocessed_img.copy()
    
    # Adaptive sizing based on image dimensions
    img_diagonal = np.sqrt(vis_img.shape[0]**2 + vis_img.shape[1]**2)
    arrow_length = int(img_diagonal * 0.02)  # 2% of diagonal
    inner_radius = int(img_diagonal * 0.008)  # 0.8% of diagonal
    outer_radius = int(img_diagonal * 0.012)  # 1.2% of diagonal
    line_thickness = max(2, int(img_diagonal * 0.002))  # At least 2px
    
    for m in minutiae:
        x, y = m['x'], m['y']
        # NOTEBOOK USES: Green (lime) for RIG, Yellow for BIF
        color = (0, 255, 0) if m['type'] == 'RIG' else (0, 255, 255)  # BGR: Green, Yellow
        
        # Draw larger markers
        cv2.circle(vis_img, (x, y), inner_radius, color, -1)  # Filled center
        cv2.circle(vis_img, (x, y), outer_radius, color, line_thickness)  # Outer ring
        
        # Draw direction arrow
        dx = int(arrow_length * np.cos(m['direction']))
        dy = int(arrow_length * np.sin(m['direction']))
        cv2.arrowedLine(vis_img, (x, y), (x + dx, y + dy), color, line_thickness, tipLength=0.3)
    
    return vis_img

def image_to_base64(image):
    """Convert image to base64"""
    _, buffer = cv2.imencode('.png', image)
    img_base64 = base64.b64encode(buffer).decode('utf-8')
    return img_base64

# ==================== API Endpoints ====================

@app.route('/health', methods=['GET'])
def health_check():
    """Health check endpoint"""
    return jsonify({
        'status': 'ok',
        'models_loaded': list(global_models.keys()),
        'device': str(device),
        'minutiae_available': 'minutiae' in global_models
    })

@app.route('/process', methods=['POST'])
def process_fingerprint():
    """Process fingerprint through complete pipeline (detection + preprocessing + minutiae)"""
    try:
        # Check if file uploaded
        if 'image' not in request.files:
            return jsonify({'error': 'No image file provided'}), 400
        
        file = request.files['image']
        
        if file.filename == '':
            return jsonify({'error': 'Empty filename'}), 400
        
        # Get parameters
        threshold = float(request.form.get('threshold', 0.3))
        nms_size = int(request.form.get('nms_size', 5))
        
        # Save uploaded file
        timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        filename = f"{timestamp}_{file.filename}"
        upload_path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(upload_path)
        
        # Step 1: Detection & Cropping
        print(f"Processing: {filename}")
        cropped, confidence = detect_and_crop_fingerprint(upload_path)
        
        # Save cropped
        cropped_filename = f"{timestamp}_cropped.jpg"
        cropped_path = os.path.join(CROPPED_FOLDER, cropped_filename)
        cv2.imwrite(cropped_path, cropped)
        
        # Step 2: Preprocessing
        preprocessed = preprocess_fingerprint(cropped)
        
        # Save preprocessed
        preprocessed_filename = f"{timestamp}_preprocessed.png"
        preprocessed_path = os.path.join(PREPROCESSED_FOLDER, preprocessed_filename)
        cv2.imwrite(preprocessed_path, preprocessed)
        
        # Step 3: Minutiae Detection (if model available)
        minutiae = []
        vis_img = None
        statistics = {
            'total_minutiae': 0,
            'ridge_endings': 0,
            'bifurcations': 0
        }
        
        if 'minutiae' in global_models:
            try:
                minutiae = detect_minutiae(preprocessed, threshold=threshold, nms_size=nms_size)
                
                num_rig = sum(1 for m in minutiae if m['type'] == 'RIG')
                num_bif = len(minutiae) - num_rig
                
                statistics = {
                    'total_minutiae': len(minutiae),
                    'ridge_endings': num_rig,
                    'bifurcations': num_bif
                }
                
                vis_img = create_visualization(preprocessed, minutiae)
                
                # Save visualization
                vis_filename = f"{timestamp}_visualization.png"
                vis_path = os.path.join(RESULTS_FOLDER, vis_filename)
                cv2.imwrite(vis_path, vis_img)
                
                print(f"Detected {len(minutiae)} minutiae points")
            except Exception as e:
                print(f"Warning: Minutiae detection failed: {str(e)}")
                traceback.print_exc()
        
        # Convert images to base64 for response
        original_img = cv2.imread(upload_path)
        
        response_data = {
            'success': True,
            'detection_confidence': confidence,
            'statistics': statistics,
            'minutiae': minutiae,
            'images': {
                'original': image_to_base64(original_img),
                'cropped': image_to_base64(cropped),
                'preprocessed': image_to_base64(preprocessed)
            },
            'files': {
                'cropped': cropped_filename,
                'preprocessed': preprocessed_filename
            }
        }
        
        if vis_img is not None:
            response_data['images']['visualization'] = image_to_base64(vis_img)
            response_data['files']['visualization'] = vis_filename
        
        return jsonify(response_data)
        
    except Exception as e:
        print(f"Error: {str(e)}")
        traceback.print_exc()
        return jsonify({
            'success': False,
            'error': str(e)
        }), 500

@app.route('/download/<folder>/<filename>', methods=['GET'])
def download_file(folder, filename):
    """Download processed files"""
    try:
        folder_path = os.path.join(OUTPUT_FOLDER, folder)
        file_path = os.path.join(folder_path, filename)
        
        if not os.path.exists(file_path):
            return jsonify({'error': 'File not found'}), 404
        
        return send_file(file_path, as_attachment=True)
        
    except Exception as e:
        return jsonify({'error': str(e)}), 500

@app.route('/detect', methods=['POST'])
def detect_only():
    """Only detect and crop fingerprint"""
    try:
        if 'image' not in request.files:
            return jsonify({'error': 'No image file provided'}), 400
        
        file = request.files['image']
        
        timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        filename = f"{timestamp}_{file.filename}"
        upload_path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(upload_path)
        
        cropped, confidence = detect_and_crop_fingerprint(upload_path)
        
        cropped_filename = f"{timestamp}_cropped.jpg"
        cropped_path = os.path.join(CROPPED_FOLDER, cropped_filename)
        cv2.imwrite(cropped_path, cropped)
        
        return jsonify({
            'success': True,
            'detection_confidence': confidence,
            'cropped_image': image_to_base64(cropped),
            'filename': cropped_filename
        })
        
    except Exception as e:
        return jsonify({
            'success': False,
            'error': str(e)
        }), 500

@app.route('/preprocess', methods=['POST'])
def preprocess_only():
    """Only preprocess fingerprint (expects cropped image)"""
    try:
        if 'image' not in request.files:
            return jsonify({'error': 'No image file provided'}), 400
        
        file = request.files['image']
        
        timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        filename = f"{timestamp}_{file.filename}"
        upload_path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(upload_path)
        
        cropped = cv2.imread(upload_path)
        preprocessed = preprocess_fingerprint(cropped)
        
        preprocessed_filename = f"{timestamp}_preprocessed.png"
        preprocessed_path = os.path.join(PREPROCESSED_FOLDER, preprocessed_filename)
        cv2.imwrite(preprocessed_path, preprocessed)
        
        return jsonify({
            'success': True,
            'preprocessed_image': image_to_base64(preprocessed),
            'filename': preprocessed_filename
        })
        
    except Exception as e:
        return jsonify({
            'success': False,
            'error': str(e)
        }), 500

@app.route('/minutiae', methods=['POST'])
def minutiae_only():
    """Only detect minutiae (expects preprocessed image)"""
    try:
        # Check if MinutiaeNet is loaded
        if 'minutiae' not in global_models:
            return jsonify({
                'success': False,
                'error': 'MinutiaeNet model not loaded. Please ensure best_f1.pth is valid.'
            }), 503
        
        if 'image' not in request.files:
            return jsonify({'error': 'No image file provided'}), 400
        
        file = request.files['image']
        threshold = float(request.form.get('threshold', 0.3))
        nms_size = int(request.form.get('nms_size', 5))
        
        timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        filename = f"{timestamp}_{file.filename}"
        upload_path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(upload_path)
        
        preprocessed = cv2.imread(upload_path, cv2.IMREAD_GRAYSCALE)
        minutiae = detect_minutiae(preprocessed, threshold=threshold, nms_size=nms_size)
        
        num_rig = sum(1 for m in minutiae if m['type'] == 'RIG')
        num_bif = len(minutiae) - num_rig
        
        vis_img = create_visualization(preprocessed, minutiae)
        
        return jsonify({
            'success': True,
            'statistics': {
                'total_minutiae': len(minutiae),
                'ridge_endings': num_rig,
                'bifurcations': num_bif
            },
            'minutiae': minutiae,
            'visualization': image_to_base64(vis_img)
        })
        
    except Exception as e:
        return jsonify({
            'success': False,
            'error': str(e)
        }), 500

#debug helper
def debug_preprocess_pipeline(cropped):
    interpreter = global_models['u2net']
    input_details = global_models['u2net_input']
    output_details = global_models['u2net_output']

    steps = {}

    # 1️⃣ Segmentation
    mask, masked_image = get_segmentation_mask(
        cropped, interpreter, input_details, output_details, thresh=0.3
    )
    steps["mask"] = mask * 255
    steps["masked"] = masked_image

    # 2️⃣ Foreground
    if len(cropped.shape) == 2:
        im_rgb = cv2.cvtColor(cropped, cv2.COLOR_GRAY2RGB)
    else:
        im_rgb = cv2.cvtColor(cropped, cv2.COLOR_BGR2RGB)

    white_bg = np.ones_like(im_rgb) * 255
    mask_3d = mask[:, :, np.newaxis]
    foreground = np.where(mask_3d, im_rgb, white_bg).astype(np.uint8)
    steps["foreground"] = foreground

    # 3️⃣ Enhancement
    lum = calculate_luminescence(foreground)

    if lum < 150 and 'zero_dce' in global_models:
        zero_dce = global_models['zero_dce']
        img_norm = foreground.astype("float32") / 255.0
        img_batch = np.expand_dims(img_norm, axis=0)
        enhanced = zero_dce(img_batch)
        enhanced = tf.cast(enhanced[0] * 255, dtype=tf.uint8).numpy()
    else:
        gray = cv2.cvtColor(foreground, cv2.COLOR_RGB2GRAY)
        enhanced = adaptive_hist_equalize(gray)
        enhanced = cv2.cvtColor(enhanced, cv2.COLOR_GRAY2RGB)

    steps["enhanced"] = enhanced

    # 4️⃣ Threshold
    thresholded = apply_adaptive_thresholding(enhanced, 15, 1)
    steps["threshold"] = thresholded

    # 5️⃣ Inverted
    inv_img = 255 - thresholded
    inv_img[mask == 0] = 255
    steps["inverted"] = inv_img

    # 6️⃣ ROI
    roi = create_adaptive_central_roi(mask, alpha=0.25)
    steps["roi"] = roi * 255

    # 7️⃣ Final
    final = inv_img.copy()
    final[roi == 0] = 255
    steps["final"] = final

    return final, steps

# ==========================
# REGISTER STUDENT
# ==========================

@app.route("/register_student", methods=["POST"])
def register_student():

    name = request.form["name"]
    roll = request.form["roll"]
    batch = request.form["batch"]
    file = request.files["image"]

    timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
    filename = f"{timestamp}_{file.filename}"
    path = os.path.join(UPLOAD_FOLDER, filename)
    file.save(path)

    cropped, _ = detect_and_crop_fingerprint(path)
    preprocessed = preprocess_fingerprint(cropped)
    minutiae = detect_minutiae(preprocessed)

    conn = get_connection()
    cursor = conn.cursor()

    cursor.execute("""
    INSERT INTO students (name, roll, batch, template_json, created_at)
    VALUES (?, ?, ?, ?, ?)
    ON CONFLICT(roll, batch)
    DO UPDATE SET
        name=excluded.name,
        template_json=excluded.template_json,
        created_at=excluded.created_at
""", (name, roll, batch, json.dumps(minutiae), datetime.now().isoformat()))

    conn.commit()
    conn.close()

    return jsonify({
        "success": True,
        "minutiae_count": len(minutiae)
    })
# ==========================
# MARK ATTENDANCE
# ==========================

@app.route("/mark_attendance", methods=["POST"])
def mark_attendance():
    global LAST_DEBUG_DATA

    try:
        batch = request.form["batch"]
        file = request.files["image"]

        # ---- SAVE IMAGE ----
        timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        filename = f"{timestamp}_{file.filename}"
        path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(path)

        # ---- PIPELINE ----
        cropped, _ = detect_and_crop_fingerprint(path)
        # ---- QUALITY CHECK (on cropped fingerprint) ----
        # if not check_image_quality(cropped):
        #     return jsonify({
        #         "success": False,
        #         "message": "Image quality too low — retake",
        #         "quality_fail": True
        #     }), 422

        # 🔥 USE DEBUG HELPER (no change to main algo behavior)
        preprocessed, steps = debug_preprocess_pipeline(cropped)

        input_minutiae = detect_minutiae(preprocessed)

        # ---- DB FETCH ----
        conn = get_connection()
        cursor = conn.cursor()

        cursor.execute("""
            SELECT id, name, roll, template_json
            FROM students
            WHERE batch=?
        """, (batch,))

        students = cursor.fetchall()

        if not students:
            conn.close()
            return jsonify({
                "success": False,
                "message": "No students found in this batch",
                "confidence": 0
            })

        # ---- MATCHING ----
        best_score = 0
        best_student = None
        debug_matches = []

        for student in students:
            student_id, name, roll, template_json = student
            stored_template = json.loads(template_json)

            score = match_templates(input_minutiae, stored_template)

            # 🔥 store ALL matches for debug UI
            scatter = generate_debug_plot(input_minutiae, stored_template)

            debug_matches.append({
                "name": name,
                "roll": roll,
                "score": score,
                "stored_minutiae_count": len(stored_template),
                "scatter": scatter
            })

            if score > best_score:
                best_score = score
                best_student = (student_id, name, roll)

        # sort matches (best first)
        debug_matches = sorted(debug_matches, key=lambda x: x["score"], reverse=True)

        # ---- VISUALIZATION ----
        vis_input = create_visualization(preprocessed, input_minutiae)

        # 🔥 CONVERT STEPS
        steps_base64 = {
            key: image_to_base64(val)
            for key, val in steps.items()
        }

        # ---- STORE DEBUG (FOR /match) ----
        LAST_DEBUG_DATA = {
            "input_minutiae_count": len(input_minutiae),

            "preprocessed": image_to_base64(preprocessed),
            "minutiae_overlay": image_to_base64(vis_input),

            "matches": debug_matches,
            "best_score": best_score,

            "best_student": {
                "name": best_student[1],
                "roll": best_student[2]
            } if best_student else None,

            "preprocessing_steps": steps_base64
        }

        # ---- THRESHOLD ----
        THRESHOLD = 0.25

        if not best_student or best_score < THRESHOLD:
            conn.close()
            return jsonify({
                "success": False,
                "message": "No matching fingerprint found",
                "confidence": best_score
            })

        student_id, name, roll = best_student

        # ---- DUPLICATE CHECK ----
        cursor.execute("""
            SELECT * FROM attendance
            WHERE student_id=? AND date(timestamp)=date('now')
        """, (student_id,))

        if cursor.fetchone():
            conn.close()
            return jsonify({
                "success": False,
                "message": "Attendance already marked today",
                "confidence": best_score
            })

        # ---- INSERT ----
        cursor.execute("""
            INSERT INTO attendance (student_id, batch, timestamp, confidence)
            VALUES (?, ?, ?, ?)
        """, (student_id, batch, datetime.now().isoformat(), best_score))

        conn.commit()
        conn.close()

        return jsonify({
            "success": True,
            "name": name,
            "roll": roll,
            "confidence": best_score
        })

    except Exception as e:
        traceback.print_exc()
        return jsonify({
            "success": False,
            "message": str(e),
            "confidence": 0
        }), 500

## ─────────────────────────────────────────────────────────────────────────────
## ADD THIS ENDPOINT TO backend/app.py (after /mark_attendance endpoint)
## One-to-One Verification: match input fingerprint against a specific student
## ─────────────────────────────────────────────────────────────────────────────

@app.route("/verify_one_to_one", methods=["POST"])
def verify_one_to_one():
    """
    1-to-1 verification:
    - Takes an image + uid (roll number or "{batch}_{roll}" doc ID)
    - Looks up ONLY that student in the database
    - Returns match score, matched flag, and student info

    Body:
        uid   (str): roll number or compound key "batch_roll"
        image (file): fingerprint image
    """
    try:
        uid = request.form.get("uid", "").strip()
        if not uid:
            return jsonify({"success": False, "error": "uid is required"}), 400

        if "image" not in request.files:
            return jsonify({"success": False, "error": "image is required"}), 400

        file = request.files["image"]

        # ── Save input image ─────────────────────────────────────────────────
        timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        filename = f"{timestamp}_{file.filename}"
        path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(path)

        # ── Pipeline ─────────────────────────────────────────────────────────
        cropped, detection_conf = detect_and_crop_fingerprint(path)
        preprocessed = preprocess_fingerprint(cropped)
        input_minutiae = detect_minutiae(preprocessed)

        # ── Fetch student by UID ──────────────────────────────────────────────
        # ── Fetch student by UID + batch (both required) ──────────────────────
        batch = request.form.get("batch", "").strip()
        if not batch:
            return jsonify({"success": False, "error": "batch is required"}), 400

        conn = get_connection()
        cursor = conn.cursor()

        cursor.execute(
            "SELECT id, name, roll, batch, template_json FROM students WHERE roll=? AND batch=?",
            (uid, batch)
        )
        row = cursor.fetchone()

        conn.close()

        if row is None:
            return jsonify({
                "success": False,
                "matched": False,
                "error": f"No student found with UID: {uid}",
                "confidence": 0.0,
            })

        student_id, name, roll, batch, template_json = row
        stored_minutiae = json.loads(template_json)

        # ── Match ─────────────────────────────────────────────────────────────
        score = match_templates(input_minutiae, stored_minutiae)
        THRESHOLD = 0.25
        matched = bool(score >= THRESHOLD)

        return jsonify({
            "success": True,
            "matched": matched,
            "confidence": score,
            "threshold": THRESHOLD,
            "name": name,
            "roll": roll,
            "batch": batch,
            "input_minutiae_count": len(input_minutiae),
            "stored_minutiae_count": len(stored_minutiae),
        })

    except Exception as e:
        traceback.print_exc()
        return jsonify({
            "success": False,
            "matched": False,
            "error": str(e),
            "confidence": 0.0,
        }), 500

@app.route("/test_match", methods=["POST"])
def test_match():
    try:
        batch = request.form["batch"]
        file = request.files["image"]

        # Save image
        timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
        filename = f"{timestamp}_{file.filename}"
        path = os.path.join(UPLOAD_FOLDER, filename)
        file.save(path)

        # Process fingerprint
        cropped, _ = detect_and_crop_fingerprint(path)
        preprocessed = preprocess_fingerprint(cropped)
        input_minutiae = detect_minutiae(preprocessed)

        conn = get_connection()
        cursor = conn.cursor()

        # Fetch all students
        cursor.execute("""
            SELECT id, name, roll, template_json
            FROM students
            WHERE batch=?
        """, (batch,))

        students = cursor.fetchall()

        if not students:
            conn.close()
            return jsonify({
                "success": False,
                "message": "No students found",
                "matches": []
            })

        # 🔥 Compute scores for ALL students
        results = []

        for student in students:
            student_id, name, roll, template_json = student
            stored_template = json.loads(template_json)

            score = match_templates(input_minutiae, stored_template)

            results.append({
                "id": student_id,
                "name": name,
                "roll": roll,
                "score": score
            })

        # Sort by best match
        results = sorted(results, key=lambda x: x["score"], reverse=True)

        conn.close()

        return jsonify({
            "success": True,
            "top_match": results[0] if results else None,
            "all_matches": results
        })

    except Exception as e:
        traceback.print_exc()
        return jsonify({
            "success": False,
            "message": str(e)
        }), 500
    
# @app.route("/debug_match", methods=["POST"])
# def debug_match():
#     try:
#         batch = request.form["batch"]
#         file = request.files["image"]

#         # Save
#         timestamp = datetime.now().strftime('%Y%m%d_%H%M%S')
#         path = os.path.join(UPLOAD_FOLDER, f"{timestamp}_{file.filename}")
#         file.save(path)

#         # ---- PIPELINE ----
#         cropped, _ = detect_and_crop_fingerprint(path)
#         preprocessed = preprocess_fingerprint(cropped)
#         input_minutiae = detect_minutiae(preprocessed)

#         # ---- FETCH STUDENTS ----
#         conn = get_connection()
#         cursor = conn.cursor()

#         cursor.execute("""
#             SELECT id, name, roll, template_json
#             FROM students
#             WHERE batch=?
#         """, (batch,))

#         students = cursor.fetchall()

#         if not students:
#             return jsonify({"error": "No students found"}), 404

#         # ---- MATCH ----
#         best_score = 0
#         best_student = None
#         best_template = None

#         for s in students:
#             sid, name, roll, template_json = s
#             stored = json.loads(template_json)

#             score = match_templates(input_minutiae, stored)

#             if score > best_score:
#                 best_score = score
#                 best_student = {"id": sid, "name": name, "roll": roll}
#                 best_template = stored

#         # ---- GENERATE DEBUG PLOTS ----
#         debug_plot = generate_debug_plot(input_minutiae, best_template)

#         # ---- VISUALIZATION IMAGE ----
#         vis_input = create_visualization(preprocessed, input_minutiae)

#         return jsonify({
#             "success": True,
#             "best_match": best_student,
#             "score": best_score,

#             "images": {
#                 "preprocessed": image_to_base64(preprocessed),
#                 "minutiae_overlay": image_to_base64(vis_input),
#                 "scatter_debug": debug_plot
#             },

#             "counts": {
#                 "input_minutiae": len(input_minutiae),
#                 "stored_minutiae": len(best_template)
#             }
#         })

#     except Exception as e:
#         traceback.print_exc()
#         return jsonify({"error": str(e)}), 500
    
@app.route("/match", methods=["GET"])
def debug():
    global LAST_DEBUG_DATA

    clear = request.args.get("clear", "false").lower() == "true"

    if LAST_DEBUG_DATA is None:
        return jsonify({
            "success": False,
            "message": "No debug data available yet"
        })

    data = LAST_DEBUG_DATA

    # 🔥 optional clear after fetch
    if clear:
        LAST_DEBUG_DATA = None

    return jsonify({
        "success": True,
        "debug": data
    })

# ==================== Main ====================

if __name__ == '__main__':
    init_db()

    # Load models at startup
    load_models()
    
    # Run server
    print("\n" + "="*60)
    print("FINGERPRINT PROCESSING SERVER")
    print("="*60)
    print("Server starting on http://0.0.0.0:5001")
    print("\nAvailable endpoints:")
    print("  - POST /process      : Complete Pipeline (Detection + Preprocessing + Minutiae)")
    print("  - POST /detect       : Detection only")
    print("  - POST /preprocess   : Preprocessing only")
    print("  - POST /minutiae     : Minutiae detection only")
    print("  - GET  /health       : Health check")
    print("  - GET  /download/<folder>/<filename> : Download files")
    
    if 'minutiae' not in global_models:
        print("\n⚠ Note: Minutiae detection disabled (MinutiaeNet not loaded)")
    
    print("="*60 + "\n")
    
    app.run(host='0.0.0.0', port=5001, debug=True)