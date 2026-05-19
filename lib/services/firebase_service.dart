import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'dart:io';

class FirebaseService {
  static final FirebaseFirestore _db = FirebaseFirestore.instance;
  static final FirebaseStorage _storage = FirebaseStorage.instance;

  // ─── Collections ─────────────────────────────────────────────────────────────
  static CollectionReference get _students => _db.collection('students');
  static CollectionReference get _attendance => _db.collection('attendance');

  // ─── Register Student ─────────────────────────────────────────────────────────

  static Future<void> saveStudentTemplate({
    required String name,
    required String roll,
    required String batch,
    required List<Map<String, dynamic>> minutiae,
    File? fingerprintImage,
  }) async {
    String? imageUrl;

    // Optionally upload image to Firebase Storage
    if (fingerprintImage != null) {
      try {
        final ref = _storage
            .ref()
            .child('fingerprints')
            .child(batch)
            .child('$roll.jpg');
        await ref.putFile(fingerprintImage);
        imageUrl = await ref.getDownloadURL();
      } catch (_) {
        // Image upload is optional; proceed without it
      }
    }

    await _students.doc('${batch}_$roll').set({
      'name': name,
      'roll': roll,
      'batch': batch,
      'minutiae': minutiae,
      'minutiae_count': minutiae.length,
      'image_url': imageUrl,
      'registered_at': FieldValue.serverTimestamp(),
      'updated_at': FieldValue.serverTimestamp(),
    });
  }

  // ─── Mark Attendance ─────────────────────────────────────────────────────────

  static Future<void> recordAttendance({
    required String studentId,
    required String name,
    required String roll,
    required String batch,
    required double confidence,
  }) async {
    final today = DateTime.now();
    final dateStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';

    await _attendance.add({
      'student_id': studentId,
      'name': name,
      'roll': roll,
      'batch': batch,
      'confidence': confidence,
      'date': dateStr,
      'timestamp': FieldValue.serverTimestamp(),
    });
  }

  // ─── Fetch Students by Batch ─────────────────────────────────────────────────

  static Future<List<Map<String, dynamic>>> getStudentsByBatch(
      String batch) async {
    final snapshot =
        await _students.where('batch', isEqualTo: batch).get();

    return snapshot.docs
        .map((doc) => {'id': doc.id, ...doc.data() as Map<String, dynamic>})
        .toList();
  }

  // ─── Fetch Student by UID (for 1:1 verification) ─────────────────────────────

  // static Future<Map<String, dynamic>?> getStudentByUid(String uid) async {
  //   // uid is the document ID = "batch_roll" or just roll/custom UID
  //   // Try direct doc lookup first
  //   final doc = await _students.doc(uid).get();
  //   if (doc.exists) {
  //     return {'id': doc.id, ...doc.data() as Map<String, dynamic>};
  //   }

  //   // Fallback: search by roll number
  //   final snapshot =
  //       await _students.where('roll', isEqualTo: uid).limit(1).get();

  //   if (snapshot.docs.isEmpty) return null;
  //   final d = snapshot.docs.first;
  //   return {'id': d.id, ...d.data() as Map<String, dynamic>};
  // }

  static Future<Map<String, dynamic>?> getStudentByUid(String uid, {String? batch}) async {
    // Try compound key first if batch provided
    if (batch != null && batch.isNotEmpty) {
      final doc = await _students.doc('${batch}_$uid').get();
      if (doc.exists) return {'id': doc.id, ...doc.data() as Map<String, dynamic>};
    }

    // Direct doc lookup
    final doc = await _students.doc(uid).get();
    if (doc.exists) return {'id': doc.id, ...doc.data() as Map<String, dynamic>};

    // Fallback: search by roll + batch
    Query query = _students.where('roll', isEqualTo: uid);
    if (batch != null && batch.isNotEmpty) {
      query = query.where('batch', isEqualTo: batch);
    }
    final snapshot = await query.limit(1).get();
    if (snapshot.docs.isEmpty) return null;
    final d = snapshot.docs.first;
    return {'id': d.id, ...d.data() as Map<String, dynamic>};
  }

  // ─── Attendance Records ───────────────────────────────────────────────────────

  static Future<bool> hasAttendanceToday(String studentId) async {
    final today = DateTime.now();
    final dateStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';

    final snapshot = await _attendance
        .where('student_id', isEqualTo: studentId)
        .where('date', isEqualTo: dateStr)
        .limit(1)
        .get();

    return snapshot.docs.isNotEmpty;
  }

  static Future<List<Map<String, dynamic>>> getAttendanceByBatch(
      String batch, String date) async {
    final snapshot = await _attendance
        .where('batch', isEqualTo: batch)
        .where('date', isEqualTo: date)
        .orderBy('timestamp', descending: true)
        .get();

    return snapshot.docs
        .map((doc) => {'id': doc.id, ...doc.data() as Map<String, dynamic>})
        .toList();
  }

  // ─── List All Batches ─────────────────────────────────────────────────────────

  static Stream<QuerySnapshot> watchStudents() {
    return _students.orderBy('registered_at', descending: true).snapshots();
  }
}
