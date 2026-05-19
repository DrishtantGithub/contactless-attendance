// import 'dart:io';
// import 'package:flutter/material.dart';
// import 'package:go_router/go_router.dart';
// import 'package:google_fonts/google_fonts.dart';
// import '../theme/app_theme.dart';
// import '../widgets/fingerprint_camera_widget.dart';
// import '../services/api_service.dart';
// import '../services/firebase_service.dart';
// import '../models/student_model.dart';
// import 'dart:convert';
// import 'dart:math' as math;

// class VerifyScreen extends StatefulWidget {
//   const VerifyScreen({super.key});

//   @override
//   State<VerifyScreen> createState() => _VerifyScreenState();
// }

// class _VerifyScreenState extends State<VerifyScreen> {
//   final _uidCtrl = TextEditingController();
//   final _batchCtrl = TextEditingController();
//   bool _loading = false;
//   _VerifyResult? _result;
//   Student? _lookedUpStudent;
//   bool _lookingUpStudent = false;

//   @override
//   void dispose() {
//     _uidCtrl.dispose();
//     _batchCtrl.dispose();
//     super.dispose();
//   }

//   // Look up student preview when UID is entered
//   // Future<void> _lookupStudent() async {
//   //   final uid = _uidCtrl.text.trim();
//   //   if (uid.isEmpty) return;

//   //   setState(() => _lookingUpStudent = true);

//   //   try {
//   //     final data = await FirebaseService.getStudentByUid(uid);
//   //     if (data != null) {
//   //       setState(() => _lookedUpStudent = Student.fromMap(data));
//   //     } else {
//   //       setState(() => _lookedUpStudent = null);
//   //     }
//   //   } catch (_) {
//   //     setState(() => _lookedUpStudent = null);
//   //   } finally {
//   //     setState(() => _lookingUpStudent = false);
//   //   }
//   // }
//   Future<void> _lookupStudent() async {
//     final uid = _uidCtrl.text.trim();
//     final batch = _batchCtrl.text.trim();
//     if (uid.isEmpty || batch.isEmpty) return;

//     setState(() => _lookingUpStudent = true);
//     try {
//       final data = await FirebaseService.getStudentByUid(uid, batch: batch);
//       setState(() => _lookedUpStudent = data != null ? Student.fromMap(data) : null);
//     } catch (_) {
//       setState(() => _lookedUpStudent = null);
//     } finally {
//       setState(() => _lookingUpStudent = false);
//     }
//   }

//   // One-to-one verification
//   Future<void> _verify(File imageFile) async {
//     final uid = _uidCtrl.text.trim();
//     if (uid.isEmpty) {
//       _showError('Please enter a UID / Roll Number.');
//       return;
//     }

//     setState(() {
//       _loading = true;
//       _result = null;
//     });

//     try {
//       // Step 1: Fetch stored template from Firebase
//       final studentData = await FirebaseService.getStudentByUid(uid);
//       if (studentData == null) {
//         throw Exception('No student found with UID: $uid');
//       }

//       // Step 2: Process the captured fingerprint via Flask
//       final processed = await ApiService.processFingerprint(
//         imageFile: imageFile,
//       );

//       if (!processed.success) {
//         throw Exception('Fingerprint processing failed on server.');
//       }

//       // Step 3: 1:1 local matching using MCC-style cosine similarity
//       final storedMinutiae =
//           List<Map<String, dynamic>>.from(studentData['minutiae'] ?? []);
//       final inputMinutiae = processed.minutiae;

//       final score = _localMatchScore(inputMinutiae, storedMinutiae);
//       const threshold = 0.25;
//       final matched = score >= threshold;

//       setState(() {
//         _result = _VerifyResult(
//           matched: matched,
//           score: score,
//           threshold: threshold,
//           studentName: studentData['name'],
//           studentRoll: studentData['roll'],
//           inputCount: inputMinutiae.length,
//           storedCount: storedMinutiae.length,
//         );
//         _loading = false;
//       });
//     } catch (e) {
//       setState(() {
//         _result = _VerifyResult(
//           matched: false,
//           score: 0,
//           threshold: 0.25,
//           error: e.toString(),
//         );
//         _loading = false;
//       });
//     }
//   }

