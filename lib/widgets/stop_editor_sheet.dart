import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../models/delivery_models.dart';
import '../services/link_parser.dart';

class StopEditorResult {
  StopEditorResult({
    this.stop,
    this.deleted = false,
    this.requestMapPick = false,
    this.draftStop,
  });

  final DeliveryStop? stop;
  final bool deleted;
  final bool requestMapPick;
  final DeliveryStop? draftStop;
}

class StopEditorSheet extends StatefulWidget {
  const StopEditorSheet({
    super.key,
    this.initialStop,
    this.isEditing = false,
    this.clients = const [],
    this.defaultClientId = '',
  });

  final DeliveryStop? initialStop;
  final bool isEditing;
  final List<DeliveryClient> clients;
  final String defaultClientId;

  @override
  State<StopEditorSheet> createState() => _StopEditorSheetState();
}

class _StopEditorSheetState extends State<StopEditorSheet> {
  final _rawCtrl = TextEditingController();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _addrCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _codCtrl;
  late final TextEditingController _latCtrl;
  late final TextEditingController _lngCtrl;
  late final TextEditingController _noteCtrl;

  late String _clientId;
  late StopStatus _status;
  late StopPriority _priority;
  String _photoPath = '';
  bool _parsing = false;
  String _parseSummary = '';

  @override
  void initState() {
    super.initState();
    final s = widget.initialStop;
    _nameCtrl = TextEditingController(text: s?.customerName ?? '');
    _addrCtrl = TextEditingController(text: s?.address ?? '');
    _phoneCtrl = TextEditingController(text: s?.phone ?? '');
    _codCtrl = TextEditingController(
      text: s != null && s.codAmount > 0 ? s.codAmount.round().toString() : '',
    );
    _latCtrl = TextEditingController(
      text: s?.lat != null ? s!.lat!.toStringAsFixed(6) : '',
    );
    _lngCtrl = TextEditingController(
      text: s?.lng != null ? s!.lng!.toStringAsFixed(6) : '',
    );
    _noteCtrl = TextEditingController(text: s?.note ?? '');
    _clientId = s != null
        ? (s.clientId.isNotEmpty || widget.isEditing
            ? s.clientId
            : widget.defaultClientId)
        : widget.defaultClientId;
    _status = s?.status ?? StopStatus.pending;
    _priority = s?.priority ?? StopPriority.normal;
    _photoPath = s?.photoPath ?? '';
  }

