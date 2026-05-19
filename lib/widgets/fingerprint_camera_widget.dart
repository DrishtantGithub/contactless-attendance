import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';

enum CaptureMode { idle, live, preview }

class FingerprintCameraWidget extends StatefulWidget {
  final void Function(File imageFile) onImageCaptured;
  final bool disabled;

  const FingerprintCameraWidget({
    super.key,
    required this.onImageCaptured,
    this.disabled = false,
  });

  @override
  State<FingerprintCameraWidget> createState() =>
      _FingerprintCameraWidgetState();
}

class _FingerprintCameraWidgetState extends State<FingerprintCameraWidget>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  CameraController? _controller;
  List<CameraDescription>? _cameras;
  CaptureMode _mode = CaptureMode.idle;
  File? _capturedFile;
  bool _torchOn = false;
  bool _torchSupported = false;
  bool _flashing = false;
  bool _isInitializing = false;
  String? _error;
  Offset? _focusPoint;
  Timer? _focusTimer;
  double? _currentZoom;
  double _minZoom = 1.0;
  double _maxZoom = 1.0;

  // Scan line animation
  late AnimationController _scanController;
  late Animation<double> _scanAnimation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _scanController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat(reverse: true);

    _scanAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _scanController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusTimer?.cancel();
    _scanController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_controller == null || !_controller!.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _stopCamera();
    }
  }

  // ─── Camera Initialization ──────────────────────────────────────────────────

  Future<void> _startCamera() async {
    if (widget.disabled || _isInitializing) return;

    setState(() {
      _isInitializing = true;
      _error = null;
    });

    try {
      _cameras = await availableCameras();
      if (_cameras == null || _cameras!.isEmpty) {
        setState(() {
          _error = 'No camera found on this device.';
          _isInitializing = false;
        });
        return;
      }

      // Prefer back camera
      final backCamera = _cameras!.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras!.first,
      );

      _controller = CameraController(
        backCamera,
        ResolutionPreset.max, // Highest possible resolution
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );

      await _controller!.initialize();

      // ── Optimal settings for fingerprint macro photography ───────────────
      // 1. Lock exposure + focus for stability
      await _controller!.setFocusMode(FocusMode.auto);
      await _controller!.setExposureMode(ExposureMode.auto);

      // 2. Get zoom range
      _minZoom = await _controller!.getMinZoomLevel();
      _maxZoom = await _controller!.getMaxZoomLevel();
      _currentZoom = _minZoom;

      // 3. Enable torch (flash) if supported
      try {
        await _controller!.setFlashMode(FlashMode.off);
        _torchSupported = true;
      } catch (_) {
        _torchSupported = false;
      }

      if (mounted) {
        setState(() {
          _mode = CaptureMode.live;
          _isInitializing = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Camera error: ${e.toString().split('\n').first}';
          _isInitializing = false;
        });
      }
    }
  }

  Future<void> _stopCamera() async {
    if (_torchOn) await _toggleTorch();
    await _controller?.dispose();
    _controller = null;
    if (mounted) {
      setState(() {
        _mode = CaptureMode.idle;
        _torchOn = false;
        _focusPoint = null;
      });
    }
  }

  // ─── Torch ──────────────────────────────────────────────────────────────────

  Future<void> _toggleTorch() async {
    if (!_torchSupported || _controller == null) return;
    try {
      final nextMode = _torchOn ? FlashMode.off : FlashMode.torch;
      await _controller!.setFlashMode(nextMode);
      if (mounted) setState(() => _torchOn = !_torchOn);
    } catch (_) {}
  }

  // ─── Tap-to-Focus ────────────────────────────────────────────────────────────

  // Replace _onTapFocus entirely:
