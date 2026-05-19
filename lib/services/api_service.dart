import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import '../models/minutiae_model.dart';
import '../models/student_model.dart';

class ApiService {
  static String baseUrl = 'http://10.139.247.162:5001'; // Android emulator → localhost
  // Use 'http://localhost:5001' for iOS simulator
  // Change to your actual server IP for physical device, e.g. 'http://192.168.1.x:5001'

  static final Dio _dio = Dio(BaseOptions(
    baseUrl: baseUrl,
    connectTimeout: const Duration(seconds: 30),
    receiveTimeout: const Duration(seconds: 60),
  ));

  // ─── Health Check ───────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> healthCheck() async {
    try {
      final response = await _dio.get('/health');
      return response.data;
    } catch (e) {
      throw ApiException('Server unreachable: ${e.toString()}');
    }
  }

  // ─── Register Student (1-to-N) ──────────────────────────────────────────────

  static Future<RegisterResult> registerStudent({
    required String name,
    required String roll,
    required String batch,
    required File imageFile,
  }) async {
    try {
      final formData = FormData.fromMap({
        'name': name,
        'roll': roll,
        'batch': batch,
        'image': await MultipartFile.fromFile(
          imageFile.path,
          filename: 'fingerprint.jpg',
        ),
      });

      final response = await _dio.post('/register_student', data: formData);
      return RegisterResult.fromJson(response.data);
    } on DioException catch (e) {
      throw ApiException(_parseDioError(e));
    }
  }

  // ─── Mark Attendance (1-to-N) ───────────────────────────────────────────────

  static Future<AttendanceResult> markAttendance({
    required String batch,
    required File imageFile,
  }) async {
    try {
      final formData = FormData.fromMap({
        'batch': batch,
        'image': await MultipartFile.fromFile(
          imageFile.path,
          filename: 'fingerprint.jpg',
        ),
      });

      final response = await _dio.post('/mark_attendance', data: formData);
      return AttendanceResult.fromJson(response.data);
    } on DioException catch (e) {
      throw ApiException(_parseDioError(e));
    }
  }

  // ─── Verify 1-to-1 (NEW: match against specific UID) ────────────────────────

  // static Future<VerifyOneToOneResult> verifyOneToOne({
  //   required String uid,
  //   required File imageFile,
  // }) async {
  //   try {
  //     final formData = FormData.fromMap({
  //       'uid': uid,
  //       'image': await MultipartFile.fromFile(
  //         imageFile.path,
  //         filename: 'fingerprint.jpg',
  //       ),
  //     });

  //     final response = await _dio.post('/verify_one_to_one', data: formData);
  //     return VerifyOneToOneResult.fromJson(response.data);
  //   } on DioException catch (e) {
  //     throw ApiException(_parseDioError(e));
  //   }
  // }

  static Future<VerifyOneToOneResult> verifyOneToOne({
    required String uid,
    required String batch,
    required File imageFile,
  }) async {
    try {
      final formData = FormData.fromMap({
        'uid': uid,
        'batch': batch,
        'image': await MultipartFile.fromFile(
          imageFile.path,
          filename: 'fingerprint.jpg',
        ),
      });
      final response = await _dio.post('/verify_one_to_one', data: formData);
      return VerifyOneToOneResult.fromJson(response.data);
    } on DioException catch (e) {
      throw ApiException(_parseDioError(e));
    }
  }

  // ─── Process (extract minutiae only) ────────────────────────────────────────

  static Future<ProcessResult> processFingerprint({
    required File imageFile,
    double threshold = 0.3,
    int nmsSize = 5,
  }) async {
    try {
      final formData = FormData.fromMap({
        'threshold': threshold.toString(),
        'nms_size': nmsSize.toString(),
        'image': await MultipartFile.fromFile(
          imageFile.path,
          filename: 'fingerprint.jpg',
        ),
      });

      final response = await _dio.post('/process', data: formData);
      return ProcessResult.fromJson(response.data);
    } on DioException catch (e) {
      throw ApiException(_parseDioError(e));
    }
  }

  // ─── Debug Match (GET last match debug data) ─────────────────────────────────

  static Future<Map<String, dynamic>?> getDebugMatch() async {
    try {
      final response = await _dio.get('/match');
      if (response.data['success'] == true) {
        return response.data['debug'];
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ─── Utils ──────────────────────────────────────────────────────────────────

  static String _parseDioError(DioException e) {
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Request timed out. Server may be processing.';
    }
    if (e.response?.data is Map) {
      return e.response?.data['error'] ??
          e.response?.data['message'] ??
          e.message ??
          'Unknown error';
    }
    return e.message ?? 'Network error';
  }

  static void setBaseUrl(String url) {
    baseUrl = url;
    _dio.options.baseUrl = url;
  }
}

class ApiException implements Exception {
  final String message;
  const ApiException(this.message);

  @override
  String toString() => message;
}

// ─── Result Models ──────────────────────────────────────────────────────────

class RegisterResult {
  final bool success;
  final int minutiaeCount;
  final String? error;

  const RegisterResult({
    required this.success,
    required this.minutiaeCount,
    this.error,
  });

  factory RegisterResult.fromJson(Map<String, dynamic> json) => RegisterResult(
        success: json['success'] ?? false,
        minutiaeCount: json['minutiae_count'] ?? 0,
        error: json['error'] ?? json['message'],
      );
}

class AttendanceResult {
  final bool success;
  final String? name;
  final String? roll;
  final double? confidence;
  final String? message;

  const AttendanceResult({
    required this.success,
    this.name,
    this.roll,
    this.confidence,
    this.message,
  });

  factory AttendanceResult.fromJson(Map<String, dynamic> json) =>
      AttendanceResult(
        success: json['success'] ?? false,
        name: json['name'],
        roll: json['roll'],
        confidence: (json['confidence'] as num?)?.toDouble(),
        message: json['message'],
      );
}

class VerifyOneToOneResult {
  final bool success;
  final double? confidence;
  final bool? matched;
  final String? name;
  final String? roll;
  final String? message;

  const VerifyOneToOneResult({
    required this.success,
    this.confidence,
    this.matched,
    this.name,
    this.roll,
    this.message,
  });

  factory VerifyOneToOneResult.fromJson(Map<String, dynamic> json) =>
      VerifyOneToOneResult(
        success: json['success'] ?? false,
        confidence: (json['confidence'] as num?)?.toDouble(),
        matched: json['matched'],
        name: json['name'],
        roll: json['roll'],
        message: json['message'],
      );
}

class ProcessResult {
  final bool success;
  final double detectionConfidence;
  final Map<String, dynamic> statistics;
  final List<Map<String, dynamic>> minutiae;

  const ProcessResult({
    required this.success,
    required this.detectionConfidence,
    required this.statistics,
    required this.minutiae,
  });

  factory ProcessResult.fromJson(Map<String, dynamic> json) => ProcessResult(
        success: json['success'] ?? false,
        detectionConfidence:
            (json['detection_confidence'] as num?)?.toDouble() ?? 0.0,
        statistics: Map<String, dynamic>.from(json['statistics'] ?? {}),
        minutiae: List<Map<String, dynamic>>.from(json['minutiae'] ?? []),
      );
}