  @override
  void dispose() {
    _rawCtrl.dispose();
    _nameCtrl.dispose();
    _addrCtrl.dispose();
    _phoneCtrl.dispose();
    _codCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  DeliveryStop _buildCurrentDraft() {
    final lat = double.tryParse(_latCtrl.text.trim());
    final lng = double.tryParse(_lngCtrl.text.trim());
    return DeliveryStop(
      id: widget.initialStop?.id ??
          'st_${DateTime.now().microsecondsSinceEpoch}',
      clientId: _clientId,
      customerName: _nameCtrl.text.trim(),
      address: _addrCtrl.text.trim().isNotEmpty
          ? _addrCtrl.text.trim()
          : _nameCtrl.text.trim(),
      phone: _phoneCtrl.text.trim(),
      codAmount: double.tryParse(_codCtrl.text.replaceAll(',', '').trim()) ?? 0,
      note: _noteCtrl.text.trim(),
      lat: lat,
      lng: lng,
      status: _status,
      priority: _priority,
      photoPath: _photoPath,
      completedAt: _status == StopStatus.delivered
          ? (widget.initialStop?.completedAt ?? DateTime.now())
          : null,
    );
  }

  void _applyParsedResult(ParsedPinResult parsed, {bool showBanner = true}) {
    final found = <String>[];
    setState(() {
      if (parsed.name.isNotEmpty) {
        _nameCtrl.text = parsed.name;
        found.add('ชื่อ');
      }
      if (parsed.address.isNotEmpty) {
        _addrCtrl.text = parsed.address;
        found.add('ที่อยู่');
      }
      if (parsed.phone.isNotEmpty) {
        _phoneCtrl.text = parsed.phone;
        found.add('เบอร์ ${parsed.phone}');
      }
      if (parsed.codAmount > 0) {
        _codCtrl.text = parsed.codAmount.round().toString();
        found.add('COD ฿${parsed.codAmount.round()}');
      }
      if (parsed.note.isNotEmpty) {
        _noteCtrl.text = parsed.note;
      }
      // Only overwrite Lat/Lng if pasted text actually contained coordinates/map link!
      if (parsed.point != null) {
        _latCtrl.text = parsed.point!.latitude.toStringAsFixed(6);
        _lngCtrl.text = parsed.point!.longitude.toStringAsFixed(6);
        found.add('พิกัด');
      }
      if (showBanner) {
        _parseSummary = found.isEmpty
            ? 'แยกข้อมูลไม่เจอ ลองเช็กข้อความอีกครั้งครับ'
            : 'แยกอัตโนมัติแล้ว: ${found.join(' • ')}';
      }
    });
  }

  Future<void> _parseRawText(String text, {bool resolveUrl = true}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    // 1. Instant offline split (0ms) for Name, Address, Phone, COD, direct coords
    final offline = LinkParser.parseOffline(trimmed);
    _applyParsedResult(offline, showBanner: true);

    // 2. If there is a short URL without direct coords, resolve asynchronously
    if (resolveUrl &&
        offline.point == null &&
        offline.sourceUrl.startsWith('http')) {
      setState(() => _parsing = true);
      try {
        final full = await LinkParser.parseAsync(trimmed);
        if (!mounted) return;
        _applyParsedResult(full, showBanner: true);
      } finally {
        if (mounted) setState(() => _parsing = false);
      }
    }
  }

  Future<void> _pasteAndClassifyFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ยังไม่มีข้อความในคลิปบอร์ด')),
      );
      return;
    }
    _rawCtrl.text = text;
    await _parseRawText(text);
  }

  Future<void> _takePodPhoto() async {
    try {
      final img = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 75,
        maxWidth: 1280,
      );
      if (img != null && mounted) {
        setState(() => _photoPath = img.path);
      }
    } catch (_) {}
  }

  void _save() {
    final draft = _buildCurrentDraft();
    final pt = draft.point;
    if (pt == null ||
        pt.latitude < -90 ||
        pt.latitude > 90 ||
        pt.longitude < -180 ||
        pt.longitude > 180) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('กรุณาระบุพิกัด หรือกดปุ่ม "เลือกพิกัดบนแผนที่" ก่อนบันทึก'),
        ),
      );
      return;
    }
    Navigator.pop(context, StopEditorResult(stop: draft));
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset + 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.isEditing ? 'เพิ่มรายละเอียด / แก้ไขจุดส่ง' : 'เพิ่มจุดจัดส่ง',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),

            // Smart One-Paste Box (ALWAYS visible — both when editing marked pins & adding new!)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withAlpha(90),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: cs.primary.withAlpha(100)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.auto_fix_high, size: 18),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'วางข้อความลูกค้าครั้งเดียว (แยกชื่อ/ที่อยู่/เบอร์/COD อัตโนมัติ)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _rawCtrl,
                    minLines: 2,
                    maxLines: 4,
                    onChanged: (val) {
                      // Auto-classify immediately when user pastes multi-char text
                      if (val.trim().length >= 8) {
                        _parseRawText(val, resolveUrl: false);
                      }
                    },
                    decoration: const InputDecoration(
                      hintText:
                          'เช่น คุณสมชาย 123/4 ซ.ลาดพร้าว 101 089-123-4567 350\n(วางได้ทั้งชื่อ ที่อยู่ เบอร์ ราคา ลิงก์แผนที่)',
                      border: OutlineInputBorder(),
                      isDense: true,
                      filled: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _parsing
                              ? null
                              : _pasteAndClassifyFromClipboard,
                          icon: const Icon(Icons.content_paste_go, size: 17),
                          label: const Text('วางจากคลิปบอร์ด & แยกทันที'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: _parsing
                            ? null
                            : () => _parseRawText(_rawCtrl.text),
                        child: _parsing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('แยกข้อมูล'),
                      ),
                    ],
                  ),
                  if (_parseSummary.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      _parseSummary,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            if (widget.clients.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'ลูกค้า / เจ้าที่ใช้บริการส่งของ',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ...widget.clients.map((c) {
                    final selected = _clientId == c.id;
                    return ChoiceChip(
                      avatar: Icon(
                        Icons.circle,
                        size: 11,
                        color: Color(c.colorValue),
                      ),
                      label: Text(
                        c.name,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      selected: selected,
                      selectedColor: Color(c.colorValue).withAlpha(48),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _clientId = c.id),
                    );
                  }),
                  ChoiceChip(
                    label: const Text('ไม่ระบุ', style: TextStyle(fontSize: 12.5)),
                    selected: _clientId.isEmpty,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _clientId = ''),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'ชื่อผู้รับ / ชื่อจุดส่ง',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _addrCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'ที่อยู่ / รายละเอียดตำแหน่ง',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(
                      labelText: 'เบอร์โทรลูกค้า',
                      prefixIcon: Icon(Icons.phone, size: 18),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _codCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'ยอด COD (บาท)',
                      prefixIcon: Icon(Icons.payments_outlined, size: 18),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _latCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'ละติจูด (Lat)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _lngCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'ลองจิจูด (Lng)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(
                  context,
                  StopEditorResult(
                    requestMapPick: true,
                    draftStop: _buildCurrentDraft(),
                  ),
                );
              },
              icon: const Icon(Icons.add_location_alt_outlined),
              label: const Text('ย้าย/เลือกพิกัดบนแผนที่'),
            ),
            const SizedBox(height: 10),
            const Text(
              'ลำดับความสำคัญ (สำหรับปุ่มจัดเรียงอัตโนมัติ)',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            SegmentedButton<StopPriority>(
              segments: const [
                ButtonSegment(
                  value: StopPriority.first,
                  label: Text('ส่งก่อน'),
                  icon: Icon(Icons.bolt, size: 16),
                ),
                ButtonSegment(
                  value: StopPriority.normal,
                  label: Text('ปกติ'),
                ),
                ButtonSegment(
                  value: StopPriority.last,
                  label: Text('ส่งท้ายสุด'),
                  icon: Icon(Icons.flag, size: 16),
                ),
              ],
              selected: {_priority},
              onSelectionChanged: (v) => setState(() => _priority = v.first),
            ),
            const SizedBox(height: 10),
            const Text(
              'สถานะจัดส่ง',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('รอส่ง'),
                  selected: _status == StopStatus.pending,
                  onSelected: (_) => setState(() => _status = StopStatus.pending),
                ),
                ChoiceChip(
                  label: const Text('ส่งแล้ว'),
                  selected: _status == StopStatus.delivered,
                  onSelected: (_) =>
                      setState(() => _status = StopStatus.delivered),
                ),
                ChoiceChip(
                  label: const Text('พักไว้'),
                  selected: _status == StopStatus.deferred,
                  onSelected: (_) =>
                      setState(() => _status = StopStatus.deferred),
                ),
                ChoiceChip(
                  label: const Text('ไม่สำเร็จ'),
                  selected: _status == StopStatus.failed,
                  onSelected: (_) => setState(() => _status = StopStatus.failed),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'หมายเหตุ (เช่น ฝากป้อมยาม, บ้านสีฟ้า)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _takePodPhoto,
                  icon: const Icon(Icons.camera_alt_outlined, size: 18),
                  label: Text(_photoPath.isEmpty
                      ? 'ถ่ายรูปหลักฐาน (POD)'
                      : 'ถ่ายรูปใหม่'),
                ),
                if (_photoPath.isNotEmpty && File(_photoPath).existsSync()) ...[
                  const SizedBox(width: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.file(
                      File(_photoPath),
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                if (widget.isEditing) ...[
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                    ),
                    onPressed: () =>
                        Navigator.pop(context, StopEditorResult(deleted: true)),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('ลบ'),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _save,
                    icon: const Icon(Icons.save),
                    label: const Text('บันทึกจุดส่ง'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
