import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class WhatsAppGuestOrderCard extends StatelessWidget {
  const WhatsAppGuestOrderCard({
    super.key,
    required this.order,
    required this.busy,
    required this.onStatus,
  });

  final Map<String, dynamic> order;
  final bool busy;
  final Future<void> Function(String status, {int? fee, String? eta}) onStatus;

  Future<void> _accept(BuildContext context) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Accept WhatsApp order'),
        content: const Text(
          'Match the reference with the WhatsApp message before accepting.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Accept request'),
          ),
        ],
      ),
    );
    if (accepted == true && context.mounted) await onStatus('accepted');
  }

  @override
  Widget build(BuildContext context) {
    final id = order['id'] as String;
    final status = order['status'] as String;
    final pickup = order['pickup_stop'] as String?;
    final subtotal = (order['subtotal'] as num).toInt();
    final fee = (order['fee'] as num?)?.toInt() ?? 0;
    final items = (order['items'] as List).whereType<Map>();
    final reference = id.substring(0, 8);
    return Card(
      key: ValueKey(id),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'WhatsApp · $reference',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (status != 'delivered') ...[
              Text(order['name'] as String),
              Text(
                pickup == null
                    ? 'Delivery · ${order['address']}'
                    : 'Pickup · $pickup',
              ),
            ],
            for (final item in items)
              Text('${item['quantity']} × ${item['name']}'),
            Text('Total · Rs. ${subtotal + fee}'),
            if (status == 'pending')
              FilledButton(
                onPressed: busy ? null : () => _accept(context),
                child: const Text('Accept WhatsApp order'),
              ),
            if (status == 'accepted' || status == 'ready')
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () async {
                            final handoff = pickup == null
                                ? 'Delivery'
                                : 'Pickup at $pickup';
                            await Clipboard.setData(
                              ClipboardData(
                                text:
                                    'RUVO $reference confirmed. $handoff. Total Rs. ${subtotal + fee}.',
                              ),
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Confirmation copied. Paste it in the customer’s WhatsApp chat.',
                                  ),
                                ),
                              );
                            }
                          },
                    child: const Text('Copy confirmation'),
                  ),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => onStatus(
                            status == 'accepted' ? 'ready' : 'delivered',
                          ),
                    child: Text(
                      status == 'accepted' ? 'Mark ready' : 'Mark delivered',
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
