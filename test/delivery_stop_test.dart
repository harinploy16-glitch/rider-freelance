import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:delivery_navigator/models/delivery_models.dart';
import 'package:delivery_navigator/services/link_parser.dart';
import 'package:delivery_navigator/services/route_optimizer.dart';
import 'package:delivery_navigator/services/storage_service.dart';

void main() {
  group('DeliveryClient, DeliveryStop & DeliveryRound', () {
    test('serializes and restores DeliveryClient and default 2 clients', () {
      final defaults = DeliveryClient.defaultClients();
      expect(defaults.length, 2);
      expect(defaults[0].id, 'client_1');
      expect(defaults[1].id, 'client_2');

      final custom = DeliveryClient(
        id: 'cl_shrimp',
        name: 'ร้านกุ้งสด',
        colorValue: 0xFF0284C7,
      );
      final restored = DeliveryClient.fromJson(custom.toJson());
      expect(restored.id, 'cl_shrimp');
      expect(restored.name, 'ร้านกุ้งสด');
      expect(restored.colorValue, 0xFF0284C7);
    });

    test('serializes and restores all DeliveryStop fields including clientId', () {
      final now = DateTime(2026, 12, 6, 10, 30);
      final stop = DeliveryStop(
        id: '001',
        clientId: 'client_2',
        customerName: 'คุณสมชาย',
        address: 'ลาดพร้าว 101',
        phone: '0891234567',
        codAmount: 450,
        note: 'ฝากป้อมยาม',
        lat: 13.7812,
        lng: 100.6291,
        status: StopStatus.delivered,
        priority: StopPriority.first,
        completedAt: now,
      );

      final restored = DeliveryStop.fromJson(stop.toJson());
      expect(restored.id, '001');
      expect(restored.clientId, 'client_2');
      expect(restored.customerName, 'คุณสมชาย');
      expect(restored.phone, '0891234567');
      expect(restored.codAmount, 450);
      expect(restored.priority, StopPriority.first);
      expect(restored.status, StopStatus.delivered);
      expect(restored.point?.latitude, 13.7812);
      expect(restored.completedAt, now);

      // Legacy stop without clientId defaults to empty string
      final legacyJson = stop.toJson()..remove('clientId');
      final legacyRestored = DeliveryStop.fromJson(legacyJson);
      expect(legacyRestored.clientId, '');
    });

    test('computes DeliveryRound COD total and per-client breakdowns accurately', () {
      final round = DeliveryRound(
        id: 'rd1',
        finishedAt: DateTime(2026, 12, 6),
        totalDistanceKm: 12.5,
        clientNames: {
          'client_1': 'ร้านพี่เอ',
          'client_2': 'ร้านเจ๊บี',
        },
        stops: [
          DeliveryStop(
            id: '1',
            clientId: 'client_1',
            address: 'A',
            codAmount: 300,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: '2',
            clientId: 'client_1',
            address: 'B',
            codAmount: 500,
            status: StopStatus.failed,
          ),
          DeliveryStop(
            id: '3',
            clientId: 'client_2',
            address: 'C',
            codAmount: 250,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: '4',
            clientId: 'client_2',
            address: 'D',
            codAmount: 400,
            status: StopStatus.delivered,
          ),
        ],
      );

      expect(round.deliveredCount, 3);
      expect(round.failedCount, 1);
      expect(round.codCollected, 950);

      expect(round.clientIdsInRound, ['client_1', 'client_2']);
      expect(round.hasClient('client_1'), isTrue);
      expect(round.hasClient('client_2'), isTrue);
      expect(round.hasClient('client_3'), isFalse);

      expect(round.deliveredCountForClient('client_1'), 1);
      expect(round.failedCountForClient('client_1'), 1);
      expect(round.codCollectedForClient('client_1'), 300);

      expect(round.deliveredCountForClient('client_2'), 2);
      expect(round.codCollectedForClient('client_2'), 650);

      final restored = DeliveryRound.fromJson(round.toJson());
      expect(restored.clientNames['client_1'], 'ร้านพี่เอ');
      expect(restored.clientNames['client_2'], 'ร้านเจ๊บี');
      expect(restored.codCollectedForClient('client_2'), 650);
    });

    test('StorageService persists clients and migrates legacy v4 state cleanly', () async {
      SharedPreferences.setMockInitialValues({
        'delivery_navigator_state_v4': jsonEncode({
          'stops': [
            {'id': 's1', 'address': 'Legacy Stop', 'codAmount': 150}
          ],
          'history': [],
          'vehicle': 'car',
          'returnToDepot': false,
          'depotAddress': '',
          'themeMode': 'dark',
        }),
      });

      final migrated = await StorageService.load();
      expect(migrated, isNotNull);
      expect(migrated!.stops.length, 1);
      expect(migrated.stops.first.clientId, '');
      expect(migrated.clients.length, 2);
      expect(migrated.activeClientId, '');
      expect(migrated.themeMode, ThemeMode.dark);

      final customClients = [
        DeliveryClient(id: 'cA', name: 'ร้าน A', colorValue: 0xFF0284C7),
        DeliveryClient(id: 'cB', name: 'ร้าน B', colorValue: 0xFFEA580C),
      ];
      await StorageService.save(
        PersistedAppState(
          stops: [DeliveryStop(id: 's2', clientId: 'cB', address: 'B1')],
          history: [],
          vehicle: 'motorcycle',
          returnToDepot: false,
          depotAddress: '',
          themeMode: ThemeMode.light,
          clients: customClients,
          activeClientId: 'cB',
        ),
      );

      final reloaded = await StorageService.load();
      expect(reloaded, isNotNull);
      expect(reloaded!.clients.map((c) => c.name), ['ร้าน A', 'ร้าน B']);
      expect(reloaded.activeClientId, 'cB');
      expect(reloaded.stops.first.clientId, 'cB');
    });
  });

  group('LinkParser', () {
    test('extracts coords, Thai phone, and COD from chat message', () {
      const msg =
          'คุณบี 089-123-4567 https://www.google.com/maps/place/Central/@13.8161,100.5612,17z/data=!3d13.8165!4d100.5618 เก็บปลายทาง 1,250 บาท';
      final parsed = LinkParser.parseOffline(msg);

      expect(parsed.point?.latitude, closeTo(13.8165, 0.0001));
      expect(parsed.point?.longitude, closeTo(100.5618, 0.0001));
      expect(parsed.phone, '0891234567');
      expect(parsed.codAmount, 1250);
    });

    test('unwraps Facebook redirect and parses geo URI', () {
      const fb =
          'https://l.facebook.com/l.php?u=https%3A%2F%2Fmaps.google.com%2F%3Fq%3D13.7563%2C100.5018';
      final p1 = LinkParser.parseOffline(fb);
      expect(p1.point?.latitude, closeTo(13.7563, 0.0001));
      expect(p1.point?.longitude, closeTo(100.5018, 0.0001));

      const geo = 'geo:0,0?q=18.7883,98.9853(ร้านกาแฟเชียงใหม่)';
      final p2 = LinkParser.parseOffline(geo);
      expect(p2.point?.latitude, closeTo(18.7883, 0.0001));
      expect(p2.point?.longitude, closeTo(98.9853, 0.0001));
      expect(p2.name, 'ร้านกาแฟเชียงใหม่');
    });

    test('normalizes +66 Thai phone numbers', () {
      expect(LinkParser.extractPhone('โทร +66 81-234-5678'), '0812345678');
    });

    test('splits single-paste Thai order with bare price, phone, name and address', () {
      const msg = 'คุณสมชาย\n123/45 หมู่ 2 ซ.ลาดพร้าว 101 10240\n089-555-6677\n350';
      final parsed = LinkParser.parseOffline(msg);

      expect(parsed.name, 'คุณสมชาย');
      expect(parsed.phone, '0895556677');
      expect(parsed.codAmount, 350);
      expect(parsed.address, contains('123/45'));
    });

    test('does not mistake postal code or paid orders for COD', () {
      const paid = 'พี่แอน 0812345678 บ้านเลขที่ 88/9 เขตบางกะปิ 10240 โอนแล้ว';
      final p1 = LinkParser.parseOffline(paid);
      expect(p1.codAmount, 0);
      expect(p1.phone, '0812345678');

      const withPrice = 'คุณเมย์ หมู่บ้านพฤกษา 55/12 โทร 062-333-4444 ราคา 490.-';
      final p2 = LinkParser.parseOffline(withPrice);
      expect(p2.name, 'คุณเมย์');
      expect(p2.phone, '0623334444');
      expect(p2.codAmount, 490);
    });

    test('parses numbered multi-order Messenger batch with blank lines and times', () {
      const batch = '''
13.ส่งร้านส้มตำหน้าวัด
เจ็ดยอด

รับกุ้งขาว2ถุงค่ะ
0647924827
200
14.กุ้งขาว 2 ถุง
รพ.เชียงรายเจ้า
ตึกที่ข้างกาแฟพันธุ์ไทยลคขอก่อน16.00
0632644477
200
''';
      final orders = LinkParser.parseBatchOrders(batch);

      expect(orders.length, 2);
      expect(orders[0].orderNumber, 13);
      expect(orders[0].title, startsWith('13. '));
      expect(orders[0].phone, '0647924827');
      expect(orders[0].codAmount, 200);
      expect(orders[0].note, contains('รับกุ้งขาว2ถุงค่ะ'));

      expect(orders[1].orderNumber, 14);
      expect(orders[1].title, startsWith('14. '));
      expect(orders[1].phone, '0632644477');
      expect(orders[1].codAmount, 200);
    });
  });

  group('RouteOptimizer', () {
    test('orders stops respecting first/last priority without requiring depot', () {
      const origin = LatLng(13.7500, 100.5000);
      final stops = [
        DeliveryStop(id: 'far', address: 'Far', lat: 13.8000, lng: 100.5000),
        DeliveryStop(
          id: 'last',
          address: 'Last',
          lat: 13.7510,
          lng: 100.5000,
          priority: StopPriority.last,
        ),
        DeliveryStop(id: 'near', address: 'Near', lat: 13.7600, lng: 100.5000),
        DeliveryStop(
          id: 'asap',
          address: 'ASAP',
          lat: 13.7900,
          lng: 100.5000,
          priority: StopPriority.first,
        ),
      ];

      final ordered = RouteOptimizer.optimizeOffline(
        origin: origin,
        stops: stops,
      );

      expect(ordered.first.id, 'asap');
      expect(ordered.last.id, 'last');
      expect(ordered.length, 4);
    });
  });
}
