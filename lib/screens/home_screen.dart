import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 24),
                // Header
                Text(
                  'ATTENDANCE\nSYSTEM',
                  style: GoogleFonts.syne(
                    color: AppTheme.textPrimary,
                    fontSize: 27,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Fingerprint biometric identification',
                  style: GoogleFonts.spaceGrotesk(
                    color: AppTheme.textSecondary,
                    fontSize: 13,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 40),
            
                // Cards
                  Column(
                    children: [
                      _NavCard(
                        icon: Icons.person_add_outlined,
                        title: 'REGISTER STUDENT',
                        subtitle: 'Enroll fingerprint + save to Firebase',
                        tag: '1:N',
                        onTap: () => context.go('/register'),
                      ),
                      // const SizedBox(height: 16),
                      // _NavCard(
                      //   icon: Icons.how_to_reg_outlined,
                      //   title: 'MARK ATTENDANCE',
                      //   subtitle: 'Match against batch, record attendance',
                      //   tag: '1:N',
                      //   onTap: () => context.go('/attendance'),
                      // ),
                      const SizedBox(height: 16),
                      _NavCard(
                        icon: Icons.verified_user_outlined,
                        title: 'VERIFY IDENTITY',
                        subtitle: 'Match against specific UID — 1-to-1 test',
                        tag: '1:1',
                        accent: AppTheme.warning,
                        onTap: () => context.go('/verify'),
                      ),
                      const SizedBox(height: 16),
                      // _NavCard(
                      //   icon: Icons.bug_report_outlined,
                      //   title: 'DEBUG MATCH',
                      //   subtitle: 'View preprocessing steps + minutiae overlay',
                      //   tag: 'DEV',
                      //   accent: AppTheme.error.withOpacity(0.8),
                      //   onTap: () => context.go('/debug'),
                      // ),
                      //const SizedBox(height: 16),
                      _NavCard(
                        icon: Icons.settings_outlined,
                        title: 'SETTINGS',
                        subtitle: 'Server URL, Firebase config',
                        tag: 'CFG',
                        accent: AppTheme.textSecondary,
                        onTap: () => context.go('/settings'),
                      ),
                    ],
                  ),
            
                // Version footer
                Center(
                  child: Text(
                    'v1.0 · Flutter + Firebase + Flask',
                    style: GoogleFonts.spaceGrotesk(
                      color: AppTheme.textMuted,
                      fontSize: 10,
                      letterSpacing: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NavCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String tag;
  final Color? accent;
  final VoidCallback onTap;

  const _NavCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.tag,
    required this.onTap,
    this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final color = accent ?? AppTheme.primary;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.border),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: color.withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: color.withOpacity(0.3)),
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.syne(
                      color: AppTheme.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.spaceGrotesk(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: color.withOpacity(0.5)),
                color: color.withOpacity(0.08),
              ),
              child: Text(
                tag,
                style: GoogleFonts.spaceGrotesk(
                  color: color,
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
