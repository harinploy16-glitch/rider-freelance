import 'package:latlong2/latlong.dart';

enum StopStatus { pending, delivered, failed, deferred }

enum StopPriority { normal, first, last }

class DeliveryClient {
  DeliveryClient({
    required this.id,
    required this.name,
    required this.colorValue,
  });

  final String id;
  String name;
  int colorValue;

  static const List<int> presetColorValues = [
    0xFF0284C7, // Sky Blue
    0xFFEA580C, // Deep Orange
    0xFF7C3AED, // Violet
    0xFFDB2777, // Pink
    0xFF059669, // Emerald
    0xFFD97706, // Amber
    0xFFDC2626, // Red
    0xFF4F46E5, // Indigo
  ];

  static List<DeliveryClient> defaultClients() => [
        DeliveryClient(
          id: 'client_1',
          name: 'ลูกค้าเจ้าที่ 1',
          colorValue: presetColorValues[0],
        ),
        DeliveryClient(
          id: 'client_2',
          name: 'ลูกค้าเจ้าที่ 2',
          colorValue: presetColorValues[1],
        ),
      ];

  DeliveryClient copyWith({
    String? id,
    String? name,
    int? colorValue,
  }) {
    return DeliveryClient(
      id: id ?? this.id,
      name: name ?? this.name,
      colorValue: colorValue ?? this.colorValue,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'colorValue': colorValue,
      };

  factory DeliveryClient.fromJson(Map<String, dynamic> json) => DeliveryClient(
        id: json['id'] as String,
        name: json['name'] as String? ?? 'ลูกค้า',
        colorValue:
            (json['colorValue'] as num?)?.toInt() ?? presetColorValues[0],
      );
}

class DeliveryStop {
  DeliveryStop({
    required this.id,
    required this.address,
    this.clientId = '',
    this.customerName = '',
    this.phone = '',
    this.codAmount = 0,
    this.note = '',
    this.lat,
    this.lng,
    this.status = StopStatus.pending,
    this.priority = StopPriority.normal,
    this.photoPath = '',
    this.completedAt,
    this.etaMinutes,
    this.legDistanceKm,
  });

  final String id;
  String clientId;
  String address;
  String customerName;
  String phone;
  double codAmount;
  String note;
  double? lat;
  double? lng;
  StopStatus status;
  StopPriority priority;
  String photoPath;
  DateTime? completedAt;
  int? etaMinutes;
  double? legDistanceKm;

  LatLng? get point => lat == null || lng == null ? null : LatLng(lat!, lng!);

  String get displayTitle {
    if (customerName.trim().isNotEmpty) return customerName.trim();
    if (address.trim().isNotEmpty) return address.trim();
    if (point != null) {
      return 'พิกัด ${lat!.toStringAsFixed(4)}, ${lng!.toStringAsFixed(4)}';
    }
    return 'จุดส่งใหม่';
  }

  DeliveryStop copyWith({
    String? id,
    String? clientId,
    String? address,
    String? customerName,
    String? phone,
    double? codAmount,
    String? note,
    double? lat,
    double? lng,
    StopStatus? status,
    StopPriority? priority,
    String? photoPath,
    DateTime? completedAt,
    int? etaMinutes,
    double? legDistanceKm,
  }) {
    return DeliveryStop(
      id: id ?? this.id,
      clientId: clientId ?? this.clientId,
      address: address ?? this.address,
      customerName: customerName ?? this.customerName,
      phone: phone ?? this.phone,
      codAmount: codAmount ?? this.codAmount,
      note: note ?? this.note,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      photoPath: photoPath ?? this.photoPath,
      completedAt: completedAt ?? this.completedAt,
      etaMinutes: etaMinutes ?? this.etaMinutes,
      legDistanceKm: legDistanceKm ?? this.legDistanceKm,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'clientId': clientId,
        'address': address,
        'customerName': customerName,
        'phone': phone,
        'codAmount': codAmount,
        'note': note,
        'lat': lat,
        'lng': lng,
        'status': status.name,
        'priority': priority.name,
        'photoPath': photoPath,
        'completedAt': completedAt?.toIso8601String(),
        'etaMinutes': etaMinutes,
        'legDistanceKm': legDistanceKm,
      };

  factory DeliveryStop.fromJson(Map<String, dynamic> json) => DeliveryStop(
        id: json['id'] as String,
        clientId: json['clientId'] as String? ?? '',
        address: json['address'] as String? ?? '',
        customerName: json['customerName'] as String? ?? '',
        phone: json['phone'] as String? ?? '',
        codAmount: (json['codAmount'] as num?)?.toDouble() ?? 0,
        note: json['note'] as String? ?? '',
        lat: (json['lat'] as num?)?.toDouble(),
        lng: (json['lng'] as num?)?.toDouble(),
        status: StopStatus.values.firstWhere(
          (s) => s.name == json['status'],
          orElse: () => StopStatus.pending,
        ),
        priority: StopPriority.values.firstWhere(
          (p) => p.name == json['priority'],
          orElse: () => StopPriority.normal,
        ),
        photoPath: json['photoPath'] as String? ?? '',
        completedAt: json['completedAt'] != null
            ? DateTime.tryParse(json['completedAt'] as String)
            : null,
        etaMinutes: (json['etaMinutes'] as num?)?.toInt(),
        legDistanceKm: (json['legDistanceKm'] as num?)?.toDouble(),
      );
}

class DeliveryRound {
  DeliveryRound({
    required this.id,
    required this.finishedAt,
    required this.stops,
    required this.totalDistanceKm,
    this.clientId = '',
    this.clientName = '',
    this.clientNames = const {},
  });

