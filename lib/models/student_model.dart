class Student {
  final String id;
  final String name;
  final String roll;
  final String batch;
  final List<Map<String, dynamic>> minutiae;
  final String? imageUrl;
  final DateTime? registeredAt;

  const Student({
    required this.id,
    required this.name,
    required this.roll,
    required this.batch,
    required this.minutiae,
    this.imageUrl,
    this.registeredAt,
  });

  factory Student.fromMap(Map<String, dynamic> map) => Student(
        id: map['id'] as String,
        name: map['name'] as String,
        roll: map['roll'] as String,
        batch: map['batch'] as String,
        minutiae: List<Map<String, dynamic>>.from(map['minutiae'] ?? []),
        imageUrl: map['image_url'] as String?,
        registeredAt: map['registered_at'] != null
            ? (map['registered_at'] as dynamic).toDate()
            : null,
      );
}