//   /// Simple local 1:1 match using Euclidean distance + angle threshold
//   /// Mirrors the Python match_templates() logic from matching.py
//   double _localMatchScore(
//     List<Map<String, dynamic>> t1,
//     List<Map<String, dynamic>> t2,
//   ) {
//     if (t1.isEmpty || t2.isEmpty) return 0.0;

//     const distThresh = 15.0;
//     const angleThreshDeg = 20.0;
//     const angleThreshRad = angleThreshDeg * math.pi / 180.0;

//     int matches = 0;

//     for (final m1 in t1) {
//       for (final m2 in t2) {
//         final dx = (m1['x'] as num) - (m2['x'] as num);
//         final dy = (m1['y'] as num) - (m2['y'] as num);
//         final dist = math.sqrt(dx * dx + dy * dy);
//         if (dist > distThresh) continue;

//         var angleDiff =
//             ((m1['direction'] as num) - (m2['direction'] as num)).abs();
//         if (angleDiff > math.pi) angleDiff = 2 * math.pi - angleDiff;

//         if (angleDiff < angleThreshRad) {
//           matches++;
//           break;
//         }
//       }
//     }

//     return matches / math.max(t1.length, 1);
//   }

//   void _showError(String msg) {
//     ScaffoldMessenger.of(context).showSnackBar(
//       SnackBar(content: Text(msg), backgroundColor: AppTheme.error),
//     );
//   }

//   @override
//   Widget build(BuildContext context) {
//     return Scaffold(
//       appBar: AppBar(
//         leading: IconButton(
//           icon: const Icon(Icons.arrow_back_ios_new, size: 16),
//           onPressed: () => context.go('/'),
//         ),
//         title: const Text('VERIFY IDENTITY'),
//       ),
//       body: SingleChildScrollView(
//         padding: const EdgeInsets.all(20),
//         child: Column(
//           crossAxisAlignment: CrossAxisAlignment.stretch,
//           children: [
//             // Badge
//             Row(
//               children: [
//                 _badge('1-TO-1 VERIFICATION', AppTheme.warning),
//                 const SizedBox(width: 8),
//                 _badge('TESTING MODE', AppTheme.textSecondary),
//               ],
//             ),
//             const SizedBox(height: 20),

//             // Info box
//             Container(
//               padding: const EdgeInsets.all(14),
//               decoration: BoxDecoration(
//                 color: AppTheme.warning.withOpacity(0.07),
//                 borderRadius: BorderRadius.circular(12),
//                 border: Border.all(color: AppTheme.warning.withOpacity(0.25)),
//               ),
//               child: Row(
//                 children: [
//                   Icon(Icons.info_outline,
//                       color: AppTheme.warning.withOpacity(0.8), size: 16),
//                   const SizedBox(width: 10),
//                   Expanded(
//                     child: Text(
//                       'Enter the UID/Roll number of the person to verify, then capture their fingerprint. '
//                       'Matching is done locally against the Firebase-stored template.',
//                       style: GoogleFonts.spaceGrotesk(
//                         color: AppTheme.textSecondary,
//                         fontSize: 11,
//                         height: 1.5,
//                       ),
//                     ),
//                   ),
//                 ],
//               ),
//             ),
//             const SizedBox(height: 24),

