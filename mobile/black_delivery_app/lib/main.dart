import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BlackDeliveryApp());
}

// =====================================================
// COLORS
// =====================================================

class AppColors {
  static const orange = Color(0xFFFF6900);
  static const orangeDark = Color(0xFFED4E00);
  static const green = Color(0xFF159B60);
  static const background = Color(0xFFFFFEFC);
  static const text = Color(0xFF202124);
  static const grey = Color(0xFF777777);
  static const white = Colors.white;
}

// =====================================================
// APP
// =====================================================

class BlackDeliveryApp extends StatelessWidget {
  const BlackDeliveryApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'BLACK DELIVERY',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: AppColors.background,
        colorScheme: ColorScheme.fromSeed(
          seedColor: AppColors.orange,
          primary: AppColors.orange,
        ),
      ),
      home: const WelcomeScreen(),
    );
  }
}

// =====================================================
// LOGO
// =====================================================

class BrandLogo extends StatelessWidget {
  final double size;

  const BrandLogo({super.key, this.size = 50});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.speed_rounded,
          size: size,
          color: AppColors.orange,
        ),
        const SizedBox(width: 5),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const [
            Text(
              'BLACK',
              style: TextStyle(
                fontSize: 23,
                fontWeight: FontWeight.w900,
                color: Colors.black,
              ),
            ),
            Text(
              'DELIVERY',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w900,
                color: AppColors.orange,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// =====================================================
// USER ROLE
// =====================================================

enum UserRole {
  customer,
  driver,
}

// =====================================================
// WELCOME SCREEN
// =====================================================

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  void openRegistration(BuildContext context, UserRole role) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RegistrationScreen(role: role),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 36,
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 12),

                    const BrandLogo(),

                    const SizedBox(height: 24),

                    const Text(
                      'Your Everyday\nDelivery Partner',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 32,
                        height: 1.12,
                        fontWeight: FontWeight.w900,
                        fontStyle: FontStyle.italic,
                        color: Colors.black,
                      ),
                    ),

                    const SizedBox(height: 12),

                    const Text(
                      'Food • Parcels • Groceries • More',
                      style: TextStyle(
                        fontSize: 15,
                        color: AppColors.grey,
                      ),
                    ),

                    const SizedBox(height: 20),

                    const DeliveryArtwork(),

                    const SizedBox(height: 20),

                    const Row(
                      children: [
                        CategoryTile(
                          icon: Icons.restaurant,
                          label: 'Food',
                          color: Color(0xFFFF8500),
                        ),
                        CategoryTile(
                          icon: Icons.inventory_2,
                          label: 'Parcel',
                          color: Color(0xFF20A46B),
                        ),
                        CategoryTile(
                          icon: Icons.shopping_basket,
                          label: 'Groceries',
                          color: Color(0xFFE94C4C),
                        ),
                        CategoryTile(
                          icon: Icons.medical_services,
                          label: 'Pharmacy',
                          color: Color(0xFF9944C7),
                        ),
                      ],
                    ),

                    const SizedBox(height: 22),

                    SizedBox(
                      width: double.infinity,
                      height: 85,
                      child: FilledButton(
                        onPressed: () => openRegistration(
                          context,
                          UserRole.customer,
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.orange,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        child: const Row(
                          children: [
                            Icon(
                              Icons.shopping_bag,
                              size: 32,
                            ),
                            SizedBox(width: 15),
                            Expanded(
                              child: Column(
                                mainAxisAlignment:
                                    MainAxisAlignment.center,
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Order Now',
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  Text('Get what you need'),
                                ],
                              ),
                            ),
                            Icon(Icons.arrow_forward, size: 30),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),

                    SizedBox(
                      width: double.infinity,
                      height: 82,
                      child: OutlinedButton(
                        onPressed: () => openRegistration(
                          context,
                          UserRole.driver,
                        ),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: const Color(0xFFF4FFF8),
                          foregroundColor: AppColors.green,
                          side: const BorderSide(
                            color: Color(0xFFB9EAD1),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        child: const Row(
                          children: [
                            Icon(
                              Icons.delivery_dining,
                              size: 42,
                            ),
                            SizedBox(width: 15),
                            Expanded(
                              child: Column(
                                mainAxisAlignment:
                                    MainAxisAlignment.center,
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Become a Driver',
                                    style: TextStyle(
                                      color: Colors.black,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  Text(
                                    'Deliver & Earn',
                                    style: TextStyle(
                                      color: AppColors.grey,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(Icons.arrow_forward, size: 30),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 25),

                    const Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        FeatureItem(
                          icon: Icons.verified_user,
                          label: 'Secure',
                        ),
                        FeatureItem(
                          icon: Icons.bolt,
                          label: 'Fast',
                        ),
                        FeatureItem(
                          icon: Icons.headset_mic,
                          label: '24/7 Support',
                        ),
                        FeatureItem(
                          icon: Icons.sell,
                          label: 'Best Prices',
                        ),
                      ],
                    ),

                    const SizedBox(height: 20),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// =====================================================
// DELIVERY ARTWORK
// =====================================================

class DeliveryArtwork extends StatelessWidget {
  const DeliveryArtwork({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 250,
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(23),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFFDDF3FF),
            Color(0xFFF1FAFF),
            Color(0xFFDDF0D5),
          ],
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 65,
            child: Container(
              decoration: const BoxDecoration(
                color: Color(0xFF626E76),
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(70),
                ),
              ),
            ),
          ),

          const Positioned(
            top: 12,
            right: 12,
            child: Icon(
              Icons.location_on,
              color: AppColors.orange,
              size: 30,
            ),
          ),

          Positioned(
            bottom: 20,
            left: 0,
            right: 0,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  width: 115,
                  height: 85,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [
                        Color(0xFFFF8A20),
                        Color(0xFFE94E00),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.flash_on,
                        color: Colors.white,
                        size: 22,
                      ),
                      Text(
                        'BLACK',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 17,
                        ),
                      ),
                      Text(
                        'DELIVERY',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),

                const Icon(
                  Icons.delivery_dining,
                  size: 130,
                  color: Color(0xFF263746),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// =====================================================
// CATEGORY
// =====================================================

class CategoryTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const CategoryTile({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 27),
            const SizedBox(height: 7),
            FittedBox(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =====================================================
// FEATURES
// =====================================================

class FeatureItem extends StatelessWidget {
  final IconData icon;
  final String label;

  const FeatureItem({
    super.key,
    required this.icon,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, color: AppColors.orange, size: 26),
        const SizedBox(height: 6),
        Text(
          label,
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

// =====================================================
// REGISTRATION
// =====================================================

class RegistrationScreen extends StatefulWidget {
  final UserRole role;

  const RegistrationScreen({
    super.key,
    required this.role,
  });

  @override
  State<RegistrationScreen> createState() =>
      _RegistrationScreenState();
}

class _RegistrationScreenState extends State<RegistrationScreen> {
  final nameController = TextEditingController();
  final phoneController = TextEditingController();

  final formKey = GlobalKey<FormState>();

  bool get isDriver => widget.role == UserRole.driver;

  @override
  void dispose() {
    nameController.dispose();
    phoneController.dispose();
    super.dispose();
  }

  void continueRegistration() {
    if (!formKey.currentState!.validate()) return;

    if (isDriver) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => DriverDashboard(
            driverName: nameController.text.trim(),
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Details validated. OTP authentication integration is next.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const BrandLogo(size: 38),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Icon(
                    isDriver
                        ? Icons.delivery_dining
                        : Icons.shopping_bag,
                    size: 65,
                    color: isDriver
                        ? AppColors.green
                        : AppColors.orange,
                  ),
                ),

                const SizedBox(height: 25),

                Text(
                  isDriver
                      ? 'Become a delivery partner'
                      : 'Create your account',
                  style: const TextStyle(
                    fontSize: 25,
                    fontWeight: FontWeight.w900,
                  ),
                ),

                const SizedBox(height: 28),

                const Text('FULL NAME'),

                const SizedBox(height: 10),

                TextFormField(
                  controller: nameController,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    hintText: 'Enter your full name',
                    prefixIcon: Icon(Icons.person_outline),
                  ),
                  validator: (value) {
                    if (value == null ||
                        value.trim().length < 3) {
                      return 'Enter your full name';
                    }
                    return null;
                  },
                ),

                const SizedBox(height: 25),

                const Text('PHONE NUMBER'),

                const SizedBox(height: 10),

                TextFormField(
                  controller: phoneController,
                  keyboardType: TextInputType.phone,
                  maxLength: 9,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: const InputDecoration(
                    hintText: '77 123 4567',
                    prefixIcon: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 15),
                      child: Center(
                        widthFactor: 1,
                        child: Text(
                          '+94',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    counterText: '',
                  ),
                  validator: (value) {
                    final phone = value?.trim() ?? '';

                    if (!RegExp(r'^[1-9][0-9]{8}$')
                        .hasMatch(phone)) {
                      return 'Enter a valid 9-digit number';
                    }

                    return null;
                  },
                ),

                const SizedBox(height: 30),

                SizedBox(
                  width: double.infinity,
                  height: 55,
                  child: FilledButton(
                    onPressed: continueRegistration,
                    child: const Text('CONTINUE'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// =====================================================
// DRIVER AVAILABILITY STATES
// =====================================================

enum DriverStatus {
  available,
  unavailable,
  breakTime,
  busy,
}

// =====================================================
// AVAILABILITY CONTROLLER
// =====================================================

class AvailabilityController extends ChangeNotifier {
  DriverStatus status = DriverStatus.available;

  DateTime? returnTime;

  Timer? returnTimer;

  final List<bool> workingDays = List.filled(7, true);

  TimeOfDay startTime = const TimeOfDay(
    hour: 8,
    minute: 0,
  );

  TimeOfDay endTime = const TimeOfDay(
    hour: 20,
    minute: 0,
  );

  String get statusLabel {
    switch (status) {
      case DriverStatus.available:
        return 'Available';
      case DriverStatus.unavailable:
        return 'Unavailable';
      case DriverStatus.breakTime:
        return 'On Break';
      case DriverStatus.busy:
        return 'Busy';
    }
  }

  Color get statusColor {
    switch (status) {
      case DriverStatus.available:
        return AppColors.green;
      case DriverStatus.unavailable:
        return Colors.red;
      case DriverStatus.breakTime:
        return Colors.orange;
      case DriverStatus.busy:
        return Colors.blue;
    }
  }

  void _cancelTimer() {
    returnTimer?.cancel();
    returnTimer = null;
  }

  void _setTemporaryUnavailable(
    DateTime until,
    DriverStatus newStatus,
  ) {
    _cancelTimer();

    status = newStatus;
    returnTime = until;

    final duration = until.difference(DateTime.now());

    if (duration.isNegative || duration == Duration.zero) {
      status = DriverStatus.available;
      returnTime = null;
    } else {
      returnTimer = Timer(duration, () {
        status = DriverStatus.available;
        returnTime = null;
        notifyListeners();
      });
    }

    notifyListeners();
  }

  void setAvailable() {
    _cancelTimer();
    status = DriverStatus.available;
    returnTime = null;
    notifyListeners();
  }

  void unavailableToday() {
    final now = DateTime.now();

    final until = DateTime(
      now.year,
      now.month,
      now.day + 1,
    );

    _setTemporaryUnavailable(
      until,
      DriverStatus.unavailable,
    );
  }

  void unavailableUntil(DateTime until) {
    if (!until.isAfter(DateTime.now())) return;

    _setTemporaryUnavailable(
      until,
      DriverStatus.unavailable,
    );
  }

  void emergencyOff() {
    _cancelTimer();

    status = DriverStatus.unavailable;
    returnTime = null;

    notifyListeners();
  }

  void takeBreak(int minutes) {
    final until = DateTime.now().add(
      Duration(minutes: minutes),
    );

    _setTemporaryUnavailable(
      until,
      DriverStatus.breakTime,
    );
  }

  void setBusy() {
    _cancelTimer();
    status = DriverStatus.busy;
    returnTime = null;
    notifyListeners();
  }

  void toggleDay(int index) {
    workingDays[index] = !workingDays[index];
    notifyListeners();
  }

  void setStartTime(TimeOfDay time) {
    startTime = time;
    notifyListeners();
  }

  void setEndTime(TimeOfDay time) {
    endTime = time;
    notifyListeners();
  }

  @override
  void dispose() {
    _cancelTimer();
    super.dispose();
  }
}

// =====================================================
// DRIVER DASHBOARD
// =====================================================

class DriverDashboard extends StatefulWidget {
  final String driverName;

  const DriverDashboard({
    super.key,
    required this.driverName,
  });

  @override
  State<DriverDashboard> createState() =>
      _DriverDashboardState();
}

class _DriverDashboardState extends State<DriverDashboard> {
  late final AvailabilityController availability;

  @override
  void initState() {
    super.initState();
    availability = AvailabilityController();
  }

  @override
  void dispose() {
    availability.dispose();
    super.dispose();
  }

  void openAvailability() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AvailabilityScreen(
          controller: availability,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8F8F8),
      appBar: AppBar(
        title: const BrandLogo(size: 38),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Hello, ${widget.driverName}!',
                style: const TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w900,
                ),
              ),

              const SizedBox(height: 6),

              const Text(
                'Welcome to your driver dashboard.',
                style: TextStyle(color: AppColors.grey),
              ),

              const SizedBox(height: 25),

              // AVAILABILITY CARD

              AnimatedBuilder(
                animation: availability,
                builder: (context, child) {
                  return Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: 0.04,
                          ),
                          blurRadius: 15,
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment:
                          CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'YOUR AVAILABILITY',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppColors.grey,
                          ),
                        ),

                        const SizedBox(height: 18),

                        Row(
                          children: [
                            Container(
                              width: 13,
                              height: 13,
                              decoration: BoxDecoration(
                                color: availability.statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),

                            const SizedBox(width: 10),

                            Text(
                              availability.statusLabel,
                              style: TextStyle(
                                fontSize: 23,
                                fontWeight: FontWeight.w900,
                                color: availability.statusColor,
                              ),
                            ),
                          ],
                        ),

                        if (availability.returnTime != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Text(
                              'Returning: ${availability.returnTime}',
                              style: const TextStyle(
                                color: AppColors.grey,
                              ),
                            ),
                          ),

                        const SizedBox(height: 20),

                        SizedBox(
                          width: double.infinity,
                          height: 52,
                          child: FilledButton(
                            onPressed: openAvailability,
                            child: const Text(
                              'MANAGE AVAILABILITY',
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              const SizedBox(height: 25),

              const Text(
                'DRIVER SERVICES',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),

              const SizedBox(height: 15),

              const DashboardTile(
                icon: Icons.delivery_dining,
                title: 'Delivery Requests',
                subtitle: 'View new delivery requests',
              ),

              const DashboardTile(
                icon: Icons.account_balance_wallet,
                title: 'My Earnings',
                subtitle: 'View your earnings summary',
              ),

              const DashboardTile(
                icon: Icons.history,
                title: 'Delivery History',
                subtitle: 'View completed deliveries',
              ),

              DashboardTile(
                icon: Icons.calendar_month,
                title: 'Work Schedule',
                subtitle: 'Manage working days and hours',
                onTap: openAvailability,
              ),

              const DashboardTile(
                icon: Icons.person_outline,
                title: 'My Profile',
                subtitle: 'Manage your driver information',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// =====================================================
// DASHBOARD TILE
// =====================================================

class DashboardTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const DashboardTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.all(12),
        leading: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF0E6),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Icon(
            icon,
            color: AppColors.orange,
          ),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
          ),
        ),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.arrow_forward_ios, size: 16),
      ),
    );
  }
}

// =====================================================
// AVAILABILITY MANAGEMENT SCREEN
// =====================================================

class AvailabilityScreen extends StatelessWidget {
  final AvailabilityController controller;

  const AvailabilityScreen({
    super.key,
    required this.controller,
  });

  Future<void> chooseUnavailableUntil(
    BuildContext context,
  ) async {
    final now = DateTime.now();

    final date = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(days: 1)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );

    if (date == null || !context.mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(
        now.add(const Duration(hours: 4)),
      ),
    );

    if (time == null || !context.mounted) return;

    final until = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );

    if (!until.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Choose a future return time.'),
        ),
      );
      return;
    }

    controller.unavailableUntil(until);
  }

  Future<void> chooseBreak(BuildContext context) async {
    final duration = await showModalBottomSheet<int>(
      context: context,
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'Choose your break',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),

              for (final minutes in [15, 30, 60, 120])
                ListTile(
                  leading: const Icon(
                    Icons.coffee,
                    color: AppColors.orange,
                  ),
                  title: Text('$minutes minutes'),
                  onTap: () {
                    Navigator.pop(context, minutes);
                  },
                ),
            ],
          ),
        );
      },
    );

    if (duration != null) {
      controller.takeBreak(duration);
    }
  }

  Future<void> editTime(
    BuildContext context,
    bool isStart,
  ) async {
    final selected = await showTimePicker(
      context: context,
      initialTime: isStart
          ? controller.startTime
          : controller.endTime,
    );

    if (selected == null) return;

    if (isStart) {
      controller.setStartTime(selected);
    } else {
      controller.setEndTime(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Driver Availability',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: AnimatedBuilder(
        animation: controller,
        builder: (context, child) {
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: controller.statusColor.withValues(
                    alpha: 0.09,
                  ),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  children: [
                    Icon(
                      controller.status == DriverStatus.available
                          ? Icons.check_circle
                          : Icons.pause_circle,
                      size: 48,
                      color: controller.statusColor,
                    ),

                    const SizedBox(height: 12),

                    Text(
                      controller.statusLabel,
                      style: TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w900,
                        color: controller.statusColor,
                      ),
                    ),

                    const SizedBox(height: 8),

                    const Text(
                      'Manage when you receive delivery requests.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 25),

              const Text(
                'AVAILABILITY OPTIONS',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                ),
              ),

              const SizedBox(height: 12),

              AvailabilityOption(
                icon: Icons.check_circle,
                color: AppColors.green,
                title: 'Available',
                subtitle: 'Receive new delivery requests',
                onTap: controller.setAvailable,
              ),

              AvailabilityOption(
                icon: Icons.today,
                color: AppColors.orange,
                title: 'Unavailable Today',
                subtitle: 'Automatically return tomorrow',
                onTap: controller.unavailableToday,
              ),

              AvailabilityOption(
                icon: Icons.calendar_month,
                color: Colors.blue,
                title: 'Unavailable Until',
                subtitle: 'Choose your return date and time',
                onTap: () => chooseUnavailableUntil(context),
              ),

              AvailabilityOption(
                icon: Icons.coffee,
                color: Colors.brown,
                title: 'Take a Break',
                subtitle: 'Choose 15, 30, 60 or 120 minutes',
                onTap: () => chooseBreak(context),
              ),

              AvailabilityOption(
                icon: Icons.warning_amber_rounded,
                color: Colors.red,
                title: 'Emergency Off',
                subtitle: 'Immediately stop new assignments',
                onTap: controller.emergencyOff,
              ),

              AvailabilityOption(
                icon: Icons.hourglass_top,
                color: Colors.blueGrey,
                title: 'Busy Mode',
                subtitle: 'Finish current work before going offline',
                onTap: controller.setBusy,
              ),

              const SizedBox(height: 25),

              const Text(
                'CUSTOM WORK SCHEDULE',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                ),
              ),

              const SizedBox(height: 15),

              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Working Days',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),

                    const SizedBox(height: 15),

                    Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: [
                        for (int i = 0; i < 7; i++)
                          ChoiceChip(
                            label: Text(
                              ['Mon', 'Tue', 'Wed', 'Thu',
                               'Fri', 'Sat', 'Sun'][i],
                            ),
                            selected: controller.workingDays[i],
                            onSelected: (_) {
                              controller.toggleDay(i);
                            },
                            selectedColor:
                                const Color(0xFFFFE4D1),
                          ),
                      ],
                    ),

                    const Divider(height: 35),

                    const Text(
                      'Working Hours',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),

                    const SizedBox(height: 15),

                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => editTime(
                              context,
                              true,
                            ),
                            child: Column(
                              children: [
                                const Text('START'),
                                const SizedBox(height: 5),
                                Text(
                                  controller.startTime.format(context),
                                ),
                              ],
                            ),
                          ),
                        ),

                        const SizedBox(width: 12),

                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => editTime(
                              context,
                              false,
                            ),
                            child: Column(
                              children: [
                                const Text('END'),
                                const SizedBox(height: 5),
                                Text(
                                  controller.endTime.format(context),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 15),

                    const Text(
                      'Schedule selections are currently stored in '
                      'this running app. Server synchronization '
                      'will be required before production use.',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.grey,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),
            ],
          );
        },
      ),
    );
  }
}

// =====================================================
// AVAILABILITY OPTION
// =====================================================

class AvailabilityOption extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const AvailabilityOption({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.all(12),
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.12),
          child: Icon(icon, color: color),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
          ),
        ),
        subtitle: Text(subtitle),
        trailing: const Icon(
          Icons.arrow_forward_ios,
          size: 15,
        ),
      ),
    );
  }
}