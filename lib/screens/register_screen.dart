import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../widgets/fingerprint_camera_widget.dart';
import '../services/api_service.dart';
import '../services/firebase_service.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _nameCtrl = TextEditingController();
  final _rollCtrl = TextEditingController();
  final _batchCtrl = TextEditingController();
  File? _capturedImage;
  bool _loading = false;
  _Result? _result;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _rollCtrl.dispose();
    _batchCtrl.dispose();
    super.dispose();
  }

  Future<void> _register() async {
    final name = _nameCtrl.text.trim();
    final roll = _rollCtrl.text.trim();
    final batch = _batchCtrl.text.trim();

    if (name.isEmpty || roll.isEmpty || batch.isEmpty) {
      _showError('Please fill all fields.');
      return;
    }
    if (_capturedImage == null) {
      _showError('Please capture a fingerprint image.');
      return;
    }

    setState(() {
      _loading = true;
      _result = null;
    });

    try {
      // 1. Send to Flask for minutiae extraction
      final apiResult = await ApiService.registerStudent(
        name: name,
        roll: roll,
        batch: batch,
        imageFile: _capturedImage!,
      );

      if (!apiResult.success) {
        throw ApiException(apiResult.error ?? 'Registration failed on server');
      }

      // 2. Also process to get minutiae data for Firebase storage
      final processed = await ApiService.processFingerprint(
        imageFile: _capturedImage!,
      );

      // 3. Save template to Firebase
      await FirebaseService.saveStudentTemplate(
        name: name,
        roll: roll,
        batch: batch,
        minutiae: processed.minutiae,
        fingerprintImage: _capturedImage,
      );

      setState(() {
        _result = _Result(
          success: true,
          message: 'Student registered successfully!',
          minutiaeCount: apiResult.minutiaeCount,
        );
        _loading = false;
      });

      // Clear form on success
      _nameCtrl.clear();
      _rollCtrl.clear();
      _batchCtrl.clear();
      setState(() => _capturedImage = null);
    } catch (e) {
      setState(() {
        _result = _Result(success: false, message: e.toString());
        _loading = false;
      });
    }
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: AppTheme.error,
      ),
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
        title: const Text('REGISTER STUDENT'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1:N badge
            _sectionBadge('1-TO-N REGISTRATION', AppTheme.primary),
            const SizedBox(height: 20),

            // Form fields
            _field(
              controller: _nameCtrl,
              label: 'Student Name',
              hint: 'e.g. Priya Sharma',
              icon: Icons.person_outline,
            ),
            const SizedBox(height: 12),
            _field(
              controller: _rollCtrl,
              label: 'Roll Number',
              hint: 'e.g. 2021A1CS001',
              icon: Icons.badge_outlined,
            ),
            const SizedBox(height: 12),
            _field(
              controller: _batchCtrl,
              label: 'Batch / Class',
              hint: 'e.g. SEA, CSEB',
              icon: Icons.group_outlined,
            ),
            const SizedBox(height: 24),

            // Fingerprint capture
            _sectionLabel('FINGERPRINT CAPTURE'),
            const SizedBox(height: 10),
            FingerprintCameraWidget(
              onImageCaptured: (file) {
                setState(() {
                  _capturedImage = file;
                  _result = null;
                });
              },
              disabled: _loading,
            ),
            const SizedBox(height: 24),

            // Result card
            if (_result != null) _buildResultCard(_result!),
            if (_result != null) const SizedBox(height: 16),

            // Submit button
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _loading ? null : _register,
                child: _loading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Text('REGISTER STUDENT'),
              ),
            ),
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

  Widget _sectionLabel(String label) {
    return Text(
      label,
      style: GoogleFonts.spaceGrotesk(
        color: AppTheme.textSecondary,
        fontSize: 10,
        fontWeight: FontWeight.w600,
        letterSpacing: 2,
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
  }) {
    return TextField(
      controller: controller,
      style: GoogleFonts.spaceGrotesk(color: AppTheme.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, color: AppTheme.textMuted, size: 18),
      ),
    );
  }

  Widget _buildResultCard(_Result result) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: result.success
            ? AppTheme.success.withOpacity(0.1)
            : AppTheme.error.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: result.success
              ? AppTheme.success.withOpacity(0.4)
              : AppTheme.error.withOpacity(0.4),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(
                result.success ? Icons.check_circle_outline : Icons.error_outline,
                color: result.success ? AppTheme.success : AppTheme.error,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  result.message,
                  style: GoogleFonts.spaceGrotesk(
                    color: result.success ? AppTheme.success : AppTheme.error,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (result.success && result.minutiaeCount != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                _StatChip(
                    label: 'MINUTIAE', value: '${result.minutiaeCount}'),
                const SizedBox(width: 8),
                _StatChip(label: 'STORAGE', value: 'FIREBASE + SQL'),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Result {
  final bool success;
  final String message;
  final int? minutiaeCount;

  const _Result({
    required this.success,
    required this.message,
    this.minutiaeCount,
  });
}

class _StatChip extends StatelessWidget {
  final String label;
  final String value;

  const _StatChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: GoogleFonts.spaceGrotesk(
              color: AppTheme.textMuted,
              fontSize: 9,
              letterSpacing: 1,
            ),
          ),
          Text(
            value,
            style: GoogleFonts.spaceGrotesk(
              color: AppTheme.textPrimary,
              fontSize: 9,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}
