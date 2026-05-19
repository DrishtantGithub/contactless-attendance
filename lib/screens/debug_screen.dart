import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../widgets/fingerprint_camera_widget.dart';
import '../services/api_service.dart';

class DebugScreen extends StatefulWidget {
  const DebugScreen({super.key});

  @override
  State<DebugScreen> createState() => _DebugScreenState();
}

class _DebugScreenState extends State<DebugScreen> {
  bool _loading = false;
  ProcessResult? _result;
  Map<String, dynamic>? _debugData;

  Future<void> _process(File imageFile) async {
    setState(() {
      _loading = true;
      _result = null;
      _debugData = null;
    });

    try {
      final result = await ApiService.processFingerprint(imageFile: imageFile);
      final debug = await ApiService.getDebugMatch();

      setState(() {
        _result = result;
        _debugData = debug;
        _loading = false;
      });
    } catch (e) {
      setState(() => _loading = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString()), backgroundColor: AppTheme.error),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 16),
          onPressed: () => context.go('/'),
        ),
        title: const Text('DEBUG MATCH'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _badge('DEVELOPER MODE', AppTheme.error),
            const SizedBox(height: 20),

            Text(
              'FINGERPRINT CAPTURE',
              style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textSecondary,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 10),

            FingerprintCameraWidget(
              onImageCaptured: _process,
              disabled: _loading,
            ),

            if (_loading) ...[
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.border),
                ),
                child: Column(
                  children: [
                    const LinearProgressIndicator(
                      backgroundColor: AppTheme.border,
                      color: AppTheme.error,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Running full pipeline: YOLO → U²Net → ZeroDCE → MinutiaeNet',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.spaceGrotesk(
                        color: AppTheme.textSecondary,
                        fontSize: 10,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (_result != null) ...[
              const SizedBox(height: 20),
              _buildStatsCard(_result!),
            ],

            if (_debugData != null) ...[
              const SizedBox(height: 20),
              _buildDebugImages(_debugData!),
            ],

            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _badge(String label, Color color) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: color.withOpacity(0.4)),
          ),
          child: Text(
            label,
            style: GoogleFonts.spaceGrotesk(
              color: color,
              fontSize: 9,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatsCard(ProcessResult result) {
    final stats = result.statistics;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'EXTRACTION RESULTS',
            style: GoogleFonts.syne(
              color: AppTheme.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 2,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _StatChip(
                  label: 'TOTAL',
                  value: '${stats['total_minutiae'] ?? 0}',
                  color: AppTheme.primary),
              const SizedBox(width: 8),
              _StatChip(
                  label: 'RIG',
                  value: '${stats['ridge_endings'] ?? 0}',
                  color: AppTheme.success),
              const SizedBox(width: 8),
              _StatChip(
                  label: 'BIF',
                  value: '${stats['bifurcations'] ?? 0}',
                  color: AppTheme.warning),
            ],
          ),
          const SizedBox(height: 10),
          _InfoRow(
            'Detection Confidence',
            '${(result.detectionConfidence * 100).toStringAsFixed(1)}%',
          ),
        ],
      ),
    );
  }

  Widget _buildDebugImages(Map<String, dynamic> debug) {
    final steps = debug['preprocessing_steps'] as Map<String, dynamic>?;
    final minutiaeOverlay = debug['minutiae_overlay'] as String?;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'PREPROCESSING STEPS',
          style: GoogleFonts.syne(
            color: AppTheme.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 2,
          ),
        ),
        const SizedBox(height: 12),

        if (minutiaeOverlay != null) ...[
          _imageCard('Minutiae Overlay', minutiaeOverlay),
          const SizedBox(height: 12),
        ],

        if (steps != null)
          ...steps.entries.map((e) {
            return Column(
              children: [
                _imageCard(e.key.toUpperCase(), e.value as String),
                const SizedBox(height: 12),
              ],
            );
          }),
      ],
    );
  }

  Widget _imageCard(String label, String base64Data) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        children: [
          Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Text(
                  label,
                  style: GoogleFonts.spaceGrotesk(
                    color: AppTheme.textSecondary,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.5,
                  ),
                ),
              ],
            ),
          ),
          Image.memory(
            base64Decode(base64Data),
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Failed to decode image',
                  style: TextStyle(color: AppTheme.textMuted)),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _StatChip(
      {required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: GoogleFonts.syne(
              color: color,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            label,
            style: GoogleFonts.spaceGrotesk(
              color: AppTheme.textMuted,
              fontSize: 8,
              letterSpacing: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text('$label: ',
            style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textSecondary, fontSize: 12)),
        Text(value,
            style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ],
    );
  }
}