//             // UID input
//             Row(
//               children: [
//                 Expanded(
//                   child: TextField(
//                     controller: _uidCtrl,
//                     style: GoogleFonts.spaceGrotesk(color: AppTheme.textPrimary),
//                     decoration: InputDecoration(
//                       labelText: 'UID / Roll Number',
//                       hintText: 'e.g. 2021A1CS001',
//                       prefixIcon: const Icon(Icons.person_search_outlined,
//                           color: AppTheme.textMuted, size: 18),
//                     ),
//                     onSubmitted: (_) => _lookupStudent(),
//                   ),
//                 ),
//                 const SizedBox(width: 12),
//                 GestureDetector(
//                   onTap: _lookupStudent,
//                   child: Container(
//                     padding: const EdgeInsets.all(14),
//                     decoration: BoxDecoration(
//                       color: AppTheme.primary.withOpacity(0.15),
//                       borderRadius: BorderRadius.circular(12),
//                       border:
//                           Border.all(color: AppTheme.primary.withOpacity(0.4)),
//                     ),
//                     child: _lookingUpStudent
//                         ? const SizedBox(
//                             width: 18,
//                             height: 18,
//                             child: CircularProgressIndicator(
//                               color: AppTheme.primary,
//                               strokeWidth: 2,
//                             ),
//                           )
//                         : const Icon(Icons.search,
//                             color: AppTheme.primary, size: 20),
//                   ),
//                 ),
//               ],
//             ),

//             // Student preview card
//             if (_lookedUpStudent != null) ...[
//               const SizedBox(height: 12),
//               Container(
//                 padding: const EdgeInsets.all(14),
//                 decoration: BoxDecoration(
//                   color: AppTheme.surface,
//                   borderRadius: BorderRadius.circular(12),
//                   border: Border.all(color: AppTheme.primary.withOpacity(0.3)),
//                 ),
//                 child: Row(
//                   children: [
//                     const Icon(Icons.verified_user,
//                         color: AppTheme.primary, size: 18),
//                     const SizedBox(width: 10),
//                     Column(
//                       crossAxisAlignment: CrossAxisAlignment.start,
//                       children: [
//                         Text(
//                           _lookedUpStudent!.name,
//                           style: GoogleFonts.syne(
//                             color: AppTheme.textPrimary,
//                             fontSize: 13,
//                             fontWeight: FontWeight.w600,
//                           ),
//                         ),
//                         Text(
//                           '${_lookedUpStudent!.roll} · ${_lookedUpStudent!.batch} · '
//                           '${_lookedUpStudent!.minutiae.length} minutiae stored',
//                           style: GoogleFonts.spaceGrotesk(
//                             color: AppTheme.textSecondary,
//                             fontSize: 10,
//                           ),
//                         ),
//                       ],
//                     ),
//                   ],
//                 ),
//               ),
//             ],

//             const SizedBox(height: 24),

//             // Fingerprint capture
//             Text(
//               'CAPTURE FINGERPRINT',
//               style: GoogleFonts.spaceGrotesk(
//                 color: AppTheme.textSecondary,
//                 fontSize: 10,
//                 fontWeight: FontWeight.w600,
//                 letterSpacing: 2,
//               ),
//             ),
//             const SizedBox(height: 10),

//             FingerprintCameraWidget(
//               onImageCaptured: _verify,
//               disabled: _loading,
//             ),
//             const SizedBox(height: 20),

//             // Loading
//             if (_loading) _buildLoading(),

//             // Result
//             if (_result != null) _buildResultCard(_result!),
//             const SizedBox(height: 40),
//           ],
//         ),
//       ),
//     );
//   }

//   Widget _buildLoading() {
//     return Container(
//       padding: const EdgeInsets.all(20),
//       decoration: BoxDecoration(
//         color: AppTheme.surface,
//         borderRadius: BorderRadius.circular(12),
//         border: Border.all(color: AppTheme.border),
//       ),
//       child: Column(
//         children: [
//           const LinearProgressIndicator(
//             backgroundColor: AppTheme.border,
//             color: AppTheme.warning,
//           ),
//           const SizedBox(height: 12),
//           Text(
//             'Extracting & comparing minutiae...',
//             style: GoogleFonts.spaceGrotesk(
//               color: AppTheme.warning,
//               fontSize: 12,
//             ),
//           ),
//         ],
//       ),
//     );
//   }

//   Widget _buildResultCard(_VerifyResult result) {
//     if (result.error != null) {
//       return Container(
//         padding: const EdgeInsets.all(16),
//         decoration: BoxDecoration(
//           color: AppTheme.error.withOpacity(0.08),
//           borderRadius: BorderRadius.circular(12),
//           border: Border.all(color: AppTheme.error.withOpacity(0.35)),
//         ),
//         child: Text(
//           'Error: ${result.error}',
//           style: GoogleFonts.spaceGrotesk(
//               color: AppTheme.error, fontSize: 12),
//         ),
//       );
//     }

