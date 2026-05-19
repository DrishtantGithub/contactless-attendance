# biometric_engine.py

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
import traceback
import json

warnings.filterwarnings("ignore")

# ================= CONFIG =================

YOLO_MODEL_PATH = "models/best_float32.tflite"
U2NET_MODEL_PATH = "models/u2net_320x320_float32.tflite"
ZERO_DCE_MODEL_PATH = "models/zero_dce_model.h5"
MINUTIAE_MODEL_PATH = "models/best_f1.pth"

device = torch.device("cuda" if torch.cuda.is_available() else "cpu")

# ================= ZERO-DCE =================

def build_dce_net():
    input_img = keras.Input(shape=[None, None, 3])
    conv1 = layers.Conv2D(32, 3, activation="relu", padding="same")(input_img)
    conv2 = layers.Conv2D(32, 3, activation="relu", padding="same")(conv1)
    conv3 = layers.Conv2D(32, 3, activation="relu", padding="same")(conv2)
    conv4 = layers.Conv2D(32, 3, activation="relu", padding="same")(conv3)

    int_con1 = layers.Concatenate()([conv4, conv3])
    conv5 = layers.Conv2D(32, 3, activation="relu", padding="same")(int_con1)

    int_con2 = layers.Concatenate()([conv5, conv2])
    conv6 = layers.Conv2D(32, 3, activation="relu", padding="same")(int_con2)

    int_con3 = layers.Concatenate()([conv6, conv1])
    x_r = layers.Conv2D(24, 3, activation="tanh", padding="same")(int_con3)

    return keras.Model(inputs=input_img, outputs=x_r)


class ZeroDCE(keras.Model):
    def __init__(self):
        super().__init__()
        self.dce_model = build_dce_net()

    def get_enhanced_image(self, data, output):
        r = [output[:, :, :, i * 3:(i + 1) * 3] for i in range(8)]
        x = data
        for i in range(8):
            x = x + r[i] * (tf.square(x) - x)
        return x

    def call(self, data):
        return self.get_enhanced_image(data, self.dce_model(data))

# ================= MINUTIAENET =================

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
            in_ch = channels if i == 0 else channels * (2 ** (i - 1))
            out_ch = channels * (2 ** i) if i > 0 else channels
            self.down_blocks.append(ResBlock(in_ch, out_ch))
            self.down_sample.append(nn.Conv2d(out_ch, out_ch, 2, stride=2))

        bottleneck_ch = channels * (2 ** (depth - 1))
        self.bottleneck = ResBlock(bottleneck_ch, bottleneck_ch)

        self.up_sample = nn.ModuleList()
        self.up_blocks = nn.ModuleList()
        self.skip_conv = nn.ModuleList()

        for i in range(depth):
            target_level = depth - 1 - i
            in_ch = channels * (2 ** (depth - 1)) if i == 0 else channels * (2 ** (depth - i))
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
            skip = skip_connections[-(i + 1)]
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

        cos_map = direction_map[:, 0:1]
        sin_map = direction_map[:, 1:2]
        norm = torch.sqrt(cos_map ** 2 + sin_map ** 2 + 1e-8)
        cos_map = cos_map / norm
        sin_map = sin_map / norm

        type_map = self.type_head(features)

        return location_map, cos_map, sin_map, type_map

# ================= MODEL LOADING =================

global_models = {}

def load_models():
    print("Loading biometric models...")

    # YOLO
    global_models["yolo"] = YOLO(YOLO_MODEL_PATH, task="detect")

    # U2Net
    interpreter = tf.lite.Interpreter(model_path=U2NET_MODEL_PATH)
    interpreter.allocate_tensors()
    global_models["u2net"] = interpreter
    global_models["u2net_input"] = interpreter.get_input_details()
    global_models["u2net_output"] = interpreter.get_output_details()

    # Zero-DCE
    if os.path.exists(ZERO_DCE_MODEL_PATH):
        zero_dce = ZeroDCE()
        dummy_input = np.zeros((1, 256, 256, 3), dtype=np.float32)
        _ = zero_dce.dce_model(dummy_input)
        zero_dce.dce_model.load_weights(ZERO_DCE_MODEL_PATH, by_name=True, skip_mismatch=True)
        global_models["zero_dce"] = zero_dce

    # MinutiaeNet
    model = MinutiaeNet(base_channels=64).to(device)
    checkpoint = torch.load(MINUTIAE_MODEL_PATH, map_location=device, weights_only=False)

    if isinstance(checkpoint, dict) and "model_state_dict" in checkpoint:
        model.load_state_dict(checkpoint["model_state_dict"])
    else:
        model.load_state_dict(checkpoint)

    model.eval()
    global_models["minutiae"] = model

    print("All models loaded successfully.")

# ================= SEGMENTATION =================

def get_segmentation_mask(image, interpreter, input_details, output_details,
                          size=320, thresh=0.5):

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
    mask_3d = mask[:, :, np.newaxis]
    masked_image = np.multiply(img, mask_3d).astype(np.uint8)

    return mask, masked_image


