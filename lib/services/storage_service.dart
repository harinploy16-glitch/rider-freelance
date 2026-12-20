import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/delivery_models.dart';

class PersistedAppState {
  PersistedAppState({
    required this.stops,
    required this.history,
    required this.vehicle,
    required this.returnToDepot,
    required this.depotAddress,
    required this.themeMode,
    required this.clients,
    this.activeClientId = '',
    this.start,
    this.depot,
  });

  final List<DeliveryStop> stops;
  final List<DeliveryRound> history;
  final String vehicle;
  final bool returnToDepot;
  final String depotAddress;
  final ThemeMode themeMode;
  final List<DeliveryClient> clients;
  final String activeClientId;
  final LatLng? start;
  final LatLng? depot;
}

class StorageService {
  static const _stateKey = 'delivery_navigator_state_v5';
  static const _v4Key = 'delivery_navigator_state_v4';
  static const _legacyKey = 'delivery_navigator_state_v2';

  static Future<PersistedAppState?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_stateKey) ??
          prefs.getString(_v4Key) ??
          prefs.getString(_legacyKey);
      if (raw == null || raw.isEmpty) return null;

      final data = jsonDecode(raw) as Map<String, dynamic>;
      final stops = (data['stops'] as List? ?? [])
          .map(
              (e) => DeliveryStop.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final history = (data['history'] as List? ?? [])
          .map((e) =>
              DeliveryRound.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final parsedClients = (data['clients'] as List? ?? [])
          .map((e) =>
              DeliveryClient.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      final clients = parsedClients.isNotEmpty
          ? parsedClients
          : DeliveryClient.defaultClients();

      final rawActiveClientId = data['activeClientId'] as String? ?? '';
      final activeClientId = rawActiveClientId.isNotEmpty &&
              clients.any((c) => c.id == rawActiveClientId)
          ? rawActiveClientId
          : '';

      LatLng? parsePt(dynamic v) {
        if (v is List && v.length == 2) {
          return LatLng((v[0] as num).toDouble(), (v[1] as num).toDouble());
        }
        return null;
      }

      final themeName = data['themeMode'] as String?;
      final themeMode = ThemeMode.values.firstWhere(
        (m) => m.name == themeName,
        orElse: () => ThemeMode.system,
      );

      return PersistedAppState(
        stops: stops,
        history: history,
        vehicle: data['vehicle'] as String? ?? 'motorcycle',
        returnToDepot: data['returnToDepot'] == true,
        depotAddress: data['depotAddress'] as String? ?? '',
        themeMode: themeMode,
        clients: clients,
        activeClientId: activeClientId,
        start: parsePt(data['start']),
        depot: parsePt(data['depot']),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(PersistedAppState state) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _stateKey,
        jsonEncode({
          'stops': state.stops.map((s) => s.toJson()).toList(),
          'history': state.history.map((r) => r.toJson()).toList(),
          'clients': state.clients.map((c) => c.toJson()).toList(),
          'activeClientId': state.activeClientId,
          'vehicle': state.vehicle,
          'returnToDepot': state.returnToDepot,
          'depotAddress': state.depotAddress,
          'themeMode': state.themeMode.name,
          'start': state.start == null
              ? null
              : [state.start!.latitude, state.start!.longitude],
          'depot': state.depot == null
              ? null
              : [state.depot!.latitude, state.depot!.longitude],
        }),
      );
    } catch (_) {}
  }
}
