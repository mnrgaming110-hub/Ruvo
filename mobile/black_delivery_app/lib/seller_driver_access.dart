import 'package:material_ui/material_ui.dart';

import 'food_marketplace.dart';

class SellerDriverAccessScreen extends StatefulWidget {
  const SellerDriverAccessScreen({
    super.key,
    required this.token,
    required this.request,
  });

  final String token;
  final FoodRequest request;

  @override
  State<SellerDriverAccessScreen> createState() => _SellerDriverAccessState();
}

class _SellerDriverAccessState extends State<SellerDriverAccessScreen> {
  static const path = '/api/food/seller/driver-access';
  final phone = TextEditingController();
  late Future<List<dynamic>> drivers = load();
  bool pending = false;

  @override
  void dispose() {
    phone.dispose();
    super.dispose();
  }

  Future<List<dynamic>> load() async {
    final result = await widget.request(path, token: widget.token);
    return result['drivers'] as List;
  }

  Future<void> update({String? number, int? driverId}) async {
    if (pending) return;
    final enabled = driverId == null;
    if (enabled && !RegExp(r'^(?:\+94|94|0)?7\d{8}$').hasMatch(number ?? '')) {
      notice('Enter a verified rider’s Sri Lankan mobile number.');
      return;
    }
    setState(() => pending = true);
    try {
      await widget.request(
        path,
        token: widget.token,
        body: {
          'phone': ?number,
          'driver_id': ?driverId,
          'enabled': enabled,
        },
      );
      if (!mounted) return;
      if (enabled) phone.clear();
      setState(() {
        drivers = load();
      });
      notice(enabled ? 'Rider access granted.' : 'Rider access removed.');
    } catch (error) {
      if (mounted) notice('Could not update rider access. $error');
    } finally {
      if (mounted) setState(() => pending = false);
    }
  }

  void notice(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Rider menu access')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Choose which registered riders can edit your menu and stock.',
        ),
        const SizedBox(height: 12),
        TextField(
          controller: phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Rider phone number'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: pending ? null : () => update(number: phone.text.trim()),
          child: const Text('Grant menu access'),
        ),
        const SizedBox(height: 16),
        FutureBuilder<List<dynamic>>(
          future: drivers,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return TextButton(
                onPressed: () => setState(() {
                  drivers = load();
                }),
                child: const Text('Could not load riders. Try again'),
              );
            }
            final assigned = snapshot.data ?? [];
            if (assigned.isEmpty) {
              return const Text('No riders have access yet.');
            }
            return Column(
              children: [
                for (final driver in assigned)
                  ListTile(
                    title: Text(driver['name'] as String),
                    subtitle: Text('Phone ending ${driver['phone_suffix']}'),
                    trailing: TextButton(
                      onPressed: pending
                          ? null
                          : () => update(driverId: driver['id'] as int),
                      child: const Text('Remove access'),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );
}
