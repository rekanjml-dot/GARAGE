import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Web preview can run before Firebase web configuration is added.
  // Android initializes Firebase with google-services.json.
  if (!kIsWeb) {
    await Firebase.initializeApp();
  }
  runApp(const GarageApp());
}

class GarageApp extends StatelessWidget {
  const GarageApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'GARAGE',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF087F8C),
        ),
        fontFamily: 'Roboto',
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool arabic = false;
  int tab = 0;
  String search = '';

  final List<Map<String, String>> cargos = [
    {
      'from': 'سلێمانی',
      'to': 'بەغدا',
      'kind': 'کاڵای بازرگانی',
      'weight': '١٠ تەن',
      'vehicle': 'بارهەڵگری ١٠ تەن',
    },
    {
      'from': 'هەولێر',
      'to': 'دهۆک',
      'kind': 'کەلوپەلی بیناسازی',
      'weight': '٦ تەن',
      'vehicle': 'بارهەڵگری ٦ تەن',
    },
    {
      'from': 'کەرکووک',
      'to': 'سلێمانی',
      'kind': 'خۆراک',
      'weight': '٢ تەن',
      'vehicle': 'پیکاپ',
    },
  ];

  String get t => arabic ? 'العربية' : 'کوردی';

  String word(String ku, String ar) => arabic ? ar : ku;

  @override
  Widget build(BuildContext context) {
    final filtered = cargos.where((cargo) {
      final text = '${cargo['from']} ${cargo['to']} ${cargo['kind']}';
      return text.contains(search);
    }).toList();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFFF4F7F8),
        body: SafeArea(
          child: tab == 0
              ? homePage(filtered)
              : otherPage(),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (value) {
            setState(() => tab = value);
          },
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.home_outlined),
              selectedIcon: const Icon(Icons.home),
              label: word('سەرەکی', 'الرئيسية'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.map_outlined),
              label: word('نەخشە', 'الخريطة'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.chat_bubble_outline),
              label: word('چات', 'المحادثات'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.person_outline),
              label: word('هەژمار', 'الحساب'),
            ),
          ],
        ),
      ),
    );
  }

  Widget homePage(List<Map<String, String>> filtered) {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: const BoxDecoration(
              color: Color(0xFF073B46),
              borderRadius: BorderRadius.vertical(
                bottom: Radius.circular(28),
              ),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.local_shipping,
                      color: Colors.white,
                      size: 35,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'GARAGE',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 25,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        setState(() => arabic = !arabic);
                      },
                      child: Text(
                        arabic ? 'کوردی' : 'العربية',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    word(
                      'بەخێربێیت بۆ گەراج',
                      'مرحباً بك في GARAGE',
                    ),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 23,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 7),
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    word(
                      'بار و بارهەڵگر بە ئاسانی بدۆزەرەوە',
                      'اعثر على البضائع والشاحنات بسهولة',
                    ),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                TextField(
                  onChanged: (value) {
                    setState(() => search = value);
                  },
                  decoration: InputDecoration(
                    hintText: word(
                      'گەڕان بەدوای بار یان شوێن...',
                      'ابحث عن البضائع أو الموقع...',
                    ),
                    prefixIcon: const Icon(Icons.search),
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(15),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  word('دەستپێبکە', 'ابدأ الآن'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 13),
                Row(
                  children: [
                    Expanded(
                      child: actionCard(
                        Icons.inventory_2,
                        word('بار زیاد بکە', 'أضف شحنة'),
                        const Color(0xFF087F8C),
                        () => showMessage(
                          word(
                            'بەشی زیادکردنی بار بە زوویی ئامادە دەبێت',
                            'قسم إضافة الشحنات قيد التطوير',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: actionCard(
                        Icons.local_shipping,
                        word('بار بدۆزەوە', 'ابحث عن شحنة'),
                        const Color(0xFFE18A35),
                        () {
                          setState(() => tab = 0);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                Text(
                  word('بارە نوێیەکان', 'الشحنات الجديدة'),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  word(
                    'بارە بەردەستەکان بۆ گواستنەوە',
                    'الشحنات المتاحة للنقل',
                  ),
                  style: TextStyle(color: Colors.grey[600]),
                ),
              ],
            ),
          ),
        ),
        if (filtered.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(25),
              child: Center(
                child: Text(word('هیچ بارێک نەدۆزرایەوە', 'لا توجد شحنات')),
              ),
            ),
          ),
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => cargoCard(filtered[index]),
            childCount: filtered.length,
          ),
        ),
        const SliverToBoxAdapter(
          child: SizedBox(height: 20),
        ),
      ],
    );
  }

  Widget actionCard(
    IconData icon,
    String title,
    Color color,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 10),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          children: [
            Icon(icon, color: Colors.white, size: 34),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget cargoCard(Map<String, String> cargo) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE5ECEE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.inventory_2, color: Color(0xFF087F8C)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  cargo['kind']!,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const Icon(Icons.circle, color: Colors.green, size: 9),
              const SizedBox(width: 5),
              Text(
                word('بەردەست', 'متاح'),
                style: const TextStyle(color: Colors.green),
              ),
            ],
          ),
          const Divider(height: 25),
          Row(
            children: [
              const Icon(Icons.trip_origin, color: Colors.green),
              const SizedBox(width: 9),
              Expanded(child: Text(cargo['from']!)),
              const Icon(Icons.location_on, color: Colors.red),
              const SizedBox(width: 5),
              Expanded(child: Text(cargo['to']!)),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(Icons.scale_outlined, color: Colors.grey),
              const SizedBox(width: 7),
              Text(cargo['weight']!),
              const Spacer(),
              const Icon(Icons.local_shipping_outlined, color: Colors.grey),
              const SizedBox(width: 7),
              Flexible(child: Text(cargo['vehicle']!)),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: () {
                showMessage(
                  word(
                    'پەیوەندی و داواکاری بار لە وەشانی داهاتوودا زیاد دەکرێت',
                    'سيتم إضافة التواصل وطلب الشحنة لاحقاً',
                  ),
                );
              },
              child: Text(word('وردەکاری بار', 'تفاصيل الشحنة')),
            ),
          ),
        ],
      ),
    );
  }

  Widget otherPage() {
    final titles = [
      word('نەخشەی بار و بارهەڵگر', 'خريطة الشحنات والشاحنات'),
      word('پەیامەکان', 'المحادثات'),
      word('هەژماری بەکارهێنەر', 'حساب المستخدم'),
    ];

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(25),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              tab == 1
                  ? Icons.map_outlined
                  : tab == 2
                      ? Icons.chat_bubble_outline
                      : Icons.person_outline,
              size: 65,
              color: const Color(0xFF087F8C),
            ),
            const SizedBox(height: 18),
            Text(
              titles[tab - 1],
              style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              word(
                'ئەم بەشە لە قۆناغی داهاتوودا چالاک دەکرێت',
                'سيتم تفعيل هذا القسم في المرحلة القادمة',
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  void showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}
