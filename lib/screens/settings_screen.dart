import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _urlCtrl = TextEditingController();
  bool _checking = false;
  _HealthStatus? _healthStatus;

  @override
  void initState() {
    super.initState();
    _loadSavedUrl();
  }

  Future<void> _loadSavedUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('server_url') ?? ApiService.baseUrl;
    _urlCtrl.text = saved;
    ApiService.setBaseUrl(saved);
  }

  Future<void> _saveUrl() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', url);
    ApiService.setBaseUrl(url);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Server URL saved'),
          backgroundColor: AppTheme.success,
        ),
      );
    }
  }

  Future<void> _checkHealth() async {
    setState(() {
      _checking = true;
      _healthStatus = null;
    });

    try {
      final data = await ApiService.healthCheck();
      setState(() {
        _healthStatus = _HealthStatus(
          ok: data['status'] == 'ok',
          modelsLoaded: List<String>.from(data['models_loaded'] ?? []),
          device: data['device'] as String?,
          minutiaeAvailable: data['minutiae_available'] == true,
        );
        _checking = false;
      });
    } catch (e) {
      setState(() {
        _healthStatus = _HealthStatus(
          ok: false,
          modelsLoaded: [],
          error: e.toString(),
        );
        _checking = false;
      });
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
        title: const Text('SETTINGS'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHeader('FLASK SERVER'),
            const SizedBox(height: 12),

            TextField(
              controller: _urlCtrl,
              style: GoogleFonts.spaceGrotesk(color: AppTheme.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Server Base URL',
                hintText: 'http://192.168.1.x:5001',
                prefixIcon: Icon(Icons.dns_outlined,
                    color: AppTheme.textMuted, size: 18),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Android emulator: http://10.0.2.2:5001\n'
              'iOS simulator: http://localhost:5001\n'
              'Physical device: http://<your-PC-IP>:5001',
              style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textMuted,
                fontSize: 10,
                height: 1.7,
              ),
            ),
            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: _saveUrl,
                    child: const Text('SAVE URL'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    onPressed: _checking ? null : _checkHealth,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.primary,
                      side: const BorderSide(color: AppTheme.border),
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: _checking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              color: AppTheme.primary,
                              strokeWidth: 2,
                            ),
                          )
                        : Text(
                            'CHECK HEALTH',
                            style: GoogleFonts.spaceGrotesk(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.5,
                            ),
                          ),
                  ),
                ),
              ],
            ),

            if (_healthStatus != null) ...[
              const SizedBox(height: 16),
              _buildHealthCard(_healthStatus!),
            ],

            const SizedBox(height: 32),
            _sectionHeader('FIREBASE'),
            const SizedBox(height: 12),

            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow('Storage', 'Cloud Firestore + Firebase Storage'),
                  const SizedBox(height: 8),
                  _InfoRow('Students', 'Collection: students'),
                  const SizedBox(height: 8),
                  _InfoRow('Attendance', 'Collection: attendance'),
                  const SizedBox(height: 12),
                  Text(
                    'Configure via google-services.json (Android) and GoogleService-Info.plist (iOS). '
                    'See the Firebase console to set up your project.',
                    style: GoogleFonts.spaceGrotesk(
                      color: AppTheme.textMuted,
                      fontSize: 10,
                      height: 1.6,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),
            _sectionHeader('ABOUT'),
            const SizedBox(height: 12),

            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow('App Version', '1.0.0'),
                  const SizedBox(height: 8),
                  _InfoRow('Frontend', 'Flutter (cross-platform)'),
                  const SizedBox(height: 8),
                  _InfoRow('Backend', 'Flask + PyTorch + YOLO'),
                  const SizedBox(height: 8),
                  _InfoRow('Storage', 'Firebase Firestore'),
                  const SizedBox(height: 8),
                  _InfoRow('Pipeline', 'YOLO → U²Net → ZeroDCE → MinutiaeNet'),
                  const SizedBox(height: 8),
                  _InfoRow('Matching', '1:N (MCC) + 1:1 (Local)'),
                ],
              ),
            ),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _sectionHeader(String label) {
    return Text(
      label,
      style: GoogleFonts.syne(
        color: AppTheme.textPrimary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 2,
      ),
    );
  }

  Widget _buildHealthCard(_HealthStatus status) {
    final color = status.ok ? AppTheme.success : AppTheme.error;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                status.ok ? Icons.check_circle_outline : Icons.error_outline,
                color: color,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                status.ok ? 'Server Online' : 'Server Unreachable',
                style: GoogleFonts.syne(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (status.error != null) ...[
            const SizedBox(height: 8),
            Text(
              status.error!,
              style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textSecondary,
                fontSize: 10,
              ),
            ),
          ],
          if (status.ok) ...[
            const SizedBox(height: 10),
            _InfoRow('Device', status.device ?? '—'),
            const SizedBox(height: 5),
            _InfoRow(
                'Minutiae Model', status.minutiaeAvailable! ? 'Loaded ✓' : 'Not loaded'),
            const SizedBox(height: 5),
            _InfoRow('Models', status.modelsLoaded.join(', ')),
          ],
        ],
      ),
    );
  }
}

class _HealthStatus {
  final bool ok;
  final List<String> modelsLoaded;
  final String? device;
  final bool? minutiaeAvailable;
  final String? error;

  const _HealthStatus({
    required this.ok,
    required this.modelsLoaded,
    this.device,
    this.minutiaeAvailable,
    this.error,
  });
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label: ',
            style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textSecondary, fontSize: 11)),
        Expanded(
          child: Text(value,
              style: GoogleFonts.spaceGrotesk(
                  color: AppTheme.textPrimary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }
}
