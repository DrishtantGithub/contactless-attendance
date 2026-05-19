import 'package:go_router/go_router.dart';
import 'screens/home_screen.dart';
import 'screens/register_screen.dart';
import 'screens/attendance_screen.dart';
import 'screens/verify_screen.dart';
import 'screens/debug_screen.dart';
import 'screens/settings_screen.dart';

final appRouter = GoRouter(
  initialLocation: '/',
  routes: [
    GoRoute(path: '/', builder: (_, __) => const HomeScreen()),
    GoRoute(path: '/register', builder: (_, __) => const RegisterScreen()),
    GoRoute(path: '/attendance', builder: (_, __) => const AttendanceScreen()),
    GoRoute(path: '/verify', builder: (_, __) => const VerifyScreen()),
    GoRoute(path: '/debug', builder: (_, __) => const DebugScreen()),
    GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
  ],
);
