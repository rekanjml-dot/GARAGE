import 'package:flutter/material.dart';

void main() => runApp(const GarageApp());

enum AppLang { ku, ar }
enum UserRole { driver, owner }

class Cargo {
  final String from;
  final String to;
  final String kind;
  final String weight;
  final String vehicle;
  const Cargo(this.from, this.to, this.kind, this.weight, this.vehicle);
}

const demoCargo = <Cargo>[
  Cargo('سلێمانی', 'بەغدا', 'کاڵای بازرگانی', '١٠ تەن', 'بەرهەڵگری ١٠ تەن'),
  Cargo('هەولێر', 'دهۆک', 'کەرەستەی بیناسازی', '٦ تەن', 'بەرهەڵگری ٦ تەن'),
  Cargo('کەرکووک', 'سلێمانی', 'خواردەمەنی', '٢ تەن', 'پیکاپ'),
];

const vehicles = <String>[
  'پیکاپ',
  'تریلەی تەخت',
  'ترێلەی گەلابەتر',
  'تریلەی ساردکەرەوە',
  'تریلەی پەردەدار',
  'بەرهەڵگری ١٨ تەن',
  'بەرهەڵگری ١٠ تەن',
  'بەرهەڵگری ٦ تەن',
  'بەرهەڵگری ٢ تەن',
];

class GarageApp extends StatefulWidget {
  const GarageApp({super.key});
  @override
  State<GarageApp> createState() => _GarageAppState();
}

class _GarageAppState extends State<GarageApp> {
  AppLang lang = AppLang.ku;
  UserRole? role;

  String t(String ku, String ar) => lang == AppLang.ku ? ku : ar;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'GARAGE',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF173B57)),
        scaffoldBackgroundColor: const Color(0xFFF5F7FA),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF173B57),
          foregroundColor: Colors.white,
          centerTitle: false,
        ),
      ),
      home: role == null
          ? RolePage(
              lang: lang,
              onLang: (v) => setState(() => lang = v),
              onRole: (v) => setState(() => role = v),
            )
          : HomePage(
              lang: lang,
              role: role!,
              onLang: (v) => setState(() => lang = v),
              onBack: () => setState(() => role = null),
            ),
    );
  }
}

class RolePage extends StatelessWidget {
  final AppLang lang;
  final ValueChanged<AppLang> onLang;
  final ValueChanged<UserRole> onRole;
  const RolePage({super.key, required this.lang, required this.onLang, required this.onRole});

  String tr(String ku, String ar) => lang == AppLang.ku ? ku : ar;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: AlignmentDirectional.topEnd,
                child: SegmentedButton<AppLang>(
                  segments: const [
                    ButtonSegment(value: AppLang.ku, label: Text('کوردی')),
                    ButtonSegment(value: AppLang.ar, label: Text('العربية')),
                  ],
                  selected: {lang},
                  onSelectionChanged: (s) => onLang(s.first),
                ),
              ),
              const Spacer(),
              const Icon(Icons.local_shipping_rounded, size: 76, color: Color(0xFF173B57)),
              const SizedBox(height: 12),
              const Text('GARAGE', textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 34, fontWeight: FontWeight.w900, letterSpacing: 2)),
              Text(tr('بازاڕی گواستنەوە و بارهەڵگرتن', 'سوق النقل والشحن'),
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.black54)),
              const SizedBox(height: 42),
              Text(tr('بەکارهێنەرێک هەڵبژێرە', 'اختر نوع الحساب'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 18),
              _RoleCard(
                icon: Icons.drive_eta_rounded,
                title: tr('شۆفێرم', 'أنا سائق'),
                subtitle: tr('گەڕان بەدوای بار و داواکردنی گواستنەوە', 'ابحث عن حمولات واطلب النقل'),
                onTap: () => onRole(UserRole.driver),
              ),
              const SizedBox(height: 14),
              _RoleCard(
                icon: Icons.inventory_2_rounded,
                title: tr('خاوەن بارم', 'أنا صاحب حمولة'),
                subtitle: tr('دانانی بار و دۆزینەوەی ئۆتۆمبێلی گونجاو', 'أضف حمولة وابحث عن مركبة مناسبة'),
                onTap: () => onRole(UserRole.owner),
              ),
              const Spacer(),
              Text(tr('کوردستان و هەموو عێراق', 'كردستان وجميع أنحاء العراق'),
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.black45)),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoleCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _RoleCard({required this.icon, required this.title, required this.subtitle, required this.onTap});

  @override
  Widget build(BuildContext context) => Card(
    elevation: 0,
    color: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: const BorderSide(color: Color(0xFFE2E8EF))),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(children: [
          CircleAvatar(radius: 27, backgroundColor: const Color(0xFFEAF0F5),
              child: Icon(icon, color: const Color(0xFF173B57), size: 28)),
          const SizedBox(width: 16),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(subtitle, style: const TextStyle(color: Colors.black54)),
          ])),
          const Icon(Icons.arrow_forward_ios_rounded, size: 17),
        ]),
      ),
    ),
  );
}