# ================= ROI =================

def create_central_roi_mask(mask, offset_pixels=150, bottom_cut_pixels=150):

    cut_mask = mask.copy()

    if bottom_cut_pixels > 0:
        cut_mask[-bottom_cut_pixels:, :] = 0

    distance_transform = distance_transform_edt(cut_mask)
    central_mask = (distance_transform >= offset_pixels).astype(np.uint8)
    central_mask = central_mask & cut_mask

    return central_mask


# ================= ENHANCEMENT =================

def calculate_luminescence(image):
    gray = cv2.cvtColor(image, cv2.COLOR_RGB2GRAY)
    return gray.mean()


def adaptive_hist_equalize(image):
    hist, _ = np.histogram(image.flatten(), 256, [0, 256])
    cdf = hist.cumsum()
    cdf_m = np.ma.masked_equal(cdf, 0)
    cdf_m = (cdf_m - cdf_m.min()) * 255 / (cdf_m.max() - cdf_m.min())
    cdf = np.ma.filled(cdf_m, 0).astype('uint8')
    return cdf[image]


def apply_adaptive_thresholding(image, block_size=15, const=1):

    if len(image.shape) == 3:
        image_gray = cv2.cvtColor(image.astype(np.uint8), cv2.COLOR_RGB2GRAY)
    else:
        image_gray = image.astype(np.uint8)

    return cv2.adaptiveThreshold(
        image_gray,
        255,
        cv2.ADAPTIVE_THRESH_MEAN_C,
        cv2.THRESH_BINARY,
        block_size,
        const
    )


# ================= FULL ORIGINAL PREPROCESSING =================

def preprocess_fingerprint(cropped_image,
                           offset_pixels=150,
                           bottom_cut_pixels=150,
                           lum_threshold=150):

    interpreter = global_models['u2net']
    input_details = global_models['u2net_input']
    output_details = global_models['u2net_output']

    # 1️⃣ Segmentation
    mask, masked_image = get_segmentation_mask(
        cropped_image,
        interpreter,
        input_details,
        output_details
    )

    # 2️⃣ Convert to RGB
    if len(cropped_image.shape) == 2:
        im_rgb = cv2.cvtColor(cropped_image, cv2.COLOR_GRAY2RGB)
    else:
        im_rgb = cv2.cvtColor(cropped_image, cv2.COLOR_BGR2RGB)

    # 3️⃣ Foreground extraction
    white_bg = np.ones_like(im_rgb) * 255
    mask_3d = mask[:, :, np.newaxis]
    foreground = np.where(mask_3d, im_rgb, white_bg).astype(np.uint8)

    # 4️⃣ Adaptive enhancement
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

    # 5️⃣ Thresholding
    thresholded = apply_adaptive_thresholding(enhanced, 15, 1)

    inv_img = 255 - thresholded
    inv_img[mask == 0] = 255

    # 6️⃣ Central ROI masking
    central_roi = create_central_roi_mask(
        mask,
        offset_pixels,
        bottom_cut_pixels
    )

    final_result = inv_img.copy()
    final_result[central_roi == 0] = 255

    # 7️⃣ Bottom cropping
    if bottom_cut_pixels > 0:
        h = final_result.shape[0]
        crop_height = max(1, h - bottom_cut_pixels)
        final_result = final_result[:crop_height, :]

    return final_result

def detect_and_crop_fingerprint(image_path, conf_threshold=0.1, img_size=800):

    model = global_models["yolo"]

    image = cv2.imread(image_path)
    if image is None:
        raise ValueError("Failed to load image")

    results = model(image, save=False, imgsz=img_size,
                    conf=conf_threshold, verbose=False)

    if len(results) == 0 or len(results[0].boxes) == 0:
        raise ValueError("No fingerprint detected")

    boxes = results[0].boxes.xyxy.cpu().numpy()
    confidences = results[0].boxes.conf.cpu().numpy()

    best_idx = np.argmax(confidences)
    bbox = boxes[best_idx]

    x_min, y_min, x_max, y_max = map(int, bbox)
    cropped = image[y_min:y_max, x_min:x_max]

    return cropped, float(confidences[best_idx])

def extract_minutiae_from_heatmap(location_map, cos_map, sin_map, type_map,
                                  threshold=0.3, nms_size=5,
                                  scale_x=4.0, scale_y=4.0):

    location_map = np.asarray(location_map)

    local_max = maximum_filter(location_map, size=nms_size) == location_map
    detected = (location_map > threshold) & local_max

    y_coords, x_coords = np.where(detected)

    minutiae = []

    for y, x in zip(y_coords, x_coords):

        direction = float(np.arctan2(sin_map[y, x], cos_map[y, x]))
        type_val = 1 if float(type_map[y, x]) > 0.5 else 0
        confidence = float(location_map[y, x])

        minutiae.append({
            "x": int(x * scale_x),
            "y": int(y * scale_y),
            "direction": direction,
            "type": "BIF" if type_val == 1 else "RIG",
            "confidence": confidence
        })

    return minutiae