//     final color = result.matched! ? AppTheme.success : AppTheme.error;
//     final scorePct = (result.score! * 100).toStringAsFixed(1);

//     return Container(
//       padding: const EdgeInsets.all(20),
//       decoration: BoxDecoration(
//         color: color.withOpacity(0.08),
//         borderRadius: BorderRadius.circular(16),
//         border: Border.all(color: color.withOpacity(0.35)),
//       ),
//       child: Column(
//         crossAxisAlignment: CrossAxisAlignment.start,
//         children: [
//           Row(
//             children: [
//               Icon(
//                 result.matched!
//                     ? Icons.verified_outlined
//                     : Icons.cancel_outlined,
//                 color: color,
//                 size: 24,
//               ),
//               const SizedBox(width: 10),
//               Text(
//                 result.matched! ? 'IDENTITY VERIFIED' : 'IDENTITY MISMATCH',
//                 style: GoogleFonts.syne(
//                   color: color,
//                   fontSize: 14,
//                   fontWeight: FontWeight.w800,
//                   letterSpacing: 1,
//                 ),
//               ),
//             ],
//           ),
//           const SizedBox(height: 16),

//           // Score bar
//           Column(
//             crossAxisAlignment: CrossAxisAlignment.start,
//             children: [
//               Row(
//                 mainAxisAlignment: MainAxisAlignment.spaceBetween,
//                 children: [
//                   Text(
//                     'MATCH SCORE',
//                     style: GoogleFonts.spaceGrotesk(
//                       color: AppTheme.textSecondary,
//                       fontSize: 9,
//                       letterSpacing: 1.5,
//                     ),
//                   ),
//                   Text(
//                     '$scorePct%',
//                     style: GoogleFonts.syne(
//                       color: color,
//                       fontSize: 13,
//                       fontWeight: FontWeight.w700,
//                     ),
//                   ),
//                 ],
//               ),
//               const SizedBox(height: 6),
//               ClipRRect(
//                 borderRadius: BorderRadius.circular(4),
//                 child: LinearProgressIndicator(
//                   value: result.score!.clamp(0.0, 1.0),
//                   backgroundColor: AppTheme.border,
//                   color: color,
//                   minHeight: 6,
//                 ),
//               ),
//               const SizedBox(height: 4),
//               Text(
//                 'Threshold: ${(result.threshold! * 100).toStringAsFixed(0)}%',
//                 style: GoogleFonts.spaceGrotesk(
//                   color: AppTheme.textMuted,
//                   fontSize: 9,
//                   letterSpacing: 1,
//                 ),
//               ),
//             ],
//           ),

//           if (result.studentName != null) ...[
//             const SizedBox(height: 14),
//             const Divider(color: AppTheme.border),
//             const SizedBox(height: 10),
//             _Row('Name', result.studentName!),
//             const SizedBox(height: 5),
//             _Row('Roll', result.studentRoll ?? '—'),
//             const SizedBox(height: 5),
//             _Row('Input Minutiae', '${result.inputCount}'),
//             const SizedBox(height: 5),
//             _Row('Stored Minutiae', '${result.storedCount}'),
//           ],
//         ],
//       ),
//     );
//   }

//   Widget _Row(String label, String value) {
//     return Row(
//       children: [
//         Text(
//           '$label: ',
//           style: GoogleFonts.spaceGrotesk(
//               color: AppTheme.textSecondary, fontSize: 12),
//         ),
//         Text(
//           value,
//           style: GoogleFonts.spaceGrotesk(
//             color: AppTheme.textPrimary,
//             fontSize: 12,
//             fontWeight: FontWeight.w600,
//           ),
//         ),
//       ],
//     );
//   }