class HomePage extends StatefulWidget {
  final AppLang lang;
  final UserRole role;
  final ValueChanged<AppLang> onLang;
  final VoidCallback onBack;
  const HomePage({super.key, required this.lang, required this.role, required this.onLang, required this.onBack});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String city = 'سلێمانی';
  String vehicle = vehicles.first;
  int tab = 0;

  String tr(String ku, String ar) => widget.lang == AppLang.ku ? ku : ar;

  @override
  Widget build(BuildContext context) {
    final isDriver = widget.role == UserRole.driver;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(onPressed: widget.onBack, icon: const Icon(Icons.arrow_back)),
        title: const Text('GARAGE', style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1.5)),
        actions: [
          PopupMenuButton<AppLang>(
            icon: const Icon(Icons.language),
            onSelected: widget.onLang,
            itemBuilder: (_) => const [
              PopupMenuItem(value: AppLang.ku, child: Text('کوردی')),
              PopupMenuItem(value: AppLang.ar, child: Text('العربية')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(isDriver ? tr('بەخێربێیت شۆفێر 👋', 'أهلاً بك أيها السائق 👋')
              : tr('بەخێربێیت خاوەن بار 👋', 'أهلاً بك صاحب الحمولة 👋'),
              style: const TextStyle(fontSize: 23, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text(tr('شوێنی دڵخوازت خۆت دیاری بکە', 'اختر موقعك المطلوب بنفسك'),
              style: const TextStyle(color: Colors.black54)),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            value: city,
            decoration: InputDecoration(
              labelText: tr('شار / شوێن', 'المدينة / الموقع'),
              prefixIcon: const Icon(Icons.location_on_outlined),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
              filled: true, fillColor: Colors.white,
            ),
            items: ['سلێمانی','هەولێر','دهۆک','کەرکووک','بەغدا','بەسرە','مووسڵ','هەڵەبجە','ئەنبار','شوێنێکی تر']
                .map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
            onChanged: (v) => setState(() => city = v ?? city),
          ),
          if (isDriver) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: vehicle,
              decoration: InputDecoration(
                labelText: tr('جۆری ئۆتۆمبێل', 'نوع المركبة'),
                prefixIcon: const Icon(Icons.local_shipping_outlined),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                filled: true, fillColor: Colors.white,
              ),
              items: vehicles.map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
              onChanged: (v) => setState(() => vehicle = v ?? vehicle),
            ),
          ],
          const SizedBox(height: 18),
          if (!isDriver)
            FilledButton.icon(
              onPressed: () => _showPostDialog(context),
              icon: const Icon(Icons.add_box_outlined),
              label: Text(tr('بارێکی نوێ زیاد بکە', 'أضف حمولة جديدة')),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            ),
          if (isDriver) ...[
            Row(children: [
              Expanded(child: Text(tr('بارە بەردەستەکان', 'الحمولات المتاحة'),
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
              Chip(label: Text(tr('نموونە', 'تجريبي'))),
            ]),
            const SizedBox(height: 8),
            ...demoCargo.map((c) => Card(
              color: Colors.white, elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Color(0xFFE3E9EF))),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    const Icon(Icons.route_rounded, color: Color(0xFF173B57)),
                    const SizedBox(width: 8),
                    Expanded(child: Text('${c.from}  ←  ${c.to}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold))),
                  ]),
                  const SizedBox(height: 10),
                  Text('${tr('جۆری بار', 'نوع الحمولة')}: ${c.kind}'),
                  Text('${tr('کێش', 'الوزن')}: ${c.weight}'),
                  Text('${tr('ئۆتۆمبێلی پێویست', 'المركبة المطلوبة')}: ${c.vehicle}'),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(tr('ئەمە تەنها نموونەیە؛ داواکاری ڕاستەقینە هێشتا چالاک نییە.', 'هذا مثال تجريبي؛ الطلبات الحقيقية غير مفعلة بعد.')))),
                    child: Text(tr('داوای هەڵگرتنی بار', 'اطلب نقل الحمولة')),
                  ),
                ]),
              ),
            )),
          ] else ...[
            const SizedBox(height: 22),
            _InfoPanel(
              icon: Icons.tips_and_updates_outlined,
              title: tr('ڕێنمایی', 'ملاحظة'),
              text: tr('جۆری ئۆتۆمبێلی گونجاو پێشنیار دەکرێت، بەڵام دەتوانیت جۆری تر هەڵبژێریت و زیاتر لە یەک جۆر دیاری بکەیت.', 'سيتم اقتراح أنواع المركبات المناسبة، ويمكنك اختيار أنواع أخرى وتحديد أكثر من نوع.'),
            ),
          ],
          const SizedBox(height: 18),
          _InfoPanel(
            icon: Icons.verified_user_outlined,
            title: tr('پاراستن و متمانە', 'الأمان والثقة'),
            text: tr('پەسەندکردنی بەڵگەنامەی شۆفێر پێش چالاکبوونی هەژمار لە قۆناغی داهاتوودا زیاد دەکرێت.', 'سيتم إضافة التحقق من مستندات السائق قبل تفعيل الحساب في المرحلة القادمة.'),
          ),
        ],
      ),
    );
  }

  void _showPostDialog(BuildContext context) {
    final from = TextEditingController(text: city);
    final to = TextEditingController();
    final weight = TextEditingController();
    final kind = TextEditingController();
    showDialog(context: context, builder: (_) => AlertDialog(
      title: Text(tr('زیادکردنی بار', 'إضافة حمولة')),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: from, decoration: InputDecoration(labelText: tr('شوێنی بارکردن', 'موقع التحميل'))),
        TextField(controller: to, decoration: InputDecoration(labelText: tr('شوێنی گەیاندن', 'موقع التسليم'))),
        TextField(controller: kind, decoration: InputDecoration(labelText: tr('جۆری بار', 'نوع الحمولة'))),
        TextField(controller: weight, decoration: InputDecoration(labelText: tr('کێشی بار', 'وزن الحمولة'))),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('داخستن', 'إغلاق'))),
        FilledButton(onPressed: () {
          Navigator.pop(context);
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('فۆڕمی نموونە پڕکرایەوە؛ پاش بەستنەوە بە داتابەیس تۆمار دەکرێت.', 'تم ملء نموذج تجريبي؛ سيتم الحفظ بعد ربط قاعدة البيانات.'))));
        }, child: Text(tr('پاشەکەوت', 'حفظ'))),
      ],
    ));
  }
}

class _InfoPanel extends StatelessWidget {
  final IconData icon;
  final String title;
  final String text;
  const _InfoPanel({required this.icon, required this.title, required this.text});
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(color: const Color(0xFFEAF0F5), borderRadius: BorderRadius.circular(15)),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: const Color(0xFF173B57)),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(text),
      ])),
    ]),
  );
}
