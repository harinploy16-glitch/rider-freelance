import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/delivery_models.dart';
import '../services/intent_bridge.dart';

class HistoryTab extends StatefulWidget {
  const HistoryTab({
    super.key,
    required this.history,
    required this.clients,
    required this.onReopenUnfinished,
    required this.onDeleteRound,
    required this.onClearAll,
  });

  final List<DeliveryRound> history;
  final List<DeliveryClient> clients;
  final void Function(List<DeliveryStop> unfinishedStops) onReopenUnfinished;
  final void Function(String roundId) onDeleteRound;
  final VoidCallback onClearAll;

  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> {
  String _selectedClientId = ''; // '' = รวมทุกเจ้า

  String _formatDate(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final y = (dt.year + 543).toString().substring(2);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$d/$m/$y เวลา $hh:$mm';
  }

  String _formatMoney(double v) {
    final whole = v.round().toString();
    return whole.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]},',
    );
  }

  Map<String, String> get _liveClientNameMap => {
        for (final c in widget.clients) c.id: c.name,
      };

  DeliveryClient? _clientById(String id) {
    if (id.isEmpty) return null;
    for (final c in widget.clients) {
      if (c.id == id) return c;
    }
    return null;
  }

  Color _clientColor(String cid) {
    final c = _clientById(cid);
    return c != null ? Color(c.colorValue) : Colors.grey;
  }

  String _resolveClientName(String cid, [DeliveryRound? round]) {
    if (cid.isEmpty) return 'ไม่ระบุเจ้า';
    final live = _clientById(cid);
    if (live != null) return live.name;
    if (round != null) {
      return round.resolveClientName(cid, fallbackNames: _liveClientNameMap);
    }
    for (final r in widget.history) {
      final n = r.clientNames[cid];
      if (n != null && n.isNotEmpty) return n;
      if (r.clientId == cid && r.clientName.isNotEmpty) return r.clientName;
    }
    return 'ลูกค้า';
  }

  /// All filterable client IDs (current clients + any historical client IDs still in rounds).
  List<String> get _filterClientIds {
    final ids = <String>[];
    final seen = <String>{};
    for (final c in widget.clients) {
      if (seen.add(c.id)) ids.add(c.id);
    }
    for (final r in widget.history) {
      for (final cid in r.clientIdsInRound) {
        if (cid.isNotEmpty && seen.add(cid)) {
          ids.add(cid);
        }
      }
    }
    return ids;
  }

  String _buildSummaryText(DeliveryRound round, {String? filterClientId}) {
    final scopedStops = filterClientId != null
        ? round.stopsForClient(filterClientId)
        : round.stops;
    final delivered =
        scopedStops.where((s) => s.status == StopStatus.delivered).length;
    final failed =
        scopedStops.where((s) => s.status == StopStatus.failed).length;
    final deferred =
        scopedStops.where((s) => s.status == StopStatus.deferred).length;
    final cod = scopedStops
        .where((s) => s.status == StopStatus.delivered)
        .fold<double>(0, (sum, s) => sum + s.codAmount);

    final distinctIds = scopedStops.map((s) => s.clientId).toSet();
    final isMixed = filterClientId == null && distinctIds.length > 1;
    final singleClientId = filterClientId ??
        (distinctIds.length == 1 && distinctIds.first.isNotEmpty
            ? distinctIds.first
            : (round.clientId.isNotEmpty ? round.clientId : null));
    final headerClient = singleClientId != null
        ? ' • ${_resolveClientName(singleClientId, round)}'
        : '';

    final lines = <String>[
      '📦 สรุปรอบจัดส่ง$headerClient (${_formatDate(round.finishedAt)})',
      '✅ ส่งสำเร็จ: $delivered/${scopedStops.length} จุด',
      if (failed > 0) '❌ ส่งไม่สำเร็จ: $failed จุด',
      if (deferred > 0) '⏸️ เลื่อนส่ง: $deferred จุด',
      '💰 ยอดเก็บปลายทาง (COD): ฿${_formatMoney(cod)}',
      if (filterClientId == null && round.totalDistanceKm > 0)
        '🛣️ ระยะทางรวม: ${round.totalDistanceKm.toStringAsFixed(1)} กม.',
    ];

    if (isMixed) {
      lines.add('--- สรุปแยกตามเจ้า ---');
      for (final cid in round.clientIdsInRound) {
        final name = _resolveClientName(cid, round);
        final cStops = round.stopsForClient(cid);
        final cDel = round.deliveredCountForClient(cid);
        final cCod = round.codCollectedForClient(cid);
        lines.add('• $name: ส่งแล้ว $cDel/${cStops.length} จุด • COD ฿${_formatMoney(cCod)}');
      }
    }

    lines.add('--- รายการจุดส่ง ---');
    for (var i = 0; i < scopedStops.length; i++) {
      final s = scopedStops[i];
      final icon = switch (s.status) {
        StopStatus.delivered => '✅',
        StopStatus.failed => '❌',
        StopStatus.deferred => '⏸️',
        StopStatus.pending => '🔵',
      };
      final tag = isMixed ? '[${_resolveClientName(s.clientId, round)}] ' : '';
      final codText =
          s.codAmount > 0 ? ' (COD ฿${_formatMoney(s.codAmount)})' : '';
      lines.add('${i + 1}. $icon $tag${s.displayTitle}$codText');
    }
    return lines.join('\n');
  }

  Future<void> _shareSummary(DeliveryRound round,
      {String? filterClientId}) async {
    final text = _buildSummaryText(round, filterClientId: filterClientId);
    await Clipboard.setData(ClipboardData(text: text));
    await IntentBridge.shareText(text);
  }

  Future<void> _showShareByClientPicker(DeliveryRound round) async {
    final cids = round.clientIdsInRound;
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
                'เลือกเจ้าที่ต้องการแชร์สรุปยอด COD',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            ...cids.map((cid) {
              final name = _resolveClientName(cid, round);
              final color = _clientColor(cid);
              final count = round.stopsForClient(cid).length;
              final delivered = round.deliveredCountForClient(cid);
              final cod = round.codCollectedForClient(cid);
              return ListTile(
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: color,
                  child: const Icon(Icons.storefront,
                      size: 14, color: Colors.white),
                ),
                title: Text(
                  name,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text('ส่งแล้ว $delivered/$count จุด'),
                trailing: Text(
                  '฿${_formatMoney(cod)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: Colors.amber,
                    fontSize: 15,
                  ),
                ),
                onTap: () => Navigator.pop(ctx, cid),
              );
            }),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    await _shareSummary(round, filterClientId: chosen);
  }

  Widget _clientPill(String name, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(32),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withAlpha(130)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(
            name,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filterIds = _filterClientIds;
    if (_selectedClientId.isNotEmpty &&
        !filterIds.contains(_selectedClientId)) {
      _selectedClientId = '';
    }

    final visibleHistory = _selectedClientId.isEmpty
        ? widget.history
        : widget.history
            .where((r) => r.hasClient(_selectedClientId))
            .toList();

    double grandCod = 0;
    int grandDelivered = 0;
    final perClientGrandCod = <String, double>{};
    final perClientGrandDelivered = <String, int>{};

    for (final r in visibleHistory) {
      if (_selectedClientId.isEmpty) {
        grandCod += r.codCollected;
        grandDelivered += r.deliveredCount;
        for (final cid in r.clientIdsInRound) {
          perClientGrandCod[cid] =
              (perClientGrandCod[cid] ?? 0) + r.codCollectedForClient(cid);
          perClientGrandDelivered[cid] = (perClientGrandDelivered[cid] ?? 0) +
              r.deliveredCountForClient(cid);
        }
      } else {
        grandCod += r.codCollectedForClient(_selectedClientId);
        grandDelivered += r.deliveredCountForClient(_selectedClientId);
      }
    }

    final selectedClientName = _selectedClientId.isNotEmpty
        ? _resolveClientName(_selectedClientId)
        : null;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'ประวัติ & ยอด COD',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (widget.history.isNotEmpty)
            TextButton(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('ล้างประวัติทั้งหมด?'),
                    content: const Text(
                        'ข้อมูลรอบวิ่งย้อนหลังทั้งหมดจะถูกลบออกจากเครื่อง'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('ยกเลิก'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('ล้างทั้งหมด'),
                      ),
                    ],
                  ),
                );
                if (ok == true) widget.onClearAll();
              },
              child: const Text('ล้างประวัติ'),
            ),
        ],
      ),
      body: widget.history.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.receipt_long_outlined,
                        size: 56, color: Colors.grey),
                    SizedBox(height: 12),
                    Text(
                      'ยังไม่มีประวัติรอบจัดส่ง',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'เมื่อส่งเสร็จแล้วกด "ปิดรอบวิ่ง & บันทึกประวัติ"\nยอด COD แยกแต่ละเจ้าจะถูกเก็บไว้ที่นี่ครับ',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                // Client filter strip
                if (filterIds.isNotEmpty) ...[
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text(
                            'รวมทุกเจ้า (${widget.history.length})',
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: _selectedClientId.isEmpty,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setState(() => _selectedClientId = ''),
                        ),
                        ...filterIds.map((cid) {
                          final name = _resolveClientName(cid);
                          final color = _clientColor(cid);
                          final cnt = widget.history
                              .where((r) => r.hasClient(cid))
                              .length;
                          final selected = _selectedClientId == cid;
                          return Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: ChoiceChip(
                              avatar: Icon(Icons.circle, size: 11, color: color),
                              label: Text(
                                '$name ($cnt)',
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: selected,
                              selectedColor: color.withAlpha(48),
                              side: selected
                                  ? BorderSide(color: color, width: 1.3)
                                  : null,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _selectedClientId = cid),
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],

                // Grand COD Summary Card
                Card(
                  color: _selectedClientId.isNotEmpty
                      ? _clientColor(_selectedClientId).withAlpha(42)
                      : Theme.of(context).colorScheme.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    selectedClientName != null
                                        ? 'ยอด COD สะสม ($selectedClientName)'
                                        : 'ยอด COD สะสมทั้งหมด',
                                  ),
                                  Text(
                                    '฿${_formatMoney(grandCod)}',
                                    style: const TextStyle(
                                      fontSize: 26,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '${visibleHistory.length} รอบวิ่ง',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                ),
                                Text('ส่งสำเร็จรวม $grandDelivered จุด'),
                              ],
                            ),
                          ],
                        ),
                        if (_selectedClientId.isEmpty &&
                            perClientGrandCod.length > 1) ...[
                          const Divider(height: 18),
                          const Text(
                            'ยอดสะสมแยกตามเจ้า:',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          ...perClientGrandCod.entries.map((e) {
                            final name = _resolveClientName(e.key);
                            final color = _clientColor(e.key);
                            final del = perClientGrandDelivered[e.key] ?? 0;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Row(
                                children: [
                                  Icon(Icons.circle, size: 10, color: color),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      '$name ($del จุด)',
                                      style: const TextStyle(fontSize: 13),
                                    ),
                                  ),
                                  Text(
                                    '฿${_formatMoney(e.value)}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),

                if (visibleHistory.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'ยังไม่มีประวัติรอบวิ่งของ "$selectedClientName" ครับ',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey),
                    ),
                  )
                else
                  ...visibleHistory.map((round) {
                    final scopedStops = _selectedClientId.isEmpty
                        ? round.stops
                        : round.stopsForClient(_selectedClientId);
                    final deliveredCount = _selectedClientId.isEmpty
                        ? round.deliveredCount
                        : round.deliveredCountForClient(_selectedClientId);
                    final codCollected = _selectedClientId.isEmpty
                        ? round.codCollected
                        : round.codCollectedForClient(_selectedClientId);
                    final unfinishedStops = scopedStops
                        .where((s) => s.status != StopStatus.delivered)
                        .toList();
                    final cidsInRound = round.clientIdsInRound;
                    final isMixedRound =
                        _selectedClientId.isEmpty && cidsInRound.length > 1;

                    // Badge widget for round header
                    Widget? roundBadge;
                    if (_selectedClientId.isNotEmpty) {
                      roundBadge = _clientPill(
                        _resolveClientName(_selectedClientId, round),
                        _clientColor(_selectedClientId),
                      );
                    } else if (cidsInRound.length == 1 &&
                        cidsInRound.first.isNotEmpty) {
                      roundBadge = _clientPill(
                        _resolveClientName(cidsInRound.first, round),
                        _clientColor(cidsInRound.first),
                      );
                    } else if (cidsInRound.length > 1) {
                      roundBadge = _clientPill(
                        'รวม ${cidsInRound.length} เจ้า',
                        Theme.of(context).colorScheme.primary,
                      );
                    }

                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: ExpansionTile(
                        tilePadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 4),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _formatDate(round.finishedAt),
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 14),
                              ),
                            ),
                            if (roundBadge != null) ...[
                              const SizedBox(width: 6),
                              roundBadge,
                            ],
                          ],
                        ),
                        subtitle: Text(
                          'ส่งแล้ว $deliveredCount/${scopedStops.length} จุด'
                          '${_selectedClientId.isEmpty && round.totalDistanceKm > 0 ? ' • ${round.totalDistanceKm.toStringAsFixed(1)} กม.' : ''}',
                        ),
                        trailing: Text(
                          '฿${_formatMoney(codCollected)}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Colors.amber,
                          ),
                        ),
                        childrenPadding:
                            const EdgeInsets.fromLTRB(14, 0, 14, 12),
                        children: [
                          if (isMixedRound) ...[
                            Container(
                              padding: const EdgeInsets.all(10),
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest
                                    .withAlpha(110),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'สรุปยอด COD แยกเจ้าในรอบนี้',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.grey,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  ...cidsInRound.map((cid) {
                                    final name = _resolveClientName(cid, round);
                                    final color = _clientColor(cid);
                                    final cnt =
                                        round.stopsForClient(cid).length;
                                    final del =
                                        round.deliveredCountForClient(cid);
                                    final cod =
                                        round.codCollectedForClient(cid);
                                    return Padding(
                                      padding: const EdgeInsets.only(bottom: 3),
                                      child: Row(
                                        children: [
                                          Icon(Icons.circle,
                                              size: 9, color: color),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              '$name ($del/$cnt จุด)',
                                              style:
                                                  const TextStyle(fontSize: 12.5),
                                            ),
                                          ),
                                          Text(
                                            '฿${_formatMoney(cod)}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ],
                          const Divider(height: 12),
                          ...scopedStops.asMap().entries.map((entry) {
                            final i = entry.key;
                            final s = entry.value;
                            final icon = switch (s.status) {
                              StopStatus.delivered => Icons.check_circle,
                              StopStatus.failed => Icons.cancel,
                              StopStatus.deferred => Icons.pause_circle,
                              StopStatus.pending =>
                                Icons.radio_button_unchecked,
                            };
                            final color = switch (s.status) {
                              StopStatus.delivered => Colors.green,
                              StopStatus.failed => Colors.red,
                              StopStatus.deferred => Colors.orange,
                              StopStatus.pending => Colors.blue,
                            };
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Icon(icon, size: 18, color: color),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${i + 1}. ${s.displayTitle}',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (isMixedRound)
                                          Text(
                                            _resolveClientName(
                                                s.clientId, round),
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: _clientColor(s.clientId),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (s.photoPath.isNotEmpty &&
                                      File(s.photoPath).existsSync())
                                    IconButton(
                                      icon: const Icon(Icons.photo, size: 18),
                                      tooltip: 'ดูรูปหลักฐานส่งของ',
                                      onPressed: () {
                                        showDialog<void>(
                                          context: context,
                                          builder: (ctx) => Dialog(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Image.file(File(s.photoPath)),
                                                TextButton(
                                                  onPressed: () =>
                                                      Navigator.pop(ctx),
                                                  child: const Text('ปิด'),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  if (s.codAmount > 0)
                                    Text(
                                      '฿${_formatMoney(s.codAmount)}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: Colors.amber,
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => _shareSummary(
                                  round,
                                  filterClientId: _selectedClientId.isNotEmpty
                                      ? _selectedClientId
                                      : null,
                                ),
                                icon: const Icon(Icons.share, size: 18),
                                label: Text(
                                  selectedClientName != null
                                      ? 'แชร์ยอด ($selectedClientName)'
                                      : (isMixedRound
                                          ? 'แชร์สรุปรวม'
                                          : 'แชร์สรุปยอด'),
                                ),
                              ),
                              if (isMixedRound)
                                FilledButton.tonalIcon(
                                  onPressed: () =>
                                      _showShareByClientPicker(round),
                                  icon: const Icon(Icons.call_split, size: 18),
                                  label: const Text('แชร์แยกเจ้า'),
                                ),
                              if (unfinishedStops.isNotEmpty)
                                FilledButton.tonalIcon(
                                  onPressed: () => widget
                                      .onReopenUnfinished(unfinishedStops),
                                  icon: const Icon(Icons.replay, size: 18),
                                  label: Text(
                                      'ดึง ${unfinishedStops.length} จุดค้างส่ง'),
                                ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.red),
                                tooltip: 'ลบรอบนี้',
                                onPressed: () => widget.onDeleteRound(round.id),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}