//   Widget _badge(String label, Color color) {
//     return Container(
//       padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
//       decoration: BoxDecoration(
//         color: color.withOpacity(0.1),
//         borderRadius: BorderRadius.circular(6),
//         border: Border.all(color: color.withOpacity(0.4)),
//       ),
//       child: Text(
//         label,
//         style: GoogleFonts.spaceGrotesk(
//           color: color,
//           fontSize: 9,
//           fontWeight: FontWeight.w700,
//           letterSpacing: 1.5,
//         ),
//       ),
//     );
//   }
// }

// class _VerifyResult {
//   final bool? matched;
//   final double? score;
//   final double? threshold;
//   final String? studentName;
//   final String? studentRoll;
//   final int? inputCount;
//   final int? storedCount;
//   final String? error;

//   const _VerifyResult({
//     this.matched,
//     this.score,
//     this.threshold,
//     this.studentName,
//     this.studentRoll,
//     this.inputCount,
//     this.storedCount,
//     this.error,
//   });
// }




import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../widgets/fingerprint_camera_widget.dart';
import '../services/api_service.dart';
import '../services/firebase_service.dart';
import '../models/student_model.dart';

class VerifyScreen extends StatefulWidget {
  const VerifyScreen({super.key});

  @override
  State<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends State<VerifyScreen> {
  final _uidCtrl = TextEditingController();
  final _batchCtrl = TextEditingController();
  bool _loading = false;
  _VerifyResult? _result;
  Student? _lookedUpStudent;
  bool _lookingUpStudent = false;

  @override
  void dispose() {
    _uidCtrl.dispose();
    _batchCtrl.dispose();
    super.dispose();
  }

  Future<void> _lookupStudent() async {
    final uid = _uidCtrl.text.trim();
    final batch = _batchCtrl.text.trim();
    if (uid.isEmpty || batch.isEmpty) return;

    setState(() => _lookingUpStudent = true);

    try {
      final data = await FirebaseService.getStudentByUid(uid, batch: batch);
      if (data != null) {
        setState(() => _lookedUpStudent = Student.fromMap(data));
      } else {
        setState(() => _lookedUpStudent = null);
      }
    } catch (_) {
      setState(() => _lookedUpStudent = null);
    } finally {
      setState(() => _lookingUpStudent = false);
    }
  }

  Future<void> _verify(File imageFile) async {
    final uid = _uidCtrl.text.trim();
    final batch = _batchCtrl.text.trim();

    if (uid.isEmpty) {
      _showError('Please enter a UID / Roll Number.');
      return;
    }
    if (batch.isEmpty) {
      _showError('Please enter a Batch.');
      return;
    }

    setState(() {
      _loading = true;
      _result = null;
    });

    try {
      // Use Flask backend with MCC matching (same algorithm as 1-to-N)
      final result = await ApiService.verifyOneToOne(
        uid: uid,
        batch: batch,
        imageFile: imageFile,
      );

      setState(() {
        _result = _VerifyResult(
          matched: result.matched ?? false,
          score: result.confidence ?? 0,
          threshold: 0.25,
          studentName: result.name,
          studentRoll: result.roll,
        );
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _result = _VerifyResult(
          matched: false,
          score: 0,
          threshold: 0.25,
          error: e.toString(),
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
        title: const Text('VERIFY IDENTITY'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Badge
            Row(
              children: [
                _badge('1-TO-1 VERIFICATION', AppTheme.warning),
                const SizedBox(width: 8),
                _badge('MCC MATCHING', AppTheme.textSecondary),
              ],
            ),
            const SizedBox(height: 20),

            // Info box
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.warning.withOpacity(0.07),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.warning.withOpacity(0.25)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline,
                      color: AppTheme.warning.withOpacity(0.8), size: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Enter the batch and UID/Roll number of the person to verify, '
                      'then capture their fingerprint. Matching uses the same MCC '
                      'algorithm as attendance marking.',
                      style: GoogleFonts.spaceGrotesk(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Batch input
            TextField(
              controller: _batchCtrl,
              style: GoogleFonts.spaceGrotesk(color: AppTheme.textPrimary),
              decoration: InputDecoration(
                labelText: 'Batch / Class',
                hintText: 'e.g. SEA, CSEB',
                prefixIcon: const Icon(Icons.group_outlined,
                    color: AppTheme.textMuted, size: 18),
              ),
            ),
            const SizedBox(height: 12),

            // UID input
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _uidCtrl,
                    style:
                        GoogleFonts.spaceGrotesk(color: AppTheme.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'UID / Roll Number',
                      hintText: 'e.g. 2021A1CS001',
                      prefixIcon: const Icon(Icons.person_search_outlined,
                          color: AppTheme.textMuted, size: 18),
                    ),
                    onSubmitted: (_) => _lookupStudent(),
                  ),
                ),
                const SizedBox(width: 12),
                GestureDetector(
                  onTap: _lookupStudent,
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: AppTheme.primary.withOpacity(0.4)),
                    ),
                    child: _lookingUpStudent
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              color: AppTheme.primary,
                              strokeWidth: 2,
                            ),
                          )
                        : const Icon(Icons.search,
                            color: AppTheme.primary, size: 20),
                  ),
                ),
              ],
            ),

            // Student preview card
            if (_lookedUpStudent != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border:
                      Border.all(color: AppTheme.primary.withOpacity(0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.verified_user,
                        color: AppTheme.primary, size: 18),
                    const SizedBox(width: 10),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _lookedUpStudent!.name,
                          style: GoogleFonts.syne(
                            color: AppTheme.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '${_lookedUpStudent!.roll} · ${_lookedUpStudent!.batch} · '
                          '${_lookedUpStudent!.minutiae.length} minutiae stored',
                          style: GoogleFonts.spaceGrotesk(
                            color: AppTheme.textSecondary,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 24),

            // Fingerprint capture
            Text(
              'CAPTURE FINGERPRINT',
              style: GoogleFonts.spaceGrotesk(
                color: AppTheme.textSecondary,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 10),

            FingerprintCameraWidget(
              onImageCaptured: _verify,
              disabled: _loading,
            ),
            const SizedBox(height: 20),

            // Loading
            if (_loading) _buildLoading(),

            // Result
            if (_result != null) _buildResultCard(_result!),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _buildLoading() {
    return Container(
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
            color: AppTheme.warning,
          ),
          const SizedBox(height: 12),
          Text(
            'Extracting & comparing minutiae...',
            style: GoogleFonts.spaceGrotesk(
              color: AppTheme.warning,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultCard(_VerifyResult result) {
    if (result.error != null) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.error.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.error.withOpacity(0.35)),
        ),
        child: Text(
          'Error: ${result.error}',
          style:
              GoogleFonts.spaceGrotesk(color: AppTheme.error, fontSize: 12),
        ),
      );
    }

    final color = result.matched! ? AppTheme.success : AppTheme.error;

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
                result.matched!
                    ? Icons.verified_outlined
                    : Icons.cancel_outlined,
                color: color,
                size: 24,
              ),
              const SizedBox(width: 10),
              Text(
                result.matched! ? 'IDENTITY VERIFIED' : 'IDENTITY MISMATCH',
                style: GoogleFonts.syne(
                  color: color,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
          if (result.studentName != null) ...[
            const SizedBox(height: 14),
            const Divider(color: AppTheme.border),
            const SizedBox(height: 10),
            _Row('Name', result.studentName!),
            const SizedBox(height: 5),
            _Row('Roll', result.studentRoll ?? '—'),
          ],
        ],
      ),
    );
  }

  Widget _Row(String label, String value) {
    return Row(
      children: [
        Text(
          '$label: ',
          style: GoogleFonts.spaceGrotesk(
              color: AppTheme.textSecondary, fontSize: 12),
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

  Widget _badge(String label, Color color) {
    return Container(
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
    );
  }
}

class _VerifyResult {
  final bool? matched;
  final double? score;
  final double? threshold;
  final String? studentName;
  final String? studentRoll;
  final String? error;

  const _VerifyResult({
    this.matched,
    this.score,
    this.threshold,
    this.studentName,
    this.studentRoll,
    this.error,
  });
}