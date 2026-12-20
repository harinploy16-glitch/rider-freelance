import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models/delivery_models.dart';
import 'screens/history_tab.dart';
import 'services/intent_bridge.dart';
import 'services/link_parser.dart';
import 'services/route_optimizer.dart';
import 'services/storage_service.dart';
import 'widgets/batch_order_sheet.dart';
import 'widgets/client_manager_sheet.dart';
import 'widgets/stop_editor_sheet.dart';

export 'models/delivery_models.dart';

void main() => runApp(const DeliveryNavigatorApp());

class DeliveryNavigatorApp extends StatefulWidget {
  const DeliveryNavigatorApp({super.key});

  @override
  State<DeliveryNavigatorApp> createState() => _DeliveryNavigatorAppState();
}

class _DeliveryNavigatorAppState extends State<DeliveryNavigatorApp> {
  ThemeMode _themeMode = ThemeMode.system;

  void _setThemeMode(ThemeMode mode) => setState(() => _themeMode = mode);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Delivery Navigator',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0E7490),
          brightness: Brightness.light,
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF10B981),
          brightness: Brightness.dark,
        ),
      ),
      home: DeliveryHomePage(
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
      ),
    );
  }
}

class DeliveryHomePage extends StatefulWidget {
  const DeliveryHomePage({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  @override
  State<DeliveryHomePage> createState() => _DeliveryHomePageState();
}

enum _PickTarget { none, newStop, editDraft, depot }

class _DeliveryHomePageState extends State<DeliveryHomePage> {
  final MapController _mapController = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _depotCtrl = TextEditingController();

  final List<DeliveryStop> _stops = [];
  final List<DeliveryRound> _history = [];
  final List<DeliveryClient> _clients = DeliveryClient.defaultClients();
  String _activeClientId = ''; // '' = รวมทุกเจ้า
  String _pinningClientId = 'client_1';

  List<LatLng> _roadPolyline = [];
  List<PlaceSearchHit> _searchHits = [];

  LatLng? _currentLoc;
  LatLng? _depot;
  bool _returnToDepot = false;
  String _vehicle = 'motorcycle';
  int _tab = 0;

  bool _busy = false;
  String _busyText = '';
  bool _usedRealRoads = false;
  double _totalDistKm = 0;
  int _totalDurationMin = 0;

  String _filter = 'all'; // all | pending | delivered | issue
  _PickTarget _pickTarget = _PickTarget.none;
  DeliveryStop? _pendingDraftStop;
  bool _pendingDraftIsEditing = false;

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  Future<void> _initApp() async {
    await _restore();
    IntentBridge.listen(_handleIncomingExternalText);
    _captureCurrentLocation(silent: true);
  }

  @override
  void dispose() {
    _mapController.dispose();
    _searchCtrl.dispose();
    _depotCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Client helpers
  // ---------------------------------------------------------------------------

  DeliveryClient? _clientById(String id) {
    if (id.isEmpty) return null;
    for (final c in _clients) {
      if (c.id == id) return c;
    }
    return null;
  }

  DeliveryClient? get _activeClient => _clientById(_activeClientId);

  String get _effectiveNewStopClientId {
    if (_activeClientId.isNotEmpty && _clientById(_activeClientId) != null) {
      return _activeClientId;
    }
    if (_pinningClientId.isNotEmpty && _clientById(_pinningClientId) != null) {
      return _pinningClientId;
    }
    if (_clients.isNotEmpty) return _clients.first.id;
    return '';
  }

  List<DeliveryStop> get _clientScopedStops {
    if (_activeClientId.isEmpty) return _stops;
    return _stops.where((s) => s.clientId == _activeClientId).toList();
  }

  int _countStopsForClient(String clientId) =>
      _stops.where((s) => s.clientId == clientId).length;

  void _selectActiveClient(String clientId) {
    setState(() {
      _activeClientId = clientId;
      if (clientId.isNotEmpty) {
        _pinningClientId = clientId;
      }
      _roadPolyline = [];
    });
    _recomputeFallbackSummary();
    _persist();
    if (_clientScopedStops.any((s) => s.point != null)) {
      _fitAllPoints();
    }
  }

  Future<void> _openClientManager() async {
    final counts = <String, int>{
      for (final c in _clients) c.id: _countStopsForClient(c.id),
    };
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ClientManagerSheet(
        clients: _clients,
        stopCountsByClient: counts,
        onChanged: (updated) {
          final validIds = updated.map((c) => c.id).toSet();
          setState(() {
            _clients
              ..clear()
              ..addAll(updated);
            if (_activeClientId.isNotEmpty &&
                !validIds.contains(_activeClientId)) {
              _activeClientId = '';
            }
            if (_pinningClientId.isNotEmpty &&
                !validIds.contains(_pinningClientId)) {
              _pinningClientId = _clients.isNotEmpty ? _clients.first.id : '';
            }
            for (final s in _stops) {
              if (s.clientId.isNotEmpty && !validIds.contains(s.clientId)) {
                s.clientId = '';
              }
            }
            _roadPolyline = [];
          });
          _recomputeFallbackSummary();
          _persist();
        },
      ),
    );
  }

  Future<void> _pickClientForStop(DeliveryStop stop) async {
    if (_clients.isEmpty) {
      await _openClientManager();
      return;
    }
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'ย้าย "${stop.displayTitle}" ไปเจ้าไหน?',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            ..._clients.map(
              (c) => ListTile(
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: Color(c.colorValue),
                  child: const Icon(Icons.storefront,
                      size: 14, color: Colors.white),
                ),
                title: Text(c.name),
                trailing: stop.clientId == c.id
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.pop(ctx, c.id),
              ),
            ),
            ListTile(
              leading: const CircleAvatar(
                radius: 14,
                backgroundColor: Colors.grey,
                child: Icon(Icons.help_outline, size: 14, color: Colors.white),
              ),
              title: const Text('ไม่ระบุเจ้า'),
              trailing: stop.clientId.isEmpty
                  ? const Icon(Icons.check, color: Colors.green)
                  : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      stop.clientId = chosen;
      _roadPolyline = [];
    });
    _recomputeFallbackSummary();
    await _persist();
    final newClient = _clientById(chosen);
    _toast(newClient != null
        ? 'ย้ายไป "${newClient.name}" แล้ว'
        : 'ตั้งเป็น "ไม่ระบุเจ้า" แล้ว');
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  Future<void> _restore() async {
    final loaded = await StorageService.load();
    if (loaded == null || !mounted) return;
    widget.onThemeModeChanged(loaded.themeMode);
    setState(() {
      _stops
        ..clear()
        ..addAll(loaded.stops);
      _history
        ..clear()
        ..addAll(loaded.history);
      _clients
        ..clear()
        ..addAll(loaded.clients);
      _activeClientId = loaded.activeClientId;
      _pinningClientId = loaded.activeClientId.isNotEmpty
          ? loaded.activeClientId
          : (_clients.isNotEmpty ? _clients.first.id : '');
      _vehicle = loaded.vehicle;
      _returnToDepot = loaded.returnToDepot;
      _currentLoc = loaded.start;
      _depot = loaded.depot;
      _depotCtrl.text = loaded.depotAddress;
    });
    _recomputeFallbackSummary();
  }

  Future<void> _persist() async {
    await StorageService.save(
      PersistedAppState(
        stops: _stops,
        history: _history,
        clients: _clients,
        activeClientId: _activeClientId,
        vehicle: _vehicle,
        returnToDepot: _returnToDepot,
        depotAddress: _depotCtrl.text.trim(),
        themeMode: widget.themeMode,
        start: _currentLoc,
        depot: _depot,
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  String _formatMoney(double v) {
    final whole = v.round().toString();
    return whole.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]},',
    );
  }

  // ---------------------------------------------------------------------------
  // Incoming Facebook / Messenger / Clipboard Links
  // ---------------------------------------------------------------------------

  Future<void> _handleIncomingExternalText(String rawText) async {
    if (!mounted) return;
    setState(() {
      _tab = 0;
      _busy = true;
      _busyText = 'กำลังแกะพิกัดและข้อมูลลูกค้า...';
    });

    try {
      final targetClientId = _effectiveNewStopClientId;
      final targetClientName = _clientById(targetClientId)?.name;

      final lines = rawText
          .split(RegExp(r'[\n\r]+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();

      // If multiple separate links/coords pasted at once -> batch add
      final urlMatches = RegExp(r'https?://', caseSensitive: false)
          .allMatches(rawText)
          .length;
      if (lines.length >= 2 && urlMatches >= 2) {
        var added = 0;
        for (final line in lines) {
          if (_stops.length >= 200) break;
          final parsed = await LinkParser.parseAsync(line);
          if (parsed.point != null) {
            _stops.add(
              DeliveryStop(
                id: 'st_${DateTime.now().microsecondsSinceEpoch}_$added',
                clientId: targetClientId,
                customerName: parsed.name,
                address: parsed.address,
                phone: parsed.phone,
                codAmount: parsed.codAmount,
                note: parsed.note,
                lat: parsed.point!.latitude,
                lng: parsed.point!.longitude,
              ),
            );
            added++;
          }
        }
        if (mounted) {
          setState(() {
            _busy = false;
            _busyText = '';
          });
        }
        _recomputeFallbackSummary();
        await _persist();
        _fitAllPoints();
        _toast(
          'เพิ่มพิกัดอัตโนมัติ $added จุด${targetClientName != null ? ' ($targetClientName)' : ''}แล้ว',
        );
        return;
      }

      // Single pin / chat message -> auto-save immediately if coords found (continuous workflow)
      final parsed = await LinkParser.parseAsync(rawText);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyText = '';
      });

      final draft = DeliveryStop(
        id: 'st_${DateTime.now().microsecondsSinceEpoch}',
        clientId: targetClientId,
        customerName: parsed.name,
        address: parsed.address,
        phone: parsed.phone,
        codAmount: parsed.codAmount,
        note: parsed.note,
        lat: parsed.point?.latitude,
        lng: parsed.point?.longitude,
      );

      if (draft.point != null) {
        if (_stops.length >= 200) {
          _toast('รอบนี้ครบ 200 จุดแล้ว');
          return;
        }
        setState(() {
          _stops.add(draft);
          _roadPolyline = [];
        });
        _recomputeFallbackSummary();
        await _persist();
        _moveMap(draft.point!, 15);
        _showQuickAddedSnack(draft, _clientScopedStops.length);
      } else {
        _toast('ไม่พบพิกัดในข้อความ สามารถแตะเลือกบนแผนที่ได้ครับ');
        await _openStopEditor(initial: draft, isEditing: false);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = '';
        });
      }
      _toast('แกะข้อมูลไม่สำเร็จ กรุณาลองอีกครั้ง');
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _toast('ไม่พบข้อความในคลิปบอร์ด — เปิดหน้าเพิ่มจุดให้ครับ');
      await _openStopEditor();
      return;
    }
    await _handleIncomingExternalText(text);
  }

  // ---------------------------------------------------------------------------
  // GPS & Map Helpers
  // ---------------------------------------------------------------------------

  void _moveMap(LatLng pt, double zoom) {
    try {
      _mapController.move(pt, zoom);
    } catch (_) {}
  }

  void _fitAllPoints() {
    final pts = <LatLng>[
      if (_currentLoc != null) _currentLoc!,
      if (_depot != null && _returnToDepot) _depot!,
      ..._clientScopedStops.where((s) => s.point != null).map((s) => s.point!),
    ];
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _moveMap(pts.first, 15);
      return;
    }
    try {
      final bounds = LatLngBounds.fromPoints(pts);
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: const EdgeInsets.fromLTRB(48, 130, 48, 330),
        ),
      );
    } catch (_) {}
  }

  Future<void> _captureCurrentLocation({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _busy = true;
        _busyText = 'กำลังจับตำแหน่ง GPS...';
      });
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (!silent) _toast('กรุณาเปิด GPS ของโทรศัพท์');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied && !silent) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!silent) _toast('ยังไม่ได้อนุญาตให้เข้าถึงตำแหน่ง GPS');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
      if (!mounted) return;
      setState(() => _currentLoc = LatLng(pos.latitude, pos.longitude));
      await _persist();
      if (!silent) {
        _moveMap(_currentLoc!, 15);
        _toast('อัปเดตตำแหน่งปัจจุบันแล้ว');
      }
    } catch (_) {
      if (!silent) _toast('ไม่สามารถจับตำแหน่ง GPS ได้ในขณะนี้');
    } finally {
      if (!silent && mounted) {
        setState(() {
          _busy = false;
          _busyText = '';
        });
      }
    }
  }

  Future<void> _searchPlaces() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() => _searchHits = []);
      return;
    }
    setState(() {
      _busy = true;
      _busyText = 'กำลังค้นหาสถานที่...';
    });
    final hits = await LinkParser.searchPlaces(q);
    if (!mounted) return;
    setState(() {
      _searchHits = hits;
      _busy = false;
      _busyText = '';
    });
    if (hits.isEmpty) {
      _toast('ไม่พบสถานที่ "$q" ลองพิมพ์ให้สั้นลงครับ');
    }
  }

  void _showQuickAddedSnack(DeliveryStop stop, int stopNumber,
      {bool showUndo = false}) {
    if (!mounted) return;
    final client = _clientById(stop.clientId);
    final clientSuffix = client != null ? ' [${client.name}]' : '';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
              'ปักหมุดจุดที่ $stopNumber$clientSuffix: ${stop.displayTitle}'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          action: showUndo
              ? SnackBarAction(
                  label: 'เลิกทำ',
                  onPressed: () {
                    setState(() {
                      _stops.removeWhere((s) => s.id == stop.id);
                      _roadPolyline = [];
                    });
                    _recomputeFallbackSummary();
                    _persist();
                  },
                )
              : SnackBarAction(
                  label: 'แก้ไข',
                  onPressed: () =>
                      _openStopEditor(initial: stop, isEditing: true),
                ),
        ),
      );
  }

  Future<void> _fillAddressInBackground(DeliveryStop stop) async {
    final pt = stop.point;
    if (pt == null) return;
    try {
      final marks = await placemarkFromCoordinates(
        pt.latitude,
        pt.longitude,
      ).timeout(const Duration(seconds: 5));
      if (marks.isEmpty || !mounted) return;
      final m = marks.first;
      final parts = <String?>[
        m.street,
        m.subLocality,
        m.locality,
        m.administrativeArea,
      ]
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
      if (parts.isEmpty) return;
      // Only update if user hasn't already edited the name/address manually
      if (stop.customerName.startsWith('จุดที่ ') ||
          stop.address.startsWith('พิกัด ')) {
        setState(() {
          stop.address = parts.join(' ');
          if (stop.customerName.startsWith('จุดที่ ')) {
            stop.customerName = parts.join(' ');
          }
        });
        await _persist();
      }
    } catch (_) {}
  }

  Future<void> _onMapTap(LatLng point) async {
    if (_searchHits.isNotEmpty) {
      setState(() => _searchHits = []);
    }
    if (_pickTarget == _PickTarget.none) return;

    final target = _pickTarget;

    if (target == _PickTarget.depot) {
      setState(() {
        _pickTarget = _PickTarget.none;
        _depot = point;
        _returnToDepot = true;
        _depotCtrl.text =
            'Depot (${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)})';
      });
      await _persist();
      _toast('บันทึกตำแหน่ง Depot จากแผนที่แล้ว');
      return;
    }

    if (target == _PickTarget.editDraft && _pendingDraftStop != null) {
      setState(() => _pickTarget = _PickTarget.none);
      final updated = _pendingDraftStop!.copyWith(
        lat: point.latitude,
        lng: point.longitude,
      );
      final wasEditing = _pendingDraftIsEditing;
      _pendingDraftStop = null;
      await _openStopEditor(initial: updated, isEditing: wasEditing);
      return;
    }

    // Continuous rapid pinning: drop pin immediately & stay in pin mode!
    if (_stops.length >= 200) {
      setState(() => _pickTarget = _PickTarget.none);
      _toast('รอบนี้ครบ 200 จุดแล้ว');
      return;
    }

    final targetClientId = _effectiveNewStopClientId;
    final nextNum = targetClientId.isNotEmpty
        ? _countStopsForClient(targetClientId) + 1
        : _stops.length + 1;
    final coordLabel =
        'พิกัด ${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    final stop = DeliveryStop(
      id: 'st_${DateTime.now().microsecondsSinceEpoch}',
      clientId: targetClientId,
      customerName: 'จุดที่ $nextNum',
      address: coordLabel,
      lat: point.latitude,
      lng: point.longitude,
    );

    setState(() {
      _stops.add(stop);
      _roadPolyline = [];
    });
    _recomputeFallbackSummary();
    await _persist();
    _showQuickAddedSnack(stop, _clientScopedStops.length, showUndo: true);
    _fillAddressInBackground(stop);
  }

  // ---------------------------------------------------------------------------
  // Stop CRUD & Route Optimization
  // ---------------------------------------------------------------------------

  Future<void> _openBatchOrderSheet() async {
    if (_stops.isEmpty) {
      _toast('กรุณามาร์กจุดบนแผนที่ก่อน แล้วค่อยวางหลายออเดอร์ครับ');
      return;
    }
    final mapped = await showModalBottomSheet<Map<String, ParsedBatchOrder>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => BatchOrderSheet(
        stops: _stops,
        clients: _clients,
        initialClientId: _activeClientId,
      ),
    );
    if (mapped == null || mapped.isEmpty || !mounted) return;

    setState(() {
      for (final s in _stops) {
        final order = mapped[s.id];
        if (order != null) {
          s.customerName = order.title;
          s.address = order.address;
          if (order.phone.isNotEmpty) s.phone = order.phone;
          s.codAmount = order.codAmount;
          if (order.note.isNotEmpty) s.note = order.note;
        }
      }
    });
    await _persist();
    _toast('อัปเดตข้อมูลลงหมุด ${mapped.length} จุดเรียบร้อยแล้ว!');
  }

  Future<void> _openStopEditor({
    DeliveryStop? initial,
    bool isEditing = false,
  }) async {
    final result = await showModalBottomSheet<StopEditorResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => StopEditorSheet(
        initialStop: initial,
        isEditing: isEditing,
        clients: _clients,
        defaultClientId: _effectiveNewStopClientId,
      ),
    );
    if (result == null || !mounted) return;

    if (result.requestMapPick) {
      setState(() {
        _pendingDraftStop = result.draftStop;
        _pendingDraftIsEditing = isEditing;
        _pickTarget = _PickTarget.editDraft;
        _tab = 0;
      });
      _toast('แตะตำแหน่งบนแผนที่เพื่อเลือกพิกัดได้เลยครับ');
      return;
    }

    if (result.deleted && initial != null) {
      setState(() {
        _stops.removeWhere((s) => s.id == initial.id);
        _roadPolyline = [];
      });
      _recomputeFallbackSummary();
      await _persist();
      _toast('ลบจุดส่งแล้ว');
      return;
    }

    if (result.stop != null) {
      setState(() {
        if (isEditing) {
          final idx = _stops.indexWhere((s) => s.id == result.stop!.id);
          if (idx != -1) _stops[idx] = result.stop!;
        } else {
          _stops.add(result.stop!);
        }
        _roadPolyline = [];
      });
      _recomputeFallbackSummary();
      await _persist();
      if (result.stop!.point != null) {
        _moveMap(result.stop!.point!, 14.5);
      }
      _toast(isEditing
          ? 'อัปเดตจุดส่งแล้ว'
          : 'เพิ่มจุด "${result.stop!.displayTitle}" แล้ว');
    }
  }

  void _recomputeFallbackSummary() {
    final active = _clientScopedStops
        .where((s) =>
            s.status != StopStatus.delivered &&
            s.status != StopStatus.failed &&
            s.point != null)
        .toList();
    if (active.isEmpty) {
      _totalDistKm = 0;
      _totalDurationMin = 0;
      return;
    }
    var dist = 0.0;
    var prev = _currentLoc ?? active.first.point!;
    for (final s in active) {
      final d = RouteOptimizer.haversineKm(prev, s.point!);
      dist += d;
      s.legDistanceKm ??= d;
      prev = s.point!;
    }
    if (_returnToDepot && _depot != null) {
      dist += RouteOptimizer.haversineKm(prev, _depot!);
    }
    _totalDistKm = dist;
    _totalDurationMin = (dist / (_vehicle == 'car' ? 24.0 : 30.0) * 60).round();
  }

  Future<void> _optimizeRoute() async {
    final scoped = _clientScopedStops;
    final active = scoped
        .where((s) =>
            s.status == StopStatus.pending || s.status == StopStatus.deferred)
        .toList();
    final finished = scoped
        .where((s) =>
            s.status == StopStatus.delivered || s.status == StopStatus.failed)
        .toList();

    if (active.isEmpty) {
      _toast('ไม่มีจุดที่รอจัดส่งครับ');
      return;
    }
    final missingPin = active.where((s) => s.point == null).length;
    if (missingPin > 0) {
      _toast('ยังมี $missingPin จุดที่ไม่มีพิกัด กรุณาแตะแก้ไขเพื่อปักหมุดก่อน');
      return;
    }

    setState(() {
      _busy = true;
      _busyText = 'กำลังคำนวณเส้นทางถนนจริง...';
    });

    if (_currentLoc == null) {
      await _captureCurrentLocation(silent: true);
    }
    final origin = _currentLoc ?? active.first.point!;

    final result = await RouteOptimizer.optimizeWithRealRoads(
      origin: origin,
      activeStops: active,
      depot: _depot,
      returnToDepot: _returnToDepot,
      vehicle: _vehicle,
    );

    if (!mounted) return;
    setState(() {
      if (_activeClientId.isEmpty) {
        _stops
          ..clear()
          ..addAll(result.orderedStops)
          ..addAll(finished);
      } else {
        final otherStops =
            _stops.where((s) => s.clientId != _activeClientId).toList();
        _stops
          ..clear()
          ..addAll(result.orderedStops)
          ..addAll(finished)
          ..addAll(otherStops);
      }
      _roadPolyline = result.roadPolyline;
      _totalDistKm = result.totalDistanceKm;
      _totalDurationMin = result.totalDurationMinutes;
      _usedRealRoads = result.usedRealRoads;
      _busy = false;
      _busyText = '';
    });

    await _persist();
    _fitAllPoints();
    final scopeLabel =
        _activeClient != null ? ' (${_activeClient!.name})' : '';
    _toast(
      result.usedRealRoads
          ? 'เรียงเส้นทางถนนจริง$scopeLabel แล้ว (${result.totalDistanceKm.toStringAsFixed(1)} กม. • ~${result.totalDurationMinutes} นาที)'
          : 'เรียงลำดับใกล้สุด$scopeLabel แล้ว (โหมดออฟไลน์ 2-Opt)',
    );
  }

  // ---------------------------------------------------------------------------
  // Navigation, Phone & Status Actions
  // ---------------------------------------------------------------------------

  Future<void> _navigateSingle(DeliveryStop? stop) async {
    final dest = stop?.point ?? (stop == null ? _depot : null);
    if (dest == null) {
      _toast('จุดหมายนี้ยังไม่มีพิกัด');
      return;
    }
    final mode = _vehicle == 'car' ? 'driving' : 'two-wheeler';
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${dest.latitude},${dest.longitude}'
      '&travelmode=$mode'
      '${_currentLoc != null ? '&origin=${_currentLoc!.latitude},${_currentLoc!.longitude}' : ''}',
    );
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _toast('ไม่สามารถเปิด Google Maps ได้');
    }
  }

  Future<void> _navigateMultiStop() async {
    final pending = _clientScopedStops
        .where((s) =>
            (s.status == StopStatus.pending ||
                s.status == StopStatus.deferred) &&
            s.point != null)
        .toList();
    if (pending.isEmpty) {
      _toast('ไม่มีจุดที่รอจัดส่งครับ');
      return;
    }

    final batch = pending.take(10).toList();
    if (pending.length > 10) {
      _toast('ส่ง 10 จุดแรกเข้า Google Maps (ข้อจำกัดสูงสุดของ Maps)');
    }

    final mode = _vehicle == 'car' ? 'driving' : 'two-wheeler';
    final dest = batch.last.point!;
    final waypoints = batch.length > 1
        ? batch
            .take(batch.length - 1)
            .map((s) => '${s.lat},${s.lng}')
            .join('|')
        : '';

    final params = <String, String>{
      'api': '1',
      'travelmode': mode,
      'destination': '${dest.latitude},${dest.longitude}',
      if (_currentLoc != null)
        'origin': '${_currentLoc!.latitude},${_currentLoc!.longitude}',
      if (waypoints.isNotEmpty) 'waypoints': waypoints,
    };
    final uri = Uri.https('www.google.com', '/maps/dir/', params);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _toast('ไม่สามารถเปิด Google Maps ได้');
    }
  }

  Future<void> _callPhone(String phone) async {
    final clean = phone.replaceAll(RegExp(r'[^\d+]'), '');
    if (clean.isEmpty) return;
    final uri = Uri(scheme: 'tel', path: clean);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _markDelivered(DeliveryStop stop,
      {bool withPhoto = false}) async {
    if (withPhoto) {
      try {
        final img = await ImagePicker().pickImage(
          source: ImageSource.camera,
          imageQuality: 75,
          maxWidth: 1280,
        );
        if (img != null) stop.photoPath = img.path;
      } catch (_) {}
    }
    setState(() {
      stop.status = StopStatus.delivered;
      stop.completedAt = DateTime.now();
    });
    _recomputeFallbackSummary();
    await _persist();

    final next = _nextPendingStop;
    if (next == null) {
      _toast('ส่งครบทุกจุดแล้ว! กดปิดรอบเพื่อบันทึกยอด COD ได้เลย');
    } else {
      _toast('ส่ง "${stop.displayTitle}" สำเร็จ • จุดถัดไป: ${next.displayTitle}');
    }
  }

  Future<void> _askFailReason(DeliveryStop stop) async {
    const reasons = [
      'ติดต่อไม่ได้ / ไม่รับสาย',
      'ลูกค้าไม่อยู่บ้าน',
      'เลื่อนวันรับสินค้า',
      'ที่อยู่ไม่ถูกต้อง',
      'ปฏิเสธรับสินค้า',
    ];
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'เลือกเหตุผลที่ส่งไม่สำเร็จ',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            ...reasons.map(
              (r) => ListTile(
                leading: const Icon(Icons.error_outline, color: Colors.red),
                title: Text(r),
                onTap: () => Navigator.pop(ctx, r),
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    setState(() {
      stop.status = StopStatus.failed;
      stop.note = stop.note.isEmpty ? chosen : '${stop.note} • $chosen';
    });
    _recomputeFallbackSummary();
    await _persist();
    _toast('บันทึกส่งไม่สำเร็จ: $chosen');
  }

  Future<void> _showStopMenu(DeliveryStop stop) async {
    final client = _clientById(stop.clientId);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      stop.displayTitle,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (client != null) ...[
                    const SizedBox(width: 8),
                    _buildClientBadge(client.id),
                  ],
                ],
              ),
              subtitle: Text(
                [
                  if (stop.phone.isNotEmpty) 'โทร: ${stop.phone}',
                  if (stop.codAmount > 0)
                    'COD: ฿${_formatMoney(stop.codAmount)}',
                  if (stop.note.isNotEmpty) stop.note,
                ].join(' • '),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_outlined, color: Colors.amber),
              title: const Text('เพิ่มรายละเอียด / แก้ไขข้อมูล (ชื่อ-เบอร์-COD)'),
              onTap: () {
                Navigator.pop(ctx);
                _openStopEditor(initial: stop, isEditing: true);
              },
            ),
            ListTile(
              leading: Icon(
                Icons.swap_horiz,
                color: client != null ? Color(client.colorValue) : Colors.teal,
              ),
              title: Text(
                client != null
                    ? 'เปลี่ยนเจ้า / ย้ายลูกค้า (ตอนนี้: ${client.name})'
                    : 'ระบุลูกค้า / เจ้าที่ใช้บริการ',
              ),
              onTap: () {
                Navigator.pop(ctx);
                _pickClientForStop(stop);
              },
            ),
            ListTile(
              leading: const Icon(Icons.navigation, color: Colors.blue),
              title: const Text('นำทางไปจุดนี้ (Google Maps)'),
              onTap: () {
                Navigator.pop(ctx);
                _navigateSingle(stop);
              },
            ),
            if (stop.phone.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.phone, color: Colors.green),
                title: Text('โทรหาลูกค้า (${stop.phone})'),
                onTap: () {
                  Navigator.pop(ctx);
                  _callPhone(stop.phone);
                },
              ),
            ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: const Text('ส่งสำเร็จแล้ว'),
              onTap: () {
                Navigator.pop(ctx);
                _markDelivered(stop);
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: Colors.teal),
              title: const Text('ถ่ายรูปหลักฐาน + ส่งสำเร็จ (POD)'),
              onTap: () {
                Navigator.pop(ctx);
                _markDelivered(stop, withPhoto: true);
              },
            ),
            ListTile(
              leading: const Icon(Icons.pause_circle, color: Colors.orange),
              title: const Text('พักไว้ / เลื่อนส่ง'),
              onTap: () async {
                Navigator.pop(ctx);
                setState(() => stop.status = StopStatus.deferred);
                await _persist();
              },
            ),
            ListTile(
              leading: const Icon(Icons.cancel, color: Colors.red),
              title: const Text('ส่งไม่สำเร็จ / โทรไม่ติด'),
              onTap: () {
                Navigator.pop(ctx);
                _askFailReason(stop);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _finishRound() async {
    final initialScoped = _clientScopedStops;
    if (initialScoped.isEmpty) return;

    // Distinct clients that actually have stops in _stops
    final presentClientIds = _stops.map((s) => s.clientId).toSet();
    final canPickScope =
        _activeClientId.isEmpty && presentClientIds.length > 1;
    var selectedScopeId = _activeClientId; // '' = all, or specific clientId

    final chosenScope = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final targetStops = selectedScopeId.isEmpty
              ? _stops
              : _stops.where((s) => s.clientId == selectedScopeId).toList();
          final delivered = targetStops
              .where((s) => s.status == StopStatus.delivered)
              .length;
          final cod = targetStops
              .where((s) => s.status == StopStatus.delivered)
              .fold<double>(0, (sum, s) => sum + s.codAmount);
          final targetClient = _clientById(selectedScopeId);

          // Per-client COD breakdown when closing all together
          final breakdownRows = <Widget>[];
          if (selectedScopeId.isEmpty && presentClientIds.length > 1) {
            for (final cid in _stops.map((s) => s.clientId).toSet()) {
              final c = _clientById(cid);
              final cStops = _stops.where((s) => s.clientId == cid).toList();
              final cDel = cStops
                  .where((s) => s.status == StopStatus.delivered)
                  .length;
              final cCod = cStops
                  .where((s) => s.status == StopStatus.delivered)
                  .fold<double>(0, (sum, s) => sum + s.codAmount);
              breakdownRows.add(
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 10,
                        color: c != null ? Color(c.colorValue) : Colors.grey,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${c?.name ?? 'ไม่ระบุเจ้า'} ($cDel/${cStops.length})',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      Text(
                        '฿${_formatMoney(cCod)}',
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              );
            }
          }

          return AlertDialog(
            title: Text(
              targetClient != null
                  ? 'ปิดรอบ "${targetClient.name}"?'
                  : 'ปิดรอบวิ่ง & บันทึกประวัติ?',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (canPickScope) ...[
                    const Text(
                      'เลือกขอบเขตที่จะปิดรอบ:',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          label: Text('รวมทุกเจ้า (${_stops.length})',
                              style: const TextStyle(fontSize: 12)),
                          selected: selectedScopeId.isEmpty,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setDialogState(() => selectedScopeId = ''),
                        ),
                        ..._clients
                            .where((c) => presentClientIds.contains(c.id))
                            .map((c) {
                          final cnt = _countStopsForClient(c.id);
                          return ChoiceChip(
                            avatar: Icon(Icons.circle,
                                size: 10, color: Color(c.colorValue)),
                            label: Text('${c.name} ($cnt)',
                                style: const TextStyle(fontSize: 12)),
                            selected: selectedScopeId == c.id,
                            selectedColor: Color(c.colorValue).withAlpha(45),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) =>
                                setDialogState(() => selectedScopeId = c.id),
                          );
                        }),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  Text(
                    'ส่งสำเร็จ $delivered/${targetStops.length} จุด\n'
                    'ยอด COD ที่เก็บได้: ฿${_formatMoney(cod)}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (breakdownRows.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    const Divider(height: 12),
                    const Text(
                      'แยกยอดตามเจ้า:',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey),
                    ),
                    ...breakdownRows,
                  ],
                  const SizedBox(height: 10),
                  Text(
                    targetClient != null
                        ? 'จะบันทึกและเคลียร์เฉพาะรายการของ "${targetClient.name}" (ออเดอร์ของเจ้าอื่นจะยังคงอยู่ครับ)'
                        : 'รายการทั้งหมดจะถูกเก็บไว้ในแท็บ "ประวัติ & ยอด COD" และสามารถแชร์สรุปยอดแยกเจ้าได้ครับ',
                    style: const TextStyle(fontSize: 12.5, color: Colors.grey),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('ยกเลิก'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, selectedScopeId),
                child: Text(
                  targetClient != null
                      ? 'ปิดรอบ ${targetClient.name}'
                      : 'ปิดรอบเลย',
                ),
              ),
            ],
          );
        },
      ),
    );
    if (chosenScope == null) return;

    final closingStops = chosenScope.isEmpty
        ? _stops.map((s) => s.copyWith()).toList()
        : _stops
            .where((s) => s.clientId == chosenScope)
            .map((s) => s.copyWith())
            .toList();
    if (closingStops.isEmpty) return;

    final closingClient = _clientById(chosenScope);
    final nameSnapshot = <String, String>{};
    for (final s in closingStops) {
      if (s.clientId.isNotEmpty) {
        final c = _clientById(s.clientId);
        if (c != null) nameSnapshot[c.id] = c.name;
      }
    }

    final round = DeliveryRound(
      id: 'rd_${DateTime.now().millisecondsSinceEpoch}',
      finishedAt: DateTime.now(),
      stops: closingStops,
      totalDistanceKm: chosenScope == _activeClientId ? _totalDistKm : 0,
      clientId: chosenScope,
      clientName: closingClient?.name ?? '',
      clientNames: nameSnapshot,
    );

    setState(() {
      _history.insert(0, round);
      if (chosenScope.isEmpty) {
        _stops.clear();
      } else {
        _stops.removeWhere((s) => s.clientId == chosenScope);
      }
      _roadPolyline = [];
      _tab = 1;
    });
    _recomputeFallbackSummary();
    await _persist();
    _toast(
      closingClient != null
          ? 'ปิดรอบ "${closingClient.name}" และบันทึกยอด COD แล้ว'
          : 'บันทึกประวัติรอบวิ่งเรียบร้อยแล้ว',
    );
  }

  // ---------------------------------------------------------------------------
  // Computed getters (scoped to active client or all clients)
  // ---------------------------------------------------------------------------

  DeliveryStop? get _nextPendingStop {
    final scoped = _clientScopedStops;
    for (final s in scoped) {
      if (s.status == StopStatus.pending) return s;
    }
    for (final s in scoped) {
      if (s.status == StopStatus.deferred) return s;
    }
    return null;
  }

  int get _deliveredCount =>
      _clientScopedStops.where((s) => s.status == StopStatus.delivered).length;
  double get _codTotal =>
      _clientScopedStops.fold(0, (sum, s) => sum + s.codAmount);
  double get _codCollected => _clientScopedStops
      .where((s) => s.status == StopStatus.delivered)
      .fold(0, (sum, s) => sum + s.codAmount);

  List<DeliveryStop> get _filteredStops {
    final scoped = _clientScopedStops;
    return switch (_filter) {
      'pending' => scoped.where((s) => s.status == StopStatus.pending).toList(),
      'delivered' =>
        scoped.where((s) => s.status == StopStatus.delivered).toList(),
      'issue' => scoped
          .where((s) =>
              s.status == StopStatus.failed || s.status == StopStatus.deferred)
          .toList(),
      _ => scoped,
    };
  }

  Color _statusColor(StopStatus s) => switch (s) {
        StopStatus.pending => Colors.blue,
        StopStatus.delivered => Colors.green,
        StopStatus.deferred => Colors.orange,
        StopStatus.failed => Colors.red,
      };

  String _statusLabel(StopStatus s) => switch (s) {
        StopStatus.pending => 'รอส่ง',
        StopStatus.delivered => 'ส่งแล้ว',
        StopStatus.deferred => 'พักไว้',
        StopStatus.failed => 'ไม่สำเร็จ',
      };

  Widget _buildClientBadge(String clientId, {bool compact = false}) {
    final client = _clientById(clientId);
    final color = client != null ? Color(client.colorValue) : Colors.grey;
    final label = client?.name ?? 'ไม่ระบุเจ้า';
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 1.5 : 2.5,
      ),
      decoration: BoxDecoration(
        color: color.withAlpha(34),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withAlpha(130), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: compact ? 7 : 8,
            height: compact ? 7 : 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 10.5 : 11.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Map Layers
  // ---------------------------------------------------------------------------

  List<Marker> _buildMarkers() {
    final markers = <Marker>[];
    if (_currentLoc != null) {
      markers.add(
        Marker(
          point: _currentLoc!,
          width: 26,
          height: 26,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.lightBlue,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: const [
                BoxShadow(color: Colors.black38, blurRadius: 6),
              ],
            ),
          ),
        ),
      );
    }
    if (_depot != null && _returnToDepot) {
      markers.add(
        Marker(
          point: _depot!,
          width: 36,
          height: 36,
          child: const Icon(Icons.flag_circle, color: Colors.teal, size: 34),
        ),
      );
    }
    final scoped = _clientScopedStops;
    for (var i = 0; i < scoped.length; i++) {
      final stop = scoped[i];
      if (stop.point == null) continue;
      final client = _clientById(stop.clientId);
      final baseColor = client != null
          ? Color(client.colorValue)
          : _statusColor(stop.status);
      final pinColor = stop.status == StopStatus.delivered
          ? baseColor.withAlpha(185)
          : baseColor;

      IconData? statusOverlayIcon;
      Color? statusOverlayBg;
      if (stop.status == StopStatus.delivered) {
        statusOverlayIcon = Icons.check;
        statusOverlayBg = Colors.green;
      } else if (stop.status == StopStatus.failed) {
        statusOverlayIcon = Icons.close;
        statusOverlayBg = Colors.red;
      } else if (stop.status == StopStatus.deferred) {
        statusOverlayIcon = Icons.pause;
        statusOverlayBg = Colors.orange;
      }

      markers.add(
        Marker(
          point: stop.point!,
          width: 42,
          height: 42,
          child: GestureDetector(
            onTap: () => _showStopMenu(stop),
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: pinColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2.5),
                    boxShadow: const [
                      BoxShadow(color: Colors.black38, blurRadius: 5),
                    ],
                  ),
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (statusOverlayIcon != null && statusOverlayBg != null)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: statusOverlayBg,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: Icon(
                        statusOverlayIcon,
                        size: 10,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return markers;
  }

  List<Polyline> _buildPolylines() {
    final activeColor = _activeClient != null
        ? Color(_activeClient!.colorValue)
        : (_usedRealRoads ? Colors.blueAccent : Colors.cyan);
    if (_roadPolyline.length >= 2) {
      return [
        Polyline(
          points: _roadPolyline,
          color: activeColor,
          strokeWidth: 4.5,
        ),
      ];
    }
    final pts = <LatLng>[
      if (_currentLoc != null) _currentLoc!,
      ..._clientScopedStops
          .where((s) =>
              (s.status == StopStatus.pending ||
                  s.status == StopStatus.deferred) &&
              s.point != null)
          .map((s) => s.point!),
      if (_returnToDepot && _depot != null) _depot!,
    ];
    if (pts.length < 2) return [];
    return [
      Polyline(
        points: pts,
        color: (_activeClient != null
                ? Color(_activeClient!.colorValue)
                : Colors.blue)
            .withAlpha(170),
        strokeWidth: 3.5,
      ),
    ];
  }

  // ---------------------------------------------------------------------------
  // Build UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          _buildMapAndQueueTab(),
          HistoryTab(
            history: _history,
            clients: _clients,
            onReopenUnfinished: (unfinishedStops) {
              final pending = unfinishedStops
                  .map((s) => s.copyWith(
                        id: 'st_${DateTime.now().microsecondsSinceEpoch}_${s.id}',
                        status: StopStatus.pending,
                      ))
                  .toList();
              if (pending.isEmpty) return;
              setState(() {
                _stops.addAll(pending);
                _tab = 0;
              });
              _recomputeFallbackSummary();
              _persist();
              _toast('ดึง ${pending.length} จุดค้างส่งกลับมาในรอบใหม่แล้ว');
            },
            onDeleteRound: (id) {
              setState(() => _history.removeWhere((r) => r.id == id));
              _persist();
            },
            onClearAll: () {
              setState(() => _history.clear());
              _persist();
            },
          ),
          _buildSettingsTab(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (v) => setState(() => _tab = v),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.map_outlined),
            selectedIcon: const Icon(Icons.map),
            label: 'รอบส่ง (${_stops.length})',
          ),
          const NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: 'ประวัติ/COD',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'ตั้งค่า',
          ),
        ],
      ),
    );
  }

  Widget _buildMapAndQueueTab() {
    final cs = Theme.of(context).colorScheme;
    final scopedStops = _clientScopedStops;
    final nextStop = _nextPendingStop;
    final activeClient = _activeClient;
    final pinningClient = _clientById(_effectiveNewStopClientId);

    // Build per-client breakdown pills when viewing All Clients and >1 client has stops
    final activeClientIdsInStops = _stops.map((s) => s.clientId).toSet();
    final showPerClientBreakdown =
        _activeClientId.isEmpty && activeClientIdsInStops.length > 1;

    return Stack(
      children: [
        // 1. Fullscreen OpenStreetMap
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: _currentLoc ?? const LatLng(13.7563, 100.5018),
            initialZoom: 12,
            onTap: (_, pt) => _onMapTap(pt),
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.delivery_navigator',
            ),
            PolylineLayer(polylines: _buildPolylines()),
            MarkerLayer(markers: _buildMarkers()),
          ],
        ),

        // 2. Top Search + Paste FB Bar
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Material(
                  elevation: 4,
                  borderRadius: BorderRadius.circular(14),
                  color: cs.surface,
                  child: Row(
                    children: [
                      const SizedBox(width: 12),
                      const Icon(Icons.search, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          textInputAction: TextInputAction.search,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _searchPlaces(),
                          decoration: const InputDecoration(
                            hintText: 'ค้นหาสถานที่ในไทย...',
                            border: InputBorder.none,
                            isDense: true,
                          ),
                        ),
                      ),
                      if (_searchCtrl.text.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchHits = []);
                          },
                        ),
                      IconButton(
                        icon: const Icon(Icons.search),
                        tooltip: 'ค้นหา',
                        onPressed: _searchPlaces,
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: FilledButton.tonalIcon(
                          onPressed: _pasteFromClipboard,
                          icon: const Icon(Icons.content_paste, size: 16),
                          label: const Text('วาง FB'),
                        ),
                      ),
                    ],
                  ),
                ),

                if (_searchHits.isNotEmpty)
                  Card(
                    margin: const EdgeInsets.only(top: 6),
                    elevation: 6,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: _searchHits.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final h = _searchHits[i];
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.place_outlined),
                            title: Text(h.title,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(h.subtitle,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () {
                              if (_stops.length >= 200) {
                                _toast('รอบนี้ครบ 200 จุดแล้ว');
                                return;
                              }
                              final stop = DeliveryStop(
                                id: 'st_${DateTime.now().microsecondsSinceEpoch}',
                                clientId: _effectiveNewStopClientId,
                                customerName: h.title,
                                address: '${h.title} ${h.subtitle}'.trim(),
                                lat: h.point.latitude,
                                lng: h.point.longitude,
                              );
                              setState(() {
                                _searchHits = [];
                                _stops.add(stop);
                                _roadPolyline = [];
                              });
                              _searchCtrl.clear();
                              _recomputeFallbackSummary();
                              _persist();
                              _moveMap(h.point, 15.5);
                              _showQuickAddedSnack(
                                  stop, _clientScopedStops.length);
                            },
                          );
                        },
                      ),
                    ),
                  ),

                if (_pickTarget != _PickTarget.none)
                  Card(
                    margin: const EdgeInsets.only(top: 8),
                    color: cs.primaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.touch_app),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _pickTarget == _PickTarget.depot
                                      ? 'แตะแผนที่เพื่อตั้งจุด Depot'
                                      : _pickTarget == _PickTarget.editDraft
                                          ? 'แตะแผนที่เพื่อเลือกพิกัดใหม่'
                                          : 'โหมดปักหมุด (${pinningClient?.name ?? 'ทั่วไป'}: ${_countStopsForClient(_effectiveNewStopClientId)} จุด)',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                ),
                              ),
                              FilledButton.tonal(
                                onPressed: () => setState(
                                    () => _pickTarget = _PickTarget.none),
                                child: Text(
                                  _pickTarget == _PickTarget.newStop
                                      ? 'เสร็จ'
                                      : 'ยกเลิก',
                                ),
                              ),
                            ],
                          ),
                          if (_pickTarget == _PickTarget.newStop &&
                              _clients.length > 1) ...[
                            const SizedBox(height: 6),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: _clients.map((c) {
                                  final selected =
                                      _effectiveNewStopClientId == c.id;
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      avatar: Icon(
                                        Icons.circle,
                                        size: 10,
                                        color: Color(c.colorValue),
                                      ),
                                      label: Text(
                                        '${c.name} (${_countStopsForClient(c.id)})',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      selected: selected,
                                      selectedColor:
                                          Color(c.colorValue).withAlpha(55),
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (_) {
                                        setState(() {
                                          _pinningClientId = c.id;
                                          if (_activeClientId.isNotEmpty) {
                                            _activeClientId = c.id;
                                            _roadPolyline = [];
                                          }
                                        });
                                        _recomputeFallbackSummary();
                                        _persist();
                                      },
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                if (_busy)
                  Card(
                    margin: const EdgeInsets.only(top: 8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_busyText)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        // 3. Floating Map Controls (Right Side)
        Positioned(
          right: 12,
          top: 132,
          child: Column(
            children: [
              FloatingActionButton.small(
                heroTag: 'pick_pin',
                tooltip: 'แตะแผนที่เพื่อปักหมุด',
                backgroundColor: _pickTarget == _PickTarget.newStop
                    ? cs.primary
                    : cs.surface,
                foregroundColor: _pickTarget == _PickTarget.newStop
                    ? cs.onPrimary
                    : cs.onSurface,
                onPressed: () => setState(() {
                  _pickTarget = _pickTarget == _PickTarget.newStop
                      ? _PickTarget.none
                      : _PickTarget.newStop;
                }),
                child: const Icon(Icons.add_location_alt),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'fit_all',
                tooltip: 'ซูมให้เห็นทุกจุด',
                backgroundColor: cs.surface,
                foregroundColor: cs.onSurface,
                onPressed: _fitAllPoints,
                child: const Icon(Icons.fit_screen),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'my_gps',
                tooltip: 'ตำแหน่งปัจจุบัน',
                backgroundColor: cs.surface,
                foregroundColor: cs.onSurface,
                onPressed: () => _captureCurrentLocation(silent: false),
                child: const Icon(Icons.my_location),
              ),
            ],
          ),
        ),

        // 4. Draggable Bottom Queue Sheet (Easy One-Handed Flow)
        DraggableScrollableSheet(
          initialChildSize: 0.48,
          minChildSize: 0.22,
          maxChildSize: 0.88,
          builder: (ctx, scrollCtrl) {
            final visibleStops = _filteredStops;
            return Container(
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(22)),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black26,
                    blurRadius: 14,
                    offset: Offset(0, -3),
                  ),
                ],
              ),
              child: CustomScrollView(
                controller: scrollCtrl,
                slivers: [
                  // Drag handle + Client Switcher + Summary + Action Bar + Next Stop Hero
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.grey.withAlpha(110),
                                borderRadius: BorderRadius.circular(99),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Client / Sender Switcher Strip
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                ChoiceChip(
                                  label: Text(
                                    'รวมทุกเจ้า (${_stops.length})',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  selected: _activeClientId.isEmpty,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => _selectActiveClient(''),
                                ),
                                ..._clients.map((c) {
                                  final cnt = _countStopsForClient(c.id);
                                  final selected = _activeClientId == c.id;
                                  final cColor = Color(c.colorValue);
                                  return Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: ChoiceChip(
                                      avatar: Icon(
                                        Icons.circle,
                                        size: 11,
                                        color: cColor,
                                      ),
                                      label: Text(
                                        '${c.name} ($cnt)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: selected
                                              ? FontWeight.bold
                                              : FontWeight.w600,
                                        ),
                                      ),
                                      selected: selected,
                                      selectedColor: cColor.withAlpha(48),
                                      side: selected
                                          ? BorderSide(
                                              color: cColor, width: 1.4)
                                          : null,
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (_) =>
                                          _selectActiveClient(c.id),
                                    ),
                                  );
                                }),
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: ActionChip(
                                    avatar: const Icon(Icons.tune, size: 15),
                                    label: const Text(
                                      'จัดการเจ้า',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _openClientManager,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Compact Stats Strip
                          Row(
                            children: [
                              _miniStat(
                                'ส่งแล้ว',
                                '$_deliveredCount/${scopedStops.length}',
                                activeClient != null
                                    ? Color(activeClient.colorValue)
                                        .withAlpha(38)
                                    : cs.primaryContainer,
                              ),
                              const SizedBox(width: 6),
                              _miniStat(
                                activeClient != null
                                    ? 'COD (${activeClient.name})'
                                    : 'COD เก็บได้',
                                '฿${_formatMoney(_codCollected)} / ${_formatMoney(_codTotal)}',
                                Colors.amber.withAlpha(45),
                              ),
                              const SizedBox(width: 6),
                              _miniStat(
                                'ระยะ/เวลา',
                                '${_totalDistKm.toStringAsFixed(1)} กม. • ${_totalDurationMin}น.',
                                cs.secondaryContainer,
                              ),
                            ],
                          ),

                          // Per-client COD quick breakdown when viewing All Clients
                          if (showPerClientBreakdown) ...[
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  ..._clients
                                      .where((c) => activeClientIdsInStops
                                          .contains(c.id))
                                      .map((c) {
                                    final cStops = _stops
                                        .where((s) => s.clientId == c.id)
                                        .toList();
                                    final cDel = cStops
                                        .where((s) =>
                                            s.status == StopStatus.delivered)
                                        .length;
                                    final cCod = cStops
                                        .where((s) =>
                                            s.status == StopStatus.delivered)
                                        .fold<double>(
                                            0, (sum, s) => sum + s.codAmount);
                                    final cColor = Color(c.colorValue);
                                    return Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(10),
                                        onTap: () => _selectActiveClient(c.id),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 9, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: cColor.withAlpha(24),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                                color: cColor.withAlpha(110)),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                width: 8,
                                                height: 8,
                                                decoration: BoxDecoration(
                                                  color: cColor,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                '${c.name}: $cDel/${cStops.length} • ฿${_formatMoney(cCod)}',
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: cColor,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ],

                          const SizedBox(height: 10),

                          // Quick 4-Action Row
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10, horizontal: 6),
                                  ),
                                  onPressed: _busy ? null : _optimizeRoute,
                                  icon:
                                      const Icon(Icons.auto_awesome, size: 17),
                                  label: const Text('เรียงถนนจริง',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10, horizontal: 6),
                                  ),
                                  onPressed: _navigateMultiStop,
                                  icon: const Icon(Icons.alt_route, size: 17),
                                  label: const Text('ไป Maps',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ),
                              const SizedBox(width: 6),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10, horizontal: 8),
                                ),
                                onPressed: _openBatchOrderSheet,
                                icon: const Icon(Icons.playlist_add_check,
                                    size: 18),
                                label: const Text('วางชุด',
                                    style: TextStyle(fontSize: 12)),
                              ),
                              const SizedBox(width: 6),
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10, horizontal: 10),
                                  minimumSize: const Size(42, 40),
                                ),
                                onPressed: () => _openStopEditor(),
                                child: const Icon(Icons.add, size: 18),
                              ),
                            ],
                          ),

                          // Next Stop Hero Card
                          if (nextStop != null) ...[
                            const SizedBox(height: 10),
                            Card(
                              margin: EdgeInsets.zero,
                              color: cs.primaryContainer.withAlpha(140),
                              child: Padding(
                                padding: const EdgeInsets.all(11),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(Icons.navigation, size: 16),
                                        const SizedBox(width: 5),
                                        const Text(
                                          'จุดส่งถัดไป',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        if (nextStop.clientId.isNotEmpty) ...[
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: _buildClientBadge(
                                              nextStop.clientId,
                                              compact: true,
                                            ),
                                          ),
                                        ],
                                        const Spacer(),
                                        if (nextStop.etaMinutes != null)
                                          Text(
                                            '~${nextStop.etaMinutes} นาที',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        if (nextStop.codAmount > 0) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.amber.withAlpha(60),
                                              borderRadius:
                                                  BorderRadius.circular(99),
                                            ),
                                            child: Text(
                                              'COD ฿${_formatMoney(nextStop.codAmount)}',
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      nextStop.displayTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    if (nextStop.note.isNotEmpty)
                                      Text(
                                        nextStop.note,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: FilledButton.icon(
                                            onPressed: () =>
                                                _navigateSingle(nextStop),
                                            icon: const Icon(Icons.navigation,
                                                size: 16),
                                            label: const Text('นำทาง'),
                                          ),
                                        ),
                                        if (nextStop.phone.isNotEmpty) ...[
                                          const SizedBox(width: 6),
                                          FilledButton.tonal(
                                            onPressed: () =>
                                                _callPhone(nextStop.phone),
                                            child: const Icon(Icons.phone,
                                                size: 18),
                                          ),
                                        ],
                                        const SizedBox(width: 6),
                                        FilledButton.tonalIcon(
                                          onPressed: () =>
                                              _markDelivered(nextStop),
                                          icon:
                                              const Icon(Icons.check, size: 16),
                                          label: const Text('ส่งแล้ว'),
                                        ),
                                        const SizedBox(width: 4),
                                        IconButton(
                                          tooltip: 'ถ่ายรูปหลักฐาน + ส่งแล้ว',
                                          onPressed: () => _markDelivered(
                                              nextStop,
                                              withPhoto: true),
                                          icon: const Icon(
                                              Icons.camera_alt_outlined,
                                              size: 20),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],

                          // Filter Chips
                          if (scopedStops.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  _filterChip(
                                      'all', 'ทั้งหมด (${scopedStops.length})'),
                                  const SizedBox(width: 6),
                                  _filterChip(
                                    'pending',
                                    'รอส่ง (${scopedStops.where((s) => s.status == StopStatus.pending).length})',
                                  ),
                                  const SizedBox(width: 6),
                                  _filterChip('delivered',
                                      'ส่งแล้ว ($_deliveredCount)'),
                                  const SizedBox(width: 6),
                                  _filterChip(
                                    'issue',
                                    'พัก/ปัญหา (${scopedStops.where((s) => s.status == StopStatus.failed || s.status == StopStatus.deferred).length})',
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // Empty State or Reorderable Stop List
                  if (scopedStops.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          children: [
                            const Icon(Icons.add_location_alt_outlined,
                                size: 48, color: Colors.grey),
                            const SizedBox(height: 8),
                            Text(
                              activeClient != null
                                  ? 'ยังไม่มีจุดส่งของ "${activeClient.name}"'
                                  : 'ยังไม่มีจุดส่งในรอบนี้',
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              activeClient != null
                                  ? 'จุดที่เพิ่ม วาง FB หรือปักหมุดตอนนี้ จะถูกจัดเข้า "${activeClient.name}" อัตโนมัติครับ'
                                  : 'กดลิงก์/หมุดพิกัดจาก Facebook หรือ Messenger แล้วเลือกเปิดด้วยแอปนี้\nหรือเลือกเจ้าด้านบนก่อนปักหมุด/วาง FB เพื่อแยกออเดอร์ได้ทันทีครับ',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Colors.grey, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_filter == 'all')
                    SliverReorderableList(
                      itemCount: scopedStops.length,
                      onReorder: (oldIdx, newIdx) {
                        setState(() {
                          if (newIdx > oldIdx) newIdx -= 1;
                          if (_activeClientId.isEmpty) {
                            final item = _stops.removeAt(oldIdx);
                            _stops.insert(newIdx, item);
                          } else {
                            final scopedIndices = <int>[];
                            for (var i = 0; i < _stops.length; i++) {
                              if (_stops[i].clientId == _activeClientId) {
                                scopedIndices.add(i);
                              }
                            }
                            final reordered =
                                scopedIndices.map((i) => _stops[i]).toList();
                            final item = reordered.removeAt(oldIdx);
                            reordered.insert(newIdx, item);
                            for (var i = 0; i < scopedIndices.length; i++) {
                              _stops[scopedIndices[i]] = reordered[i];
                            }
                          }
                          _roadPolyline = [];
                        });
                        _recomputeFallbackSummary();
                        _persist();
                      },
                      itemBuilder: (ctx, idx) => _buildStopTile(
                        scopedStops[idx],
                        idx,
                        reorderable: true,
                      ),
                    )
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (ctx, idx) {
                          final stop = visibleStops[idx];
                          final scopedIdx = scopedStops.indexOf(stop);
                          return _buildStopTile(stop, scopedIdx,
                              reorderable: false);
                        },
                        childCount: visibleStops.length,
                      ),
                    ),

                  // Finish Round Footer
                  if (scopedStops.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          onPressed: _finishRound,
                          icon: const Icon(Icons.flag_outlined),
                          label: Text(
                            activeClient != null
                                ? 'ปิดรอบของ "${activeClient.name}" & บันทึก COD'
                                : 'ปิดรอบวิ่ง & บันทึกประวัติยอด COD',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _miniStat(String label, String value, Color bg) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(11),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5),
            ),
            const SizedBox(height: 1),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(String key, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: _filter == key,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = key),
    );
  }

  Widget _buildStopTile(DeliveryStop stop, int index,
      {required bool reorderable}) {
    final priorityBadge = switch (stop.priority) {
      StopPriority.first => '⚡ ด่วน ',
      StopPriority.last => '🏁 ท้ายสุด ',
      StopPriority.normal => '',
    };
    final client = _clientById(stop.clientId);
    final avatarColor = client != null
        ? Color(client.colorValue)
        : _statusColor(stop.status);
    final showClientTag = _activeClientId.isEmpty && _clients.isNotEmpty;

    final subtitleParts = <String>[
      _statusLabel(stop.status),
      if (stop.legDistanceKm != null)
        '${stop.legDistanceKm!.toStringAsFixed(1)} กม.',
      if (stop.etaMinutes != null && stop.status == StopStatus.pending)
        '~${stop.etaMinutes} น.',
      if (stop.codAmount > 0) 'COD ฿${_formatMoney(stop.codAmount)}',
      if (stop.phone.isNotEmpty) stop.phone,
    ];

    IconData? statusOverlayIcon;
    Color? statusOverlayBg;
    if (stop.status == StopStatus.delivered) {
      statusOverlayIcon = Icons.check;
      statusOverlayBg = Colors.green;
    } else if (stop.status == StopStatus.failed) {
      statusOverlayIcon = Icons.close;
      statusOverlayBg = Colors.red;
    } else if (stop.status == StopStatus.deferred) {
      statusOverlayIcon = Icons.pause;
      statusOverlayBg = Colors.orange;
    }

    return Container(
      key: ValueKey(stop.id),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
          leading: SizedBox(
            width: 38,
            height: 38,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: stop.status == StopStatus.delivered
                      ? avatarColor.withAlpha(180)
                      : avatarColor,
                  child: Text(
                    '${index + 1}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (statusOverlayIcon != null && statusOverlayBg != null)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Container(
                      width: 15,
                      height: 15,
                      decoration: BoxDecoration(
                        color: statusOverlayBg,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: Icon(
                        statusOverlayIcon,
                        size: 9,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  '$priorityBadge${stop.displayTitle}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    decoration: stop.status == StopStatus.delivered
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
              ),
              if (showClientTag) ...[
                const SizedBox(width: 6),
                _buildClientBadge(stop.clientId, compact: true),
              ],
            ],
          ),
          subtitle: Text(
            '${subtitleParts.join(' • ')}${stop.note.isNotEmpty ? '\n${stop.note}' : ''}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
          onTap: () => _showStopMenu(stop),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 19),
                tooltip: 'เพิ่มรายละเอียด / แก้ไข',
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    _openStopEditor(initial: stop, isEditing: true),
              ),
              IconButton(
                icon: const Icon(Icons.navigation_outlined, size: 20),
                tooltip: 'นำทาง',
                visualDensity: VisualDensity.compact,
                onPressed: () => _navigateSingle(stop),
              ),
              if (reorderable)
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Icon(Icons.drag_handle, color: Colors.grey),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsTab() {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'ตั้งค่า & คู่มือ',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          // Client / Sender Management Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.storefront_outlined, size: 20),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'ลูกค้า / เจ้าที่ใช้บริการส่งของ',
                          style: TextStyle(
                              fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                      ),
                      Text(
                        '${_clients.length} เจ้า',
                        style:
                            const TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'ตั้งชื่อและสีประจำแต่ละเจ้า เพื่อแยกหมุด วางชุดออเดอร์ และสรุปยอด COD แยกกันได้ง่าย',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _clients
                        .map((c) => _buildClientBadge(c.id))
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: _openClientManager,
                    icon: const Icon(Icons.edit_note, size: 18),
                    label: const Text('จัดการ / เพิ่ม / แก้ไขชื่อเจ้า'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    _vehicle == 'car'
                        ? Icons.directions_car
                        : Icons.two_wheeler,
                  ),
                  title: const Text('ยานพาหนะสำหรับ Google Maps'),
                  subtitle: Text(_vehicle == 'car'
                      ? 'รถยนต์ (Driving)'
                      : 'มอเตอร์ไซค์ (Two-wheeler)'),
                  trailing: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'motorcycle', label: Text('มอไซค์')),
                      ButtonSegment(value: 'car', label: Text('รถยนต์')),
                    ],
                    selected: {_vehicle},
                    onSelectionChanged: (v) {
                      setState(() => _vehicle = v.first);
                      _persist();
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.brightness_6_outlined),
                  title: const Text('ธีมหน้าจอ'),
                  trailing: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                          value: ThemeMode.system, label: Text('ออโต้')),
                      ButtonSegment(
                          value: ThemeMode.light, label: Text('สว่าง')),
                      ButtonSegment(value: ThemeMode.dark, label: Text('มืด')),
                    ],
                    selected: {widget.themeMode},
                    onSelectionChanged: (v) {
                      widget.onThemeModeChanged(v.first);
                      _persist();
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'จุดกลับ Depot (ไม่บังคับ)',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('เรียงเส้นทางแบบวนกลับ Depot'),
                    subtitle: const Text(
                        'หากปิดไว้ ระบบจะเรียงจุดใกล้สุดโดยไม่ต้องบังคับกลับ Depot'),
                    value: _returnToDepot,
                    onChanged: (v) {
                      setState(() => _returnToDepot = v);
                      _persist();
                    },
                  ),
                  TextField(
                    controller: _depotCtrl,
                    decoration: const InputDecoration(
                      labelText: 'ชื่อหรือพิกัด Depot',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            setState(() {
                              _pickTarget = _PickTarget.depot;
                              _tab = 0;
                            });
                            _toast('แตะตำแหน่ง Depot บนแผนที่ได้เลยครับ');
                          },
                          icon: const Icon(Icons.place_outlined, size: 18),
                          label: const Text('ปักหมุด Depot บนแผนที่'),
                        ),
                      ),
                      if (_depot != null) ...[
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: 'ล้าง Depot',
                          icon: const Icon(Icons.delete_outline,
                              color: Colors.red),
                          onPressed: () {
                            setState(() {
                              _depot = null;
                              _returnToDepot = false;
                              _depotCtrl.clear();
                            });
                            _persist();
                          },
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'วิธีรับพิกัดและแยกลูกค้า (หลายเจ้า)',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 8),
                  Text(
                    '1. แตะปุ่ม "จัดการเจ้า" เพื่อตั้งชื่อและสีประจำลูกค้าแต่ละเจ้า (เช่น ร้าน A สีฟ้า, ร้าน B สีส้ม)\n'
                    '2. เลือกแท็บชื่อเจ้าก่อนปักหมุด/วาง FB/วางชุด ระบบจะแยกเลขข้อ 1, 2, 3 ของแต่ละเจ้าไม่ให้ชนกัน\n'
                    '3. เลือก "รวมทุกเจ้า" เมื่อต้องการเรียงเส้นทางวิ่งรวมกันในรอบเดียว หมุดบนแผนที่จะแยกสีชัดเจน\n'
                    '4. ตอนปิดรอบหรือดูประวัติ สามารถดูยอด COD แยกเจ้า และกด "แชร์แยกเจ้า" ส่งสรุปให้แต่ละร้านได้ทันที',
                    style: TextStyle(height: 1.5),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('ล้างจุดส่งรอบปัจจุบันทั้งหมด?'),
                  content: const Text(
                      'จุดส่งทุกเจ้าที่ยังไม่ได้ปิดรอบจะถูกลบ (ประวัติเดิมยังคงอยู่)'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('ยกเลิก'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('ล้างเลย'),
                    ),
                  ],
                ),
              );
              if (ok == true) {
                setState(() {
                  _stops.clear();
                  _roadPolyline = [];
                  _totalDistKm = 0;
                  _totalDurationMin = 0;
                });
                await _persist();
                _toast('ล้างรอบจัดส่งปัจจุบันแล้ว');
              }
            },
            icon: const Icon(Icons.delete_sweep),
            label: const Text('ล้างรายการจุดส่งรอบปัจจุบัน'),
          ),
        ],
      ),
    );
  }
}
