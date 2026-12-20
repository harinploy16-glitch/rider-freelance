import 'package:flutter/material.dart';
import '../models/delivery_models.dart';

class ClientManagerSheet extends StatefulWidget {
  const ClientManagerSheet({
    super.key,
    required this.clients,
    required this.stopCountsByClient,
    required this.onChanged,
  });

  final List<DeliveryClient> clients;
  final Map<String, int> stopCountsByClient;
  final ValueChanged<List<DeliveryClient>> onChanged;

  @override
  State<ClientManagerSheet> createState() => _ClientManagerSheetState();
}

class _ClientManagerSheetState extends State<ClientManagerSheet> {
  late List<DeliveryClient> _clients;
  final _newNameCtrl = TextEditingController();
  int _newColorValue = DeliveryClient.presetColorValues[2];

  @override
  void initState() {
    super.initState();
    _clients = widget.clients.map((c) => c.copyWith()).toList();
    _pickNextUnusedColor();
  }

  @override
  void dispose() {
    _newNameCtrl.dispose();
    super.dispose();
  }

  void _pickNextUnusedColor() {
    final used = _clients.map((c) => c.colorValue).toSet();
    final next = DeliveryClient.presetColorValues.firstWhere(
      (v) => !used.contains(v),
      orElse: () => DeliveryClient.presetColorValues[
          _clients.length % DeliveryClient.presetColorValues.length],
    );
    _newColorValue = next;
  }

  void _notifyParent() {
    widget.onChanged(_clients.map((c) => c.copyWith()).toList());
  }

  void _addClient() {
    final name = _newNameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('กรุณาใส่ชื่อลูกค้า / ร้านค้าก่อนครับ')),
      );
      return;
    }
    setState(() {
      _clients.add(
        DeliveryClient(
          id: 'cl_${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          colorValue: _newColorValue,
        ),
      );
      _newNameCtrl.clear();
      _pickNextUnusedColor();
    });
    _notifyParent();
  }

  Future<void> _editClient(DeliveryClient client) async {
    final ctrl = TextEditingController(text: client.name);
    var selectedColor = client.colorValue;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('แก้ไขข้อมูลลูกค้า / เจ้า'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'ชื่อลูกค้า / ร้านค้า',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'สีหมุดและป้ายกำกับ',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: DeliveryClient.presetColorValues.map((cv) {
                  final active = cv == selectedColor;
                  return GestureDetector(
                    onTap: () => setDialogState(() => selectedColor = cv),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Color(cv),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: active ? Colors.black87 : Colors.white,
                          width: active ? 3 : 1.5,
                        ),
                      ),
                      child: active
                          ? const Icon(Icons.check,
                              size: 16, color: Colors.white)
                          : null,
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('ยกเลิก'),
            ),
            FilledButton(
              onPressed: () {
                if (ctrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('บันทึก'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && mounted) {
      setState(() {
        client.name = ctrl.text.trim();
        client.colorValue = selectedColor;
      });
      _notifyParent();
    }
    ctrl.dispose();
  }

  Future<void> _deleteClient(DeliveryClient client) async {
    final count = widget.stopCountsByClient[client.id] ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('ลบ "${client.name}"?'),
        content: Text(
          count > 0
              ? 'ขณะนี้มีจุดส่ง $count จุดของเจ้านี้อยู่ในรอบปัจจุบัน\n'
                  'จุดส่งจะไม่ถูกลบ แต่จะถูกย้ายไปเป็น "ไม่ระบุเจ้า" แทนครับ'
              : 'ต้องการลบรายชื่อลูกค้าเจ้านี้ออกจากระบบใช่ไหมครับ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ลบ'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      setState(() {
        _clients.removeWhere((c) => c.id == client.id);
      });
      _notifyParent();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset + 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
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
                      'จัดการลูกค้า / เจ้าที่ใช้บริการ',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const Text(
                'ตั้งชื่อและสีแยกแต่ละเจ้า เพื่อให้ดูหมุดบนแผนที่ วางชุดออเดอร์ และสรุปยอด COD แยกกันได้ชัดเจนครับ',
                style: TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
              const SizedBox(height: 12),

              // Current clients list
              if (_clients.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'ยังไม่มีรายชื่อลูกค้า เพิ่มด้านล่างได้เลยครับ',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _clients.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final c = _clients[i];
                      final count = widget.stopCountsByClient[c.id] ?? 0;
                      return ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: Color(c.colorValue),
                          child: const Icon(
                            Icons.storefront,
                            size: 16,
                            color: Colors.white,
                          ),
                        ),
                        title: Text(
                          c.name,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text('รอบปัจจุบัน $count จุด'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'แก้ไขชื่อ/สี',
                              icon: const Icon(Icons.edit_outlined, size: 20),
                              onPressed: () => _editClient(c),
                            ),
                            IconButton(
                              tooltip: 'ลบเจ้านี้',
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 20,
                                color: Colors.red,
                              ),
                              onPressed: () => _deleteClient(c),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),

              const SizedBox(height: 12),
              // Add new client card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withAlpha(110),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'เพิ่มลูกค้า / เจ้าใหม่',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _newNameCtrl,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _addClient(),
                            decoration: const InputDecoration(
                              hintText: 'เช่น ร้านกุ้งสด, ร้านเจ๊บี...',
                              border: OutlineInputBorder(),
                              isDense: true,
                              filled: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: _addClient,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('เพิ่ม'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: DeliveryClient.presetColorValues.map((cv) {
                        final selected = cv == _newColorValue;
                        return GestureDetector(
                          onTap: () => setState(() => _newColorValue = cv),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(cv),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected ? cs.onSurface : Colors.white,
                                width: selected ? 2.5 : 1.5,
                              ),
                            ),
                            child: selected
                                ? const Icon(Icons.check,
                                    size: 15, color: Colors.white)
                                : null,
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: () => Navigator.pop(context),
                child: const Text('เสร็จสิ้น'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