  final String id;
  final DateTime finishedAt;
  final List<DeliveryStop> stops;
  final double totalDistanceKm;
  final String clientId;
  final String clientName;
  final Map<String, String> clientNames;

  int get totalCount => stops.length;
  int get deliveredCount =>
      stops.where((s) => s.status == StopStatus.delivered).length;
  int get failedCount =>
      stops.where((s) => s.status == StopStatus.failed).length;
  int get deferredCount =>
      stops.where((s) => s.status == StopStatus.deferred).length;
  double get codCollected => stops
      .where((s) => s.status == StopStatus.delivered)
      .fold(0.0, (sum, s) => sum + s.codAmount);

  /// Ordered list of distinct client IDs present in this round's stops.
  List<String> get clientIdsInRound {
    final seen = <String>{};
    final result = <String>[];
    for (final s in stops) {
      if (seen.add(s.clientId)) {
        result.add(s.clientId);
      }
    }
    return result;
  }

  List<DeliveryStop> stopsForClient(String cid) =>
      stops.where((s) => s.clientId == cid).toList();

  bool hasClient(String cid) => stops.any((s) => s.clientId == cid);

  int deliveredCountForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.delivered)
      .length;

  int failedCountForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.failed)
      .length;

  int deferredCountForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.deferred)
      .length;

  double codCollectedForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.delivered)
      .fold(0.0, (sum, s) => sum + s.codAmount);

  String resolveClientName(String cid, {Map<String, String>? fallbackNames}) {
    if (cid.isEmpty) return 'ไม่ระบุเจ้า';
    final fromSnapshot = clientNames[cid];
    if (fromSnapshot != null && fromSnapshot.isNotEmpty) return fromSnapshot;
    final fromFallback = fallbackNames?[cid];
    if (fromFallback != null && fromFallback.isNotEmpty) return fromFallback;
    if (cid == clientId && clientName.isNotEmpty) return clientName;
    return 'ลูกค้า';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'finishedAt': finishedAt.toIso8601String(),
        'totalDistanceKm': totalDistanceKm,
        'clientId': clientId,
        'clientName': clientName,
        'clientNames': clientNames,
        'stops': stops.map((s) => s.toJson()).toList(),
      };

  factory DeliveryRound.fromJson(Map<String, dynamic> json) {
    final rawNames = json['clientNames'];
    final namesMap = <String, String>{};
    if (rawNames is Map) {
      for (final e in rawNames.entries) {
        namesMap[e.key.toString()] = e.value.toString();
      }
    }
    return DeliveryRound(
      id: json['id'] as String,
      finishedAt: DateTime.tryParse(json['finishedAt'] as String? ?? '') ??
          DateTime.now(),
      totalDistanceKm: (json['totalDistanceKm'] as num?)?.toDouble() ?? 0,
      clientId: json['clientId'] as String? ?? '',
      clientName: json['clientName'] as String? ?? '',
      clientNames: namesMap,
      stops: (json['stops'] as List? ?? [])
          .map(
              (e) => DeliveryStop.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
    );
  }
}
