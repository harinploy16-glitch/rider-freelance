import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/delivery_models.dart';
import '../services/link_parser.dart';

class BatchOrderSheet extends StatefulWidget {
  const BatchOrderSheet({
    super.key,
    required this.stops,
    this.clients = const [],
    this.initialClientId = '',
  });

  final List<DeliveryStop> stops;
  final List<DeliveryClient> clients;
  final String initialClientId;

  @override
  State<BatchOrderSheet> createState() => _BatchOrderSheetState();
}

enum _MatchMode { byNumber, sequential }

class _BatchOrderSheetState extends State<BatchOrderSheet> {
  final _textCtrl = TextEditingController();
  List<ParsedBatchOrder> _orders = [];
  _MatchMode _mode = _MatchMode.byNumber;
  int _startAtStop = 1; // 1-based for sequential mode
  late String _targetClientId;

  @override
  void initState() {
    super.initState();
    _targetClientId = widget.initialClientId;
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  List<DeliveryStop> get _targetStops {
    if (_targetClientId.isEmpty) return widget.stops;
    return widget.stops.where((s) => s.clientId == _targetClientId).toList();
  }

  DeliveryClient? get _selectedClient {
    if (_targetClientId.isEmpty) return null;
    for (final c in widget.clients) {
      if (c.id == _targetClientId) return c;
    }
    return null;
  }

  void _selectClient(String clientId) {
    setState(() {
      _targetClientId = clientId;
      final count = _targetStops.length;
      if (count == 0) {
        _startAtStop = 1;
      } else if (_startAtStop > count) {
        _startAtStop = 1;
      }
    });
  }

  void _parse(String text) {
    final parsed = LinkParser.parseBatchOrders(text);
    final hasNumbers = parsed.any((o) => o.orderNumber != null);
    setState(() {
      _orders = parsed;
      if (!hasNumbers) {
        _mode = _MatchMode.sequential;
      } else if (_textCtrl.text.trim().isNotEmpty && _orders.isNotEmpty) {
        _mode = _MatchMode.byNumber;
      }
    });
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ไม่พบข้อความในคลิปบอร์ด')),
      );
      return;
    }
    _textCtrl.text = text;
    _parse(text);
  }

  /// Returns list of (targetStopIndex0BasedInTargetStops?, targetStop?, ParsedBatchOrder)
  List<(int?, DeliveryStop?, ParsedBatchOrder)> _computeMatches() {
    final target = _targetStops;
    final results = <(int?, DeliveryStop?, ParsedBatchOrder)>[];
    for (var i = 0; i < _orders.length; i++) {
      final order = _orders[i];
      int? targetIdx;
      if (_mode == _MatchMode.byNumber && order.orderNumber != null) {
        final idx = order.orderNumber! - 1;
        if (idx >= 0 && idx < target.length) {
          targetIdx = idx;
        }
      } else {
        final idx = (_startAtStop - 1) + i;
        if (idx >= 0 && idx < target.length) {
          targetIdx = idx;
        }
      }
      results.add(
        (targetIdx, targetIdx != null ? target[targetIdx] : null, order),
      );
    }
    return results;
  }

  void _applyAll() {
    final matches = _computeMatches();
    final mapped = <String, ParsedBatchOrder>{};
    for (final (_, stop, order) in matches) {
      if (stop != null) {
        mapped[stop.id] = order;
      }
    }
    if (mapped.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ยังไม่มีออเดอร์ที่ตรงกับจำนวนจุดที่มาร์กไว้ครับ'),
        ),
      );
      return;
    }
    Navigator.pop(context, mapped);
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final cs = Theme.of(context).colorScheme;
    final targetStops = _targetStops;
    final matches = _computeMatches();
    final matchedCount = matches.where((m) => m.$2 != null).length;
    final selectedClient = _selectedClient;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset + 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'วางหลายออเดอร์ทีเดียว (จับคู่ลงหมุด)',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),

              // Target client selector so each client's 1..N numbers match cleanly
              if (widget.clients.isNotEmpty) ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ChoiceChip(
                        label: Text(
                          'ทุกเจ้า (${widget.stops.length})',
                          style: const TextStyle(fontSize: 12),
                        ),
                        selected: _targetClientId.isEmpty,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => _selectClient(''),
                      ),
                      ...widget.clients.map((c) {
                        final cnt = widget.stops
                            .where((s) => s.clientId == c.id)
                            .length;
                        final active = _targetClientId == c.id;
                        return Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: ChoiceChip(
                            avatar: Icon(
                              Icons.circle,
                              size: 11,
                              color: Color(c.colorValue),
                            ),
                            label: Text(
                              '${c.name} ($cnt)',
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: active,
                            selectedColor: Color(c.colorValue).withAlpha(45),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => _selectClient(c.id),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
              ],

              Text(
                selectedClient != null
                    ? 'จับคู่ลงหมุดของ "${selectedClient.name}" (${targetStops.length} จุด) — เลขข้อ 1, 2, 3 จะตรงกับหมุดของเจ้านี้โดยไม่ปนเจ้าอื่น'
                    : 'จับคู่ลงหมุดรวมทั้งหมด ${targetStops.length} จุด — วางออเดอร์ได้หลายข้อพร้อมกันโดยไม่ทับพิกัดเดิม',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _textCtrl,
                minLines: 4,
                maxLines: 6,
                onChanged: _parse,
                decoration: const InputDecoration(
                  hintText:
                      'วางข้อความหลายออเดอร์ที่นี่ เช่น:\n13.ส่งร้านส้มตำหน้าวัดเจ็ดยอด\n0647924827\n200\n14.กุ้งขาว 2 ถุง รพ.เชียงราย...\n0632644477\n200',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _pasteClipboard,
                      icon: const Icon(Icons.content_paste_go, size: 18),
                      label: const Text('วางจากคลิปบอร์ด'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () {
                      _textCtrl.clear();
                      setState(() => _orders = []);
                    },
                    child: const Text('ล้าง'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SegmentedButton<_MatchMode>(
                segments: const [
                  ButtonSegment(
                    value: _MatchMode.byNumber,
                    label: Text('จับคู่ตามเลขข้อ (13.→จุด13)'),
                  ),
                  ButtonSegment(
                    value: _MatchMode.sequential,
                    label: Text('เรียงต่อกันตามลำดับ'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (v) => setState(() => _mode = v.first),
              ),
              if (_mode == _MatchMode.sequential && targetStops.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('เริ่มใส่ตั้งแต่จุดที่: ',
                        style: TextStyle(fontSize: 13)),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _startAtStop > 1
                          ? () => setState(() => _startAtStop--)
                          : null,
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    Text(
                      '$_startAtStop',
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _startAtStop < targetStops.length
                          ? () => setState(() => _startAtStop++)
                          : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                ),
              ],
              if (_orders.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'ตัวอย่างการจับคู่ (พบ ${_orders.length} ออเดอร์ • ตรงหมุด $matchedCount จุด)',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: matches.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final (targetIdx, _, order) = matches[i];
                      final ok = targetIdx != null;
                      final badgeColor = selectedClient != null
                          ? Color(selectedClient.colorValue)
                          : cs.primary;
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: ok ? badgeColor : Colors.orange,
                          child: Text(
                            ok ? '${targetIdx + 1}' : '?',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        title: Text(
                          order.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          [
                            ok
                                ? '→ ลงจุดที่ ${targetIdx + 1}${selectedClient != null ? ' (${selectedClient.name})' : ''}'
                                : '⚠️ ยังไม่มีจุดที่ ${order.orderNumber ?? (_startAtStop + i)} (ข้าม)',
                            if (order.phone.isNotEmpty) '📞 ${order.phone}',
                            if (order.codAmount > 0)
                              'COD ฿${order.codAmount.round()}',
                          ].join(' • '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: ok ? null : Colors.orange,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: matchedCount > 0 ? _applyAll : null,
                icon: const Icon(Icons.done_all),
                label: Text('บันทึกข้อมูลลงหมุดทั้งหมด ($matchedCount จุด)'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