Future<void> _onTapFocus(TapDownDetails details, BoxConstraints constraints) async {
  if (_controller == null || _mode != CaptureMode.live) return;

  final Offset tapPosition = details.localPosition;
  final double x = (tapPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
  final double y = (tapPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);

  setState(() => _focusPoint = tapPosition);
  _focusTimer?.cancel();
  _focusTimer = Timer(const Duration(milliseconds: 1500), () {
    if (mounted) setState(() => _focusPoint = null);
  });

  try {
    // Must set point BEFORE switching mode
    await _controller!.setFocusPoint(Offset(x, y));
    await _controller!.setFocusMode(FocusMode.auto);
    await _controller!.setExposurePoint(Offset(x, y));
    await _controller!.setExposureMode(ExposureMode.auto);
  } catch (_) {}
}
  // ─── Capture ─────────────────────────────────────────────────────────────────

  Future<void> _capture() async {
    if (_controller == null || !_controller!.value.isInitialized) return;

  // Remove the setFocusMode(locked) block entirely — just add a short settle delay
  await Future.delayed(const Duration(milliseconds: 300));

  setState(() => _flashing = true);
  await Future.delayed(const Duration(milliseconds: 120));
  setState(() => _flashing = false);

  try {
    final XFile xFile = await _controller!.takePicture();
      final file = File(xFile.path);

      // Stop camera to save resources
      if (_torchOn) {
        await _controller!.setFlashMode(FlashMode.off);
        _torchOn = false;
      }

      if (mounted) {
        setState(() {
          _capturedFile = file;
          _mode = CaptureMode.preview;
          _focusPoint = null;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Capture failed: $e');
      }
    }
  }

  void _useImage() {
    if (_capturedFile != null) {
      widget.onImageCaptured(_capturedFile!);
    }
  }

  Future<void> _retry() async {
    setState(() {
      _capturedFile = null;
      _mode = CaptureMode.idle;
    });
    await _startCamera();
  }

  // ─── Build ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.border),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        children: [
          _buildHeader(),
          _buildViewfinder(),
          _buildControls(),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppTheme.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'FINGERPRINT',
            style: GoogleFonts.syne(
              color: AppTheme.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 3,
            ),
          ),
          // Torch button
          GestureDetector(
            onTap: _mode == CaptureMode.live ? _toggleTorch : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _torchOn ? AppTheme.primary : AppTheme.border,
                ),
                color: _torchOn
                    ? AppTheme.primary.withOpacity(0.15)
                    : Colors.transparent,
                boxShadow: _torchOn
                    ? [
                        BoxShadow(
                          color: AppTheme.primary.withOpacity(0.3),
                          blurRadius: 12,
                        )
                      ]
                    : [],
              ),
              child: Row(
                children: [
                  Icon(
                    _torchOn ? Icons.flash_on : Icons.flash_off,
                    size: 14,
                    color: _torchOn ? AppTheme.primary : AppTheme.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _torchOn ? 'FLASH ON' : 'FLASH OFF',
                    style: GoogleFonts.spaceGrotesk(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.5,
                      color: _torchOn ? AppTheme.primary : AppTheme.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewfinder() {
    return AspectRatio(
      aspectRatio: 3 / 4,
      child: Container(
        color: const Color(0xFF050506),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Camera preview or captured image ──────────────────────────
            if (_mode == CaptureMode.live &&
                _controller != null &&
                _controller!.value.isInitialized)
              LayoutBuilder(
                builder: (context, constraints) => GestureDetector(
                  onTapDown: (details) =>
                      _onTapFocus(details, constraints),
                  child: CameraPreview(_controller!),
                ),
              ),

            if (_mode == CaptureMode.preview && _capturedFile != null)
              Image.file(
                _capturedFile!,
                fit: BoxFit.cover,
              ),

            // ── Dark semi-transparent overlay when idle ──────────────────
            if (_mode == CaptureMode.idle)
              Container(
                color: const Color(0xFF050506).withOpacity(0.9),
                child: _isInitializing
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 32,
                            height: 32,
                            child: CircularProgressIndicator(
                              color: AppTheme.primary,
                              strokeWidth: 2,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'INITIALIZING CAMERA',
                            style: GoogleFonts.spaceGrotesk(
                              color: AppTheme.textMuted,
                              fontSize: 10,
                              letterSpacing: 2,
                            ),
                          ),
                        ],
                      )
                    : GestureDetector(
                        onTap: _startCamera,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.fingerprint,
                              size: 48,
                              color: AppTheme.textMuted.withOpacity(0.5),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'TAP TO START CAMERA',
                              style: GoogleFonts.spaceGrotesk(
                                color: AppTheme.textMuted,
                                fontSize: 10,
                                letterSpacing: 2,
                              ),
                            ),
                          ],
                        ),
                      ),
              ),

            // ── SVG-style oval guide overlay ─────────────────────────────
            CustomPaint(
              painter: _FingerprintOverlayPainter(
                mode: _mode,
                primaryColor: AppTheme.primary,
              ),
            ),

            // ── Animated scan line ───────────────────────────────────────
            if (_mode == CaptureMode.live)
              AnimatedBuilder(
                animation: _scanAnimation,
                builder: (context, _) {
                  return Positioned(
                    top: _scanAnimation.value *
                        (MediaQuery.of(context).size.width * 4 / 3 * 0.6),
                    left: MediaQuery.of(context).size.width * 0.18,
                    right: MediaQuery.of(context).size.width * 0.18,
                    child: Container(
                      height: 1.5,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Colors.transparent,
                            AppTheme.primary.withOpacity(0.9),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),

            // ── Focus ring ───────────────────────────────────────────────
            if (_focusPoint != null)
              Positioned(
                left: _focusPoint!.dx - 25,
                top: _focusPoint!.dy - 25,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 1.3, end: 1.0),
                  duration: const Duration(milliseconds: 200),
                  builder: (_, scale, child) => Transform.scale(
                    scale: scale,
                    child: Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppTheme.primary,
                          width: 1.5,
                        ),
                      ),
                      child: const Center(
                        child: SizedBox(
                          width: 4,
                          height: 4,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // ── Flash white-out ───────────────────────────────────────────
            if (_flashing)
              Container(color: Colors.white.withOpacity(0.85)),

            // ── Corner brackets ────────────────────────────────────────────
            ..._buildCornerBrackets(),

            // ── Bottom label ──────────────────────────────────────────────
            Positioned(
              bottom: 16,
              left: 0,
              right: 0,
              child: Text(
                _mode == CaptureMode.preview
                    ? 'CAPTURED ✓'
                    : 'PLACE FINGER INSIDE OVAL',
                textAlign: TextAlign.center,
                style: GoogleFonts.spaceGrotesk(
                  color: _mode == CaptureMode.preview
                      ? AppTheme.primary
                      : AppTheme.textMuted,
                  fontSize: 9,
                  letterSpacing: 2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildCornerBrackets() {
    const color = AppTheme.primary;
    const size = 20.0;
    const thickness = 2.0;
    const padding = 14.0;
    const opacity = 0.7;

    Widget bracket(Alignment alignment, bool top, bool left) {
      return Positioned(
        top: top ? padding : null,
        bottom: top ? null : padding,
        left: left ? padding : null,
        right: left ? null : padding,
        child: SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _CornerPainter(
              color: color.withOpacity(opacity),
              top: top,
              left: left,
              thickness: thickness,
            ),
          ),
        ),
      );
    }

    return [
      bracket(Alignment.topLeft, true, true),
      bracket(Alignment.topRight, true, false),
      bracket(Alignment.bottomLeft, false, true),
      bracket(Alignment.bottomRight, false, false),
    ];
  }

  Widget _buildControls() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          // Status indicator
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: switch (_mode) {
                    CaptureMode.live => AppTheme.error,
                    CaptureMode.preview => AppTheme.primary,
                    CaptureMode.idle => AppTheme.textMuted,
                  },
                ),
              ),
              const SizedBox(width: 8),
              Text(
                switch (_mode) {
                  CaptureMode.live => 'LIVE — ALIGN FINGER & CAPTURE',
                  CaptureMode.preview => 'CAPTURED',
                  CaptureMode.idle => 'CAMERA NOT STARTED',
                },
                style: GoogleFonts.spaceGrotesk(
                  color: AppTheme.textMuted,
                  fontSize: 9,
                  letterSpacing: 1.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // Add a zoom slider in _buildControls(), before the action buttons:
          if (_mode == CaptureMode.live && _maxZoom > _minZoom)
            Row(
              children: [
                Icon(Icons.zoom_out, size: 14, color: AppTheme.textMuted),
                Expanded(
                  child: Slider(
                    value: _currentZoom ?? _minZoom,
                    min: _minZoom,
                    max: _maxZoom.clamp(_minZoom, 5.0),
                    activeColor: AppTheme.primary,
                    inactiveColor: AppTheme.border,
                    onChanged: (val) async {
                      setState(() => _currentZoom = val);
                      await _controller?.setZoomLevel(val);
                    },
                  ),
                ),
                Icon(Icons.zoom_in, size: 14, color: AppTheme.textMuted),
              ],
            ),
          // Action buttons
          if (_mode == CaptureMode.idle)
            _buildButton(
              label: '▶  START CAMERA',
              onTap: _startCamera,
              primary: true,
            ),

          if (_mode == CaptureMode.live)
            Row(
              children: [
                Expanded(
                  child: _buildButton(
                    label: '⬤  CAPTURE',
                    onTap: _capture,
                    primary: true,
                    pulse: true,
                  ),
                ),
                const SizedBox(width: 10),
                _buildButton(
                  label: '✕',
                  onTap: _stopCamera,
                  primary: false,
                  square: true,
                ),
              ],
            ),

          if (_mode == CaptureMode.preview)
            Row(
              children: [
                Expanded(
                  child: _buildButton(
                    label: '✓  USE IMAGE',
                    onTap: _useImage,
                    primary: true,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildButton(
                    label: '↺  RETAKE',
                    onTap: _retry,
                    primary: false,
                  ),
                ),
              ],
            ),

          // Error
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(
                color: AppTheme.error,
                fontSize: 11,
              ),
            ),
          ],

          // Badge row
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            children: [
              _badge('MAX RES'),
              _badge(_torchOn ? 'FLASH ON' : 'FLASH OFF',
                  active: _torchOn),
              _badge('JPEG'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildButton({
    required String label,
    required VoidCallback onTap,
    required bool primary,
    bool square = false,
    bool pulse = false,
  }) {
    return GestureDetector(
      onTap: widget.disabled ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: square ? 52 : null,
        padding: EdgeInsets.symmetric(
          horizontal: square ? 0 : 16,
          vertical: 14,
        ),
        decoration: BoxDecoration(
          color: primary ? AppTheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: primary ? null : Border.all(color: AppTheme.border),
          boxShadow: primary && pulse
              ? [
                  BoxShadow(
                    color: AppTheme.primary.withOpacity(0.4),
                    blurRadius: 16,
                    spreadRadius: 1,
                  )
                ]
              : [],
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: GoogleFonts.spaceGrotesk(
            color: primary ? Colors.white : AppTheme.textSecondary,
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.5,
          ),
        ),
      ),
    );
  }

  Widget _badge(String label, {bool active = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: active ? AppTheme.primary : AppTheme.border,
        ),
      ),
      child: Text(
        label,
        style: GoogleFonts.spaceGrotesk(
          color: active ? AppTheme.primary : AppTheme.textMuted,
          fontSize: 8,
          letterSpacing: 1.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

// ─── Oval Guide Overlay Painter ──────────────────────────────────────────────

class _FingerprintOverlayPainter extends CustomPainter {
  final CaptureMode mode;
  final Color primaryColor;

  const _FingerprintOverlayPainter({
    required this.mode,
    required this.primaryColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final rx = size.width * 0.23;
    final ry = size.height * 0.25;

    final ovalRect = Rect.fromCenter(
      center: Offset(cx, cy),
      width: rx * 2,
      height: ry * 2,
    );

    // Dark surround
    final surroundPaint = Paint()
      ..color = const Color(0xFF050506).withOpacity(0.65)
      ..style = PaintingStyle.fill;

    final path = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
      ..addOval(ovalRect)
      ..fillType = PathFillType.evenOdd;

    canvas.drawPath(path, surroundPaint);

    // Glow oval
    final glowPaint = Paint()
      ..color = primaryColor.withOpacity(0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
    canvas.drawOval(ovalRect, glowPaint);

    // Crisp oval
    final ovalPaint = Paint()
      ..color = primaryColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawOval(ovalRect, ovalPaint);

    // Inner dashed oval (smaller)
    final innerRect = Rect.fromCenter(
      center: Offset(cx, cy),
      width: rx * 1.5,
      height: ry * 1.5,
    );
    _drawDashedOval(canvas, innerRect, primaryColor.withOpacity(0.25));

    // Center dot
    canvas.drawCircle(
      Offset(cx, cy),
      2,
      Paint()..color = primaryColor.withOpacity(0.4),
    );

    // Decorative rings
    for (int i = 1; i <= 4; i++) {
      final ringRect = Rect.fromCenter(
        center: Offset(cx, cy),
        width: rx * 0.2 * i,
        height: ry * 0.2 * i,
      );
      canvas.drawOval(
        ringRect,
        Paint()
          ..color = primaryColor.withOpacity(0.06)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }
  }

  void _drawDashedOval(Canvas canvas, Rect rect, Color color) {
    const dashCount = 30;
    const gapFraction = 0.4;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    for (int i = 0; i < dashCount; i++) {
      final startAngle = (i * 2 * 3.14159265 / dashCount);
      final sweepAngle =
          (1 - gapFraction) * 2 * 3.14159265 / dashCount;
      canvas.drawArc(rect, startAngle, sweepAngle, false, paint);
    }
  }

  @override
  bool shouldRepaint(_FingerprintOverlayPainter old) =>
      old.mode != mode || old.primaryColor != primaryColor;
}

// ─── Corner Bracket Painter ──────────────────────────────────────────────────

class _CornerPainter extends CustomPainter {
  final Color color;
  final bool top;
  final bool left;
  final double thickness;

  const _CornerPainter({
    required this.color,
    required this.top,
    required this.left,
    required this.thickness,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.square;

    final x = left ? 0.0 : size.width;
    final y = top ? 0.0 : size.height;

    canvas.drawLine(Offset(x, y), Offset(left ? size.width : 0, y), paint);
    canvas.drawLine(Offset(x, y), Offset(x, top ? size.height : 0), paint);
  }

  @override
  bool shouldRepaint(_CornerPainter old) => false;
}
