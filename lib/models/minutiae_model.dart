class MinutiaePoint {
  final int x;
  final int y;
  final double direction;
  final String type; // 'RIG' or 'BIF'
  final double confidence;

  const MinutiaePoint({
    required this.x,
    required this.y,
    required this.direction,
    required this.type,
    required this.confidence,
  });

  factory MinutiaePoint.fromJson(Map<String, dynamic> json) => MinutiaePoint(
        x: (json['x'] as num).toInt(),
        y: (json['y'] as num).toInt(),
        direction: (json['direction'] as num).toDouble(),
        type: json['type'] as String,
        confidence: (json['confidence'] as num).toDouble(),
      );

  Map<String, dynamic> toJson() => {
        'x': x,
        'y': y,
        'direction': direction,
        'type': type,
        'confidence': confidence,
      };
}
