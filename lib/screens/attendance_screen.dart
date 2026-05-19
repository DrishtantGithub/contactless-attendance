import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../widgets/fingerprint_camera_widget.dart';
import '../services/api_service.dart';
import '../services/firebase_service.dart';

class AttendanceScreen extends StatefulWidget {
  const AttendanceScreen({super.key});

  @override
  State<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends State<AttendanceScreen> {
  final _batchCtrl = TextEditingController();
  bool _loading = false;
  AttendanceResult? _result;

  @override
  void dispose() {
    _batchCtrl.dispose();
    super.dispose();
  }

  Future<void> _markAttendance(File imageFile) async {
    final batch = _batchCtrl.text.trim();
    if (batch.isEmpty) {
      _showError('Please enter batch/class.');
      return;
    }

    setState(() {
      _loading = true;
      _result = null;
    });

    try {
      final result = await ApiService.markAttendance(
        batch: batch,
        imageFile: imageFile,
      );

      // If successful, also record in Firebase
      if (result.success && result.name != null) {
        try {
          await FirebaseService.recordAttendance(
            studentId: '${batch}_${result.roll}',
            name: result.name!,
            roll: result.roll ?? '',
            batch: batch,
            confidence: result.confidence ?? 0.0,
          );
        } catch (_) {
          // Firebase record is supplementary; don't fail the main flow
        }
      }

      setState(() {
        _result = result;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _result = AttendanceResult(
          success: false,
          message: e.toString(),
        );
        _loading = false;
      });
    }
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: AppTheme.error),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 16),
          onPressed: () => context.go('/'),
        ),
        title: const Text('MARK ATTENDANCE'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionBadge('1-TO-N MATCHING', AppTheme.primary),
            const SizedBox(height: 20),

            TextField(
              controller: _batchCtrl,
              style: GoogleFonts.spaceGrotesk(color: AppTheme.textPrimary),
              decoration: InputDecoration(
                labelText: 'Batch / Class',
                hintText: 'e.g. SEA, CSEB',
                prefixIcon:
                    const Icon(Icons.group_outlined, color: AppTheme.textMuted, size: 18),
              ),
            ),
            const SizedBox(height: 24),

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
              onImageCaptured: _markAttendance,
              disabled: _loading,
            ),
            const SizedBox(height: 20),

            // Loading
            if (_loading)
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
                      color: AppTheme.primary,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Processing fingerprint...',
                      style: GoogleFonts.spaceGrotesk(
                        color: AppTheme.primary,
                        fontSize: 12,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),

            // Result
            if (_result != null) _buildResultCard(_result!),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _sectionBadge(String label, Color color) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: color.withOpacity(0.12),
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

  Widget _buildResultCard(AttendanceResult result) {
    final success = result.success;
    final color = success ? AppTheme.success : AppTheme.error;
    final confidencePct = result.confidence != null
        ? (result.confidence! * 100).toStringAsFixed(1)
        : null;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                success ? Icons.check_circle_outline : Icons.cancel_outlined,
                color: color,
                size: 22,
              ),
              const SizedBox(width: 10),
              Text(
                success ? 'ATTENDANCE MARKED' : 'NOT RECOGNIZED',
                style: GoogleFonts.syne(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
          if (success) ...[
            const SizedBox(height: 14),
            _InfoRow(label: 'Name', value: result.name ?? '—'),
            const SizedBox(height: 6),
            _InfoRow(label: 'Roll', value: result.roll ?? '—'),
            // if (confidencePct != null) ...[
            //   const SizedBox(height: 6),
            //   _InfoRow(label: 'Confidence', value: '$confidencePct%'),
            // ],
          ] else ...[
            const SizedBox(height: 10),
            Text(
              result.message ?? 'No matching fingerprint found.',
              style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textSecondary,
                fontSize: 12,
              ),
            ),
            // if (confidencePct != null) ...[
            //   const SizedBox(height: 6),
            //   _InfoRow(label: 'Best Score', value: '$confidencePct%'),
            // ],
          ],
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          '$label: ',
          style: GoogleFonts.spaceGrotesk(
            color: AppTheme.textSecondary,
            fontSize: 12,
          ),
        ),
        Text(
          value,
          style: GoogleFonts.spaceGrotesk(
            color: AppTheme.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
