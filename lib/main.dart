import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:onesignal_flutter/onesignal_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'package:record/record.dart';
import 'package:audioplayers/audioplayers.dart';



// Mapbox configuration. Pass secrets at build time with --dart-define.
// Example: --dart-define=MAPBOX_ACCESS_TOKEN=YOUR_TOKEN
const String MAPBOX_ACCESS_TOKEN = String.fromEnvironment('MAPBOX_ACCESS_TOKEN');
const String MAPBOX_STYLE_URL = String.fromEnvironment(
  'MAPBOX_STYLE_URL',
  defaultValue: 'mapbox://styles/mapbox/navigation-night-v1',
);

String _garageMapTilesUrl() {
  if (MAPBOX_ACCESS_TOKEN.isEmpty || MAPBOX_STYLE_URL.trim().isEmpty) {
    return 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  }
  final match = RegExp(r'^mapbox://styles/([^/]+)/([^/]+)$').firstMatch(MAPBOX_STYLE_URL.trim());
  if (match == null) return 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  final owner = match.group(1)!;
  final styleId = match.group(2)!;
  return 'https://api.mapbox.com/styles/v1/$owner/$styleId/tiles/256/{z}/{x}/{y}@2x?access_token=$MAPBOX_ACCESS_TOKEN';
}

TileLayer garageMapTileLayer() => TileLayer(
  urlTemplate: _garageMapTilesUrl(),
  userAgentPackageName: 'com.garage.app',
  maxZoom: 19,
  tileProvider: NetworkTileProvider(),
);

Future<Map<String, dynamic>> _garageGetDrivingRoute(LatLng start, LatLng end) async {
  Future<Map<String, dynamic>> requestRoute({required bool mapbox}) async {
    final coordinates = '${start.longitude},${start.latitude};${end.longitude},${end.latitude}';
    final uri = mapbox
        ? Uri.https('api.mapbox.com', '/directions/v5/mapbox/driving/$coordinates', {
            'alternatives': 'false',
            'geometries': 'geojson',
            'overview': 'full',
            'steps': 'true',
            'access_token': MAPBOX_ACCESS_TOKEN,
          })
        : Uri.https('router.project-osrm.org', '/route/v1/driving/$coordinates', {
            'overview': 'full',
            'geometries': 'geojson',
            'steps': 'true',
          });
    final response = await http.get(uri).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}: ${response.body}');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid directions response');
    }
    final routes = decoded['routes'];
    if (decoded['code'] != 'Ok' || routes is! List || routes.isEmpty) {
      throw Exception((decoded['message'] ?? 'No driving route found').toString());
    }
    final route = Map<String, dynamic>.from(routes.first as Map);
    final geometry = route['geometry'];
    if (geometry is! Map || geometry['coordinates'] is! List ||
        (geometry['coordinates'] as List).length < 2) {
      throw const FormatException('Directions response has no usable route geometry');
    }
    route['legs'] = route['legs'] is List ? route['legs'] : const [];
    return route;
  }

  if (MAPBOX_ACCESS_TOKEN.isNotEmpty) {
    try {
      return await requestRoute(mapbox: true);
    } catch (_) {
      // Keep navigation available if the Mapbox token, quota, or endpoint is unavailable.
      return requestRoute(mapbox: false);
    }
  }
  return requestRoute(mapbox: false);
}
ImageProvider? garageProfileImage(String value) {
  if (value.startsWith('data:image/')) {
    try { return MemoryImage(base64Decode(value.substring(value.indexOf(',') + 1))); } catch (_) { return null; }
  }
  if (value.startsWith('https://') || value.startsWith('http://')) return NetworkImage(value);
  return null;
}

const String garageImageKitEndpoint = 'https://ik.imagekit.io/5rb5k1gw5';
const String garageImageWorkerUrl = 'https://garage-image-upload.rekanjml.workers.dev';

Future<String> uploadGarageImage(XFile file, {required String folder}) async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) throw Exception('تکایە سەرەتا بچۆ ژوورەوە.');
  final idToken = await user.getIdToken(true);
  final request = http.MultipartRequest('POST', Uri.parse(garageImageWorkerUrl));
  request.headers['Authorization'] = 'Bearer $idToken';
  request.fields.addAll({'fileName': file.name, 'folder': '/garage/' + folder});
  request.files.add(http.MultipartFile.fromBytes('file', await file.readAsBytes(), filename: file.name));
  final streamed = await request.send().timeout(const Duration(minutes: 2));
  final body = await streamed.stream.bytesToString();
  if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
    throw Exception('بارکردنی وێنە سەرکەوتوو نەبوو (' + streamed.statusCode.toString() + '): ' + body);
  }
  final result = jsonDecode(body) as Map<String, dynamic>;
  final url = (result['url'] ?? '').toString();
  if (url.isEmpty) throw Exception('بەستەری وێنە لە ImageKit وەرنەگیرا.');
  return url;
}

bool firebaseReady = false;

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
}

Future<void> registerPushNotifications(User user) async {
  if (!kIsWeb) {
    await OneSignal.login(user.uid);
    await OneSignal.Notifications.requestPermission(true);
  }
  final messaging = FirebaseMessaging.instance;
  final settings = await messaging.requestPermission(alert: true, badge: true, sound: true);
  if (settings.authorizationStatus == AuthorizationStatus.denied) return;
  final token = await messaging.getToken();
  if (token != null && token.isNotEmpty) {
    await FirebaseFirestore.instance.collection('users').doc(user.uid).set({
      'fcmTokens': FieldValue.arrayUnion([token]),
    }, SetOptions(merge: true));
  }
  messaging.onTokenRefresh.listen((newToken) async {
    await FirebaseFirestore.instance.collection('users').doc(user.uid).set({
      'fcmTokens': FieldValue.arrayUnion([newToken]),
    }, SetOptions(merge: true));
  });
}

String? firebaseError;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    if (kIsWeb) {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: 'AIzaSyAv4RWh7bvWYfWwW-3QDwDlwg7Cmwh4-Rc',
          authDomain: 'garage-c1f24.firebaseapp.com',
          projectId: 'garage-c1f24',
          storageBucket: 'garage-c1f24.firebasestorage.app',
          messagingSenderId: '178053702305',
          appId: '1:178053702305:web:e291ad5a875344332f46e0',
        ),
      );
    } else {
      await Firebase.initializeApp();
    }
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    firebaseReady = true;
  } catch (error) {
    firebaseError = error.toString();
  }
  runApp(const GarageApp());
  // OneSignal is optional for app startup. Initialize it after the first frame
  // so a push SDK startup failure cannot prevent GARAGE from opening.
  if (!kIsWeb) {
    unawaited(_initializeGaragePush());
  }
}

Future<void> _initializeGaragePush() async {
  try {
    await OneSignal.initialize('9dee0484-7ab9-4fbe-b0b4-e2bcc1b5f3b3');
  } catch (error, stackTrace) {
    debugPrint('GARAGE OneSignal initialization failed: $error');
    debugPrintStack(stackTrace: stackTrace);
  }
}

class GarageApp extends StatelessWidget {
  const GarageApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'GARAGE',
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF087F8C),
            primary: const Color(0xFFFF8500),
            secondary: const Color(0xFFFFA52F),
            surface: const Color(0xFF101F31),
          ),
          scaffoldBackgroundColor: const Color(0xFF071522),
          fontFamily: 'Roboto',
          textTheme: ThemeData.dark().textTheme.apply(
            bodyColor: Colors.white,
            displayColor: Colors.white,
          ),
          iconTheme: const IconThemeData(color: Colors.white70),
          dropdownMenuTheme: const DropdownMenuThemeData(
            textStyle: TextStyle(color: Colors.white),
          ),
          appBarTheme: const AppBarTheme(
            backgroundColor: Color(0xFF092D38),
            foregroundColor: Colors.white,
            elevation: 0,
            centerTitle: false,
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            labelStyle: const TextStyle(color: Colors.white70),
            floatingLabelStyle: const TextStyle(color: Color(0xFFFFA52F)),
            hintStyle: const TextStyle(color: Colors.white54),
            prefixIconColor: Colors.white70,
            suffixIconColor: Colors.white70,
            fillColor: const Color(0xFF17283B),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF314257))),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF314257))),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFFF8500), width: 1.7)),
          ),
          cardTheme: CardThemeData(
            color: const Color(0xFF111F31),
            elevation: 1,
            shadowColor: Color(0x55000000),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(18))),
            margin: EdgeInsets.zero,
          ),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFFF8500),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
        ),
        home: firebaseReady
            ? const AuthGate()
            : FirebaseSetupScreen(message: firebaseError ?? 'Firebase unavailable'),
      );
}

class FirebaseSetupScreen extends StatelessWidget {
  const FirebaseSetupScreen({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off, size: 58, color: Color(0xFF087F8C)),
                const SizedBox(height: 16),
                const Text('GARAGE', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                const Text('پەیوەندی بە Firebase سەرکەوتوو نەبوو', textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
                const SizedBox(height: 18),
                const Text('تکایە ڕێکخستنی Firebase و google-services.json بپشکنە.', textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      );
}

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) => StreamBuilder<User?>(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          final user = snapshot.data;
          if (user == null) {
            return const EmailLoginScreen();
          }
          return ProfileGate(user: user);
        },
      );
}

class PhoneLoginScreen extends StatefulWidget {
  const PhoneLoginScreen({super.key});

  @override
  State<PhoneLoginScreen> createState() => _PhoneLoginScreenState();
}

class _PhoneLoginScreenState extends State<PhoneLoginScreen> {
  final phone = TextEditingController(text: '+964');
  final code = TextEditingController();
  String? verificationId;
  bool sending = false;
  bool verifying = false;
  String? error;

  Future<void> sendCode() async {
    setState(() { sending = true; error = null; });
    try {
      await FirebaseAuth.instance.verifyPhoneNumber(
        phoneNumber: phone.text.trim(),
        timeout: const Duration(seconds: 60),
        verificationCompleted: (credential) async {
          await FirebaseAuth.instance.signInWithCredential(credential);
        },
        verificationFailed: (exception) {
          if (mounted) setState(() => error = exception.message ?? exception.code);
        },
        codeSent: (id, token) {
          if (mounted) setState(() { verificationId = id; sending = false; });
        },
        codeAutoRetrievalTimeout: (id) {
          verificationId = id;
        },
      );
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> confirmCode() async {
    final id = verificationId;
    if (id == null) return;
    setState(() { verifying = true; error = null; });
    try {
      final credential = PhoneAuthProvider.credential(
        verificationId: id,
        smsCode: code.text.trim(),
      );
      await FirebaseAuth.instance.signInWithCredential(credential);
    } on FirebaseAuthException catch (e) {
      setState(() => error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => verifying = false);
    }
  }

  @override
  void dispose() { phone.dispose(); code.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.local_shipping, size: 64, color: Color(0xFF087F8C)),
                  const SizedBox(height: 8),
                  const Text('GARAGE', textAlign: TextAlign.center, style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold, letterSpacing: 2)),
                  const SizedBox(height: 8),
                  const Text('بازاڕی بار و بارهەڵگر لە کوردستان و عێراق', textAlign: TextAlign.center),
                  const SizedBox(height: 28),
                  TextField(
                    controller: phone,
                    keyboardType: TextInputType.phone,
                    decoration: const InputDecoration(labelText: 'ژمارەی مۆبایل', hintText: '+9647XXXXXXXXX', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  if (verificationId != null)
                    TextField(
                      controller: code,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'کۆدی SMS', border: OutlineInputBorder()),
                    ),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(error!, style: const TextStyle(color: Colors.red)),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: sending || verifying ? null : verificationId == null ? sendCode : confirmCode,
                    child: sending || verifying
                        ? const CircularProgressIndicator()
                        : Text(verificationId == null ? 'ناردنی کۆدی پشتڕاستکردنەوە' : 'پشتڕاستکردنەوە و چوونەژوورەوە'),
                  ),
                  if (verificationId != null)
                    TextButton(onPressed: sending ? null : sendCode, child: const Text('دووبارە کۆد بنێرە')),
                  const SizedBox(height: 10),
                  const Text('ژمارەکە بە شێوەی نێودەوڵەتی بنووسە، بۆ نموونە +964...', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
                ],
              ),
            ),
          ),
        ),
      );
}

class EmailLoginScreen extends StatefulWidget {
  const EmailLoginScreen({super.key});

  @override
  State<EmailLoginScreen> createState() => _EmailLoginScreenState();
}

class _EmailLoginScreenState extends State<EmailLoginScreen> {
  final phone = TextEditingController();
  final fullName = TextEditingController();
  final password = TextEditingController();
  final confirmPassword = TextEditingController();
  String? selectedGovernorate;
  String? selectedCity;
  String selectedRole = 'owner';
  bool creating = false;
  bool busy = false;
  String? error;

  List<String> get governorates =>
      iraqPlaces.map((p) => p.governorate).toSet().toList();

  List<String> get cities => iraqPlaces
      .where((p) => p.governorate == selectedGovernorate)
      .map((p) => p.city)
      .toList();

  String get accountEmail {
    final normalized = phone.text.trim().replaceAll(RegExp(r'[^0-9+]'), '');
    final encoded = base64Url.encode(utf8.encode(normalized)).replaceAll('=', '');
    return 'p$encoded@garage-c1f24.firebaseapp.com';
  }

  Future<void> submit() async {
    final phoneValue = phone.text.trim().replaceAll(' ', '');
    if (phoneValue.length < 8) {
      setState(() => error = 'ژمارەی مۆبایل بە دروستی بنووسە.');
      return;
    }
    if (password.text.length < 6) {
      setState(() => error = 'وشەی نهێنی لانیکەم ٦ پیت بێت.');
      return;
    }
    if (creating) {
      if (fullName.text.trim().length < 3) {
        setState(() => error = 'ناوی تەواوی خۆت بنووسە.');
        return;
      }
      if (selectedGovernorate == null || selectedCity == null) {
        setState(() => error = 'پارێزگا و شارەکەت هەڵبژێرە.');
        return;
      }
      if (password.text != confirmPassword.text) {
        setState(() => error = 'وشەی نهێنی و دووبارەنووسینەوەکە یەکسان نین.');
        return;
      }
    }
    setState(() { busy = true; error = null; });
    try {
      if (creating) {
        final credential = await FirebaseAuth.instance.createUserWithEmailAndPassword(
          email: accountEmail,
          password: password.text,
        );
        if (credential.user != null) {
          final role = selectedRole == 'driver' ? 'driver' : 'owner';
          await FirebaseFirestore.instance.collection('users').doc(credential.user!.uid).set({
            'name': fullName.text.trim(),
            'phone': phoneValue,
            'governorate': selectedGovernorate,
            'city': selectedCity,
            'role': role,
            'accountType': selectedRole,
            'phoneReviewStatus': 'unverified',
            'createdAt': FieldValue.serverTimestamp(),
            'roleSelectedAt': FieldValue.serverTimestamp(),
          });
        }
      } else {
        try {
          await FirebaseAuth.instance.signInWithEmailAndPassword(
            email: accountEmail,
            password: password.text,
          );
        } on FirebaseAuthException catch (loginError) {
          // Keep older GARAGE accounts created with the previous username-based login working.
          final legacyName = phone.text.trim().toLowerCase().replaceAll(RegExp(r'\\s+'), '');
          final legacyEncoded = base64Url.encode(utf8.encode(legacyName)).replaceAll('=', '');
          final legacyEmail = 'u$legacyEncoded@garage-c1f24.firebaseapp.com';
          if (loginError.code == 'user-not-found' || loginError.code == 'invalid-credential') {
            await FirebaseAuth.instance.signInWithEmailAndPassword(
              email: legacyEmail,
              password: password.text,
            );
          } else {
            rethrow;
          }
        }
      }
    } on FirebaseAuthException catch (e) {
      setState(() => error = e.code == 'email-already-in-use'
          ? 'ئەم ژمارەیە پێشتر هەژماری بۆ دروست کراوە.'
          : e.code == 'user-not-found' || e.code == 'invalid-credential'
              ? 'ژمارە یان وشەی نهێنی هەڵەیە.'
              : e.code == 'weak-password'
                  ? 'وشەی نهێنی لاوازە؛ لانیکەم ٦ پیت بنووسە.'
                  : e.message ?? e.code);
    } on FirebaseException catch (e) {
      setState(() => error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    phone.dispose();
    fullName.dispose();
    password.dispose();
    confirmPassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [Color(0xFF062832), Color(0xFF0B5962), Color(0xFF087F8C)],
            ),
          ),
        ),
        SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 470),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 12),
                    const Icon(Icons.local_shipping_rounded, color: Color(0xFFFFC15A), size: 66),
                    const SizedBox(height: 8),
                    const Text('GARAGE', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 38, fontWeight: FontWeight.w900, letterSpacing: 4)),
                    const SizedBox(height: 8),
                    const Text('بارەکەت، گەشتەکەت، پەیوەندییەکەت', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 15)),
                    const SizedBox(height: 30),
                    Container(
                      padding: const EdgeInsets.all(22),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(26),
                        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 30, offset: Offset(0, 14))],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(creating ? 'دروستکردنی هەژماری نوێ' : 'بچۆ ژوورەوە', textAlign: TextAlign.right, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: Color(0xFF102F38))),
                          const SizedBox(height: 7),
                          Text(creating ? 'زانیارییەکانت پڕ بکەرەوە بۆ دروستکردنی هەژمار.' : 'بە ژمارەی مۆبایل و وشەی نهێنیت بچۆ ژوورەوە.', textAlign: TextAlign.right, style: const TextStyle(color: Color(0xFF708187), height: 1.5)),
                          const SizedBox(height: 18),
                          if (creating) ...[
                            TextField(
                              controller: fullName,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(labelText: 'ناوی یەکەم و دووەم', prefixIcon: Icon(Icons.person_outline_rounded)),
                            ),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<String>(
                              value: selectedGovernorate,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'پارێزگا', prefixIcon: Icon(Icons.location_city)),
                              items: governorates.map((g) => DropdownMenuItem(value: g, child: Text(g))).toList(),
                              onChanged: (value) => setState(() {
                                selectedGovernorate = value;
                                selectedCity = null;
                              }),
                            ),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<String>(
                              value: selectedCity,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'شار / قەزا', prefixIcon: Icon(Icons.place_outlined)),
                              items: cities.map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                              onChanged: selectedGovernorate == null ? null : (value) => setState(() => selectedCity = value),
                            ),
                            const SizedBox(height: 12),
                            DropdownButtonFormField<String>(
                              value: selectedRole,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'پیشە / جۆری هەژمار', prefixIcon: Icon(Icons.work_outline)),
                              items: const [
                                DropdownMenuItem(value: 'owner', child: Text('خاوەنی بار')),
                                DropdownMenuItem(value: 'heavy_equipment_owner', child: Text('خاوەنی ئامێری بیناسازی')),
                                DropdownMenuItem(value: 'driver', child: Text('خاوەنی بارهەڵگر')),
                              ],
                              onChanged: (value) => setState(() => selectedRole = value ?? 'owner'),
                            ),
                            const SizedBox(height: 12),
                          ],
                          TextField(
                            controller: phone,
                            keyboardType: TextInputType.phone,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(labelText: 'ژمارەی مۆبایل', hintText: '+9647XXXXXXXXX', prefixIcon: Icon(Icons.phone_outlined)),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: password,
                            obscureText: true,
                            textInputAction: creating ? TextInputAction.next : TextInputAction.done,
                            onSubmitted: (_) => creating ? null : (busy ? null : submit()),
                            decoration: const InputDecoration(labelText: 'وشەی نهێنی', hintText: 'لانیکەم ٦ پیت', prefixIcon: Icon(Icons.lock_outline_rounded)),
                          ),
                          if (creating) ...[
                            const SizedBox(height: 12),
                            TextField(
                              controller: confirmPassword,
                              obscureText: true,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => busy ? null : submit(),
                              decoration: const InputDecoration(labelText: 'دووبارە وشەی نهێنی بنووسە', prefixIcon: Icon(Icons.lock_reset_rounded)),
                            ),
                          ],
                          if (error != null) ...[
                            const SizedBox(height: 13),
                            Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(color: const Color(0xFFFFEEEE), borderRadius: BorderRadius.circular(12)),
                              child: Text(error!, style: const TextStyle(color: Color(0xFFB3261E)), textAlign: TextAlign.right),
                            ),
                          ],
                          const SizedBox(height: 18),
                          FilledButton(
                            onPressed: busy ? null : submit,
                            child: busy
                                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                : Text(creating ? 'دروستکردنی هەژمار' : 'چوونەژوورەوە'),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: busy ? null : () => setState(() {
                              creating = !creating;
                              error = null;
                              selectedGovernorate = null;
                              selectedCity = null;
                            }),
                            child: Text(creating ? 'پێشتر هەژمارت هەیە؟ بچۆ ژوورەوە' : 'هەژمارت نییە؟ هەژمار دروست بکە'),
                          ),
                          if (creating)
                            const Text('تێبینی: ژمارەی مۆبایل بە SMS پشتڕاست ناکرێتەوە؛ تکایە ژمارەی دروست بنووسە.', textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF7B858A), fontSize: 12, height: 1.4)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 22),
                    const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.verified_user_outlined, color: Colors.white60, size: 16),
                        SizedBox(width: 7),
                        Text('بازاڕی گواستنەوە لە کوردستان و عێراق', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class ProfileGate extends StatefulWidget {
  const ProfileGate({super.key, required this.user});
  final User user;

  @override
  State<ProfileGate> createState() => _ProfileGateState();
}

class _ProfileGateState extends State<ProfileGate> {
  @override
  void initState() {
    super.initState();
    registerPushNotifications(widget.user).catchError((error) {
      debugPrint('GARAGE push registration failed: $error');
    });
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance.collection('users').doc(widget.user.uid).snapshots(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          final profile = snapshot.data?.data() ?? {};
          if (!snapshot.hasData || !snapshot.data!.exists || (profile['role'] != 'owner' && profile['role'] != 'driver')) {
            return CreateProfileScreen(user: widget.user);
          }
          return MarketScreen(user: widget.user);
        },
      );
}

class CreateProfileScreen extends StatefulWidget {
  const CreateProfileScreen({super.key, required this.user});
  final User user;

  @override
  State<CreateProfileScreen> createState() => _CreateProfileScreenState();
}

class _CreateProfileScreenState extends State<CreateProfileScreen> {
  String? selectedRole;
  bool saving = false;
  String? error;

  Future<void> chooseRole(String role) async {
    setState(() { selectedRole = role; saving = true; error = null; });
    try {
      await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).set({
        'role': role,
        'roleSelectedAt': FieldValue.serverTimestamp(),
        if (widget.user.phoneNumber != null) 'phone': widget.user.phoneNumber,
      }, SetOptions(merge: true));
    } on FirebaseException catch (e) {
      setState(() => error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071522),
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 20),
                  decoration: BoxDecoration(
                    color: const Color(0xFF061321),
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: const Column(children: [
                    Icon(Icons.local_shipping_rounded, color: Color(0xFF45D1D0), size: 54),
                    SizedBox(height: 8),
                    Text('GARAGE', style: TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: 3)),
                    SizedBox(height: 5),
                    Text('بازاڕی بار و بارهەڵگر', style: TextStyle(color: Colors.white70, fontSize: 16)),
                  ]),
                ),
                const SizedBox(height: 24),
                Container(
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: const Color(0xFF111F31),
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 22, offset: Offset(0, 8))],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('بەخێربێیت', textAlign: TextAlign.right, style: TextStyle(fontSize: 27, fontWeight: FontWeight.bold, color: Color(0xFF102F38))),
                      const SizedBox(height: 8),
                      const Text('تکایە دیاری بکە لە GARAGE بە چ ڕۆڵێک بەکاردەهێنیت؟', textAlign: TextAlign.right, style: TextStyle(color: Colors.white70, height: 1.6)),
                      const SizedBox(height: 22),
                      _roleChoice(
                        role: 'owner',
                        title: 'خاوەنی بارم',
                        subtitle: 'بارەکانم تۆمار دەکەم و بۆ شۆفێر دەگەڕێم',
                        icon: Icons.inventory_2_rounded,
                      ),
                      const SizedBox(height: 14),
                      _roleChoice(
                        role: 'driver',
                        title: 'شۆفێرم',
                        subtitle: 'بار دەدۆزمەوە و گواستنەوە ئەنجام دەدەم',
                        icon: Icons.local_shipping_rounded,
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 12),
                        Text(error!, textAlign: TextAlign.right, style: const TextStyle(color: Colors.red)),
                      ],
                      if (saving) const Padding(
                        padding: EdgeInsets.only(top: 16),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: saving ? null : () => FirebaseAuth.instance.signOut(),
                        icon: const Icon(Icons.logout),
                        label: const Text('چوونەدەرەوە'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _roleChoice({required String role, required String title, required String subtitle, required IconData icon}) {
    final active = selectedRole == role;
    return InkWell(
      onTap: saving ? null : () => chooseRole(role),
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF24354A) : const Color(0xFF17283B),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: active ? const Color(0xFFFF8500) : const Color(0xFF314257), width: active ? 2 : 1),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 27,
              backgroundColor: const Color(0xFFFF8500),
              child: Icon(icon, color: Colors.white, size: 27),
            ),
            const SizedBox(width: 14),
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: Color(0xFF12343B))),
                const SizedBox(height: 4),
                Text(subtitle, textAlign: TextAlign.right, style: const TextStyle(fontSize: 13, color: Colors.white70)),
              ],
            )),
            const SizedBox(width: 10),
            Icon(active ? Icons.check_circle : Icons.arrow_forward_ios, color: const Color(0xFFFF8500)),
          ],
        ),
      ),
    );
  }
}

class _LoaderIconPainter extends CustomPainter {
  const _LoaderIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0xFFFF900A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Loader wheels and chassis
    canvas.drawLine(Offset(3, 19), Offset(19, 19), p);
    canvas.drawCircle(Offset(7, 20), 2.5, p);
    canvas.drawCircle(Offset(16, 20), 2.5, p);
    // Cabin and engine body
    final body = ui.Path()
      ..moveTo(5, 17)
      ..lineTo(5, 11)
      ..lineTo(9, 8)
      ..lineTo(14, 8)
      ..lineTo(16, 13)
      ..lineTo(20, 13)
      ..lineTo(20, 18);
    canvas.drawPath(body, p);
    canvas.drawLine(Offset(10, 9), Offset(10, 14), p);
    canvas.drawLine(Offset(10, 14), Offset(15, 14), p);
    // Raised loader arms and front bucket
    canvas.drawLine(Offset(17, 12), Offset(21, 5), p);
    canvas.drawLine(Offset(21, 5), Offset(24, 8), p);
    final bucket = ui.Path()
      ..moveTo(23, 7)
      ..lineTo(26, 8)
      ..lineTo(24, 12)
      ..lineTo(21, 11);
    canvas.drawPath(bucket, p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class HeavyEquipmentScreen extends StatefulWidget {
  const HeavyEquipmentScreen({super.key, required this.arabic, required this.currentUser});
  final bool arabic;
  final User currentUser;

  @override
  State<HeavyEquipmentScreen> createState() => _HeavyEquipmentScreenState();
}

class _HeavyEquipmentScreenState extends State<HeavyEquipmentScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchText = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _deleteHeavyEquipmentPost(BuildContext context, QueryDocumentSnapshot<Map<String, dynamic>> post) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(widget.arabic ? 'حذف المنشور' : 'سڕینەوەی پۆستی ئامێر'),
        content: Text(widget.arabic
            ? 'هل أنت متأكد من حذف منشور هذه المعدة؟ لا يمكن التراجع عن هذا الإجراء.'
            : 'دڵنیایت دەتەوێت پۆستی ئەم ئامێرە بسڕیتەوە؟ ئەم کردارە ناگەڕێتەوە.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(widget.arabic ? 'إلغاء' : 'پاشگەزبوونەوە'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(widget.arabic ? 'حذف' : 'بیسڕەوە'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await post.reference.delete();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(widget.arabic ? 'تم حذف المنشور.' : 'پۆستی ئامێرەکە سڕایەوە.'),
        ));
      }
    } on FirebaseException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text((widget.arabic ? 'تعذر حذف المنشور: ' : 'نەتوانرا پۆستەکە بسڕدرێتەوە: ') + (e.message ?? e.code)),
        ));
      }
    }
  }

  Future<void> _openChat(BuildContext context, String ownerId, String ownerName, String postId, String equipment) async {
    if (ownerId.isEmpty || ownerId == widget.currentUser.uid) return;
    final ids = [widget.currentUser.uid, ownerId]..sort();
    final chatId = ids.join('_');
    await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
      'participants': ids,
      'type': 'direct',
      'heavyEquipmentId': postId,
      'equipmentTitle': equipment,
      'cargoTitle': equipment,
      'ownerId': ownerId,
      'ownerName': ownerName,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    if (!context.mounted) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
      user: widget.currentUser,
      chatId: chatId,
      title: widget.arabic ? 'محادثة مع $ownerName' : 'چات لەگەڵ $ownerName',
    )));
  }

  Future<void> _openDetails(BuildContext context, QueryDocumentSnapshot<Map<String, dynamic>> post) async {
    final data = post.data();
    final equipment = (data['equipment'] ?? (widget.arabic ? 'معدات ثقيلة' : 'ئامێری قورس')).toString();
    final location = (data['location'] ?? '').toString();
    final notes = (data['notes'] ?? '').toString().trim();
    final photoUrl = (data['photoUrl'] ?? '').toString().trim();
    final owner = (data['ownerName'] ?? (widget.arabic ? 'مالك المعدة' : 'خاوەنی ئامێر')).toString();
    final ownerId = (data['ownerId'] ?? '').toString();
    final ownerPhotoUrl = (data['ownerPhotoUrl'] ?? '').toString();
    final phone = (data['phone'] ?? '').toString().trim();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF102238),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(sheetContext).viewInsets.bottom + 20),
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(equipment, textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
              if (photoUrl.isNotEmpty) ...[
                const SizedBox(height: 16),
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: Image.network(
                      photoUrl,
                      width: double.infinity,
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        height: 180,
                        color: const Color(0xFF20344C),
                        alignment: Alignment.center,
                        child: const Icon(Icons.image_not_supported_outlined,
                          color: Colors.white54, size: 42),
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: ownerId.isEmpty ? null : () {
                  Navigator.pop(sheetContext);
                  Navigator.push(context, MaterialPageRoute(
                    builder: (_) => PublicUserProfileScreen(
                      userId: ownerId,
                      currentUser: widget.currentUser,
                    ),
                  ));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                  child: Row(children: [
                    CircleAvatar(
                      radius: 25,
                      backgroundColor: const Color(0xFF263B55),
                      backgroundImage: garageProfileImage(ownerPhotoUrl),
                      child: ownerPhotoUrl.isEmpty
                          ? const Icon(Icons.person, color: Colors.white70)
                          : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.arabic ? 'المالك' : 'خاوەن ئامێر',
                          style: const TextStyle(color: Colors.white70)),
                        const SizedBox(height: 3),
                        Text(owner, style: const TextStyle(
                          color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 3),
                        Text(widget.arabic ? 'عرض الملف الشخصي' : 'بینینی پرۆفایل',
                          style: const TextStyle(color: Color(0xFFFFA12B), fontSize: 12)),
                      ],
                    )),
                    const Icon(Icons.open_in_new, color: Color(0xFFFFA12B), size: 19),
                  ]),
                ),
              ),
              const Divider(color: Colors.white24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(widget.arabic ? 'الموقع' : 'شوێنی ئامێر', style: const TextStyle(color: Colors.white70)),
                subtitle: Text(location.isEmpty ? '—' : location, style: const TextStyle(color: Colors.white, fontSize: 16)),
              ),
              if (notes.isNotEmpty) ...[
                const Divider(color: Colors.white24),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(widget.arabic ? 'ملاحظات' : 'تێبینی', style: const TextStyle(color: Colors.white70)),
                  subtitle: Text(notes, style: const TextStyle(color: Colors.white)),
                ),
              ],
              if (phone.isNotEmpty) ...[
                const Divider(color: Colors.white24),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(widget.arabic ? 'رقم الهاتف' : 'ژمارەی تەلەفۆن', style: const TextStyle(color: Colors.white70)),
                  subtitle: SelectableText(phone, style: const TextStyle(color: Colors.white, fontSize: 17)),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Tooltip(
                    message: widget.arabic ? 'إرسال رسالة' : 'ناردنی نامە',
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFFF8500),
                        minimumSize: const Size(58, 52),
                        padding: const EdgeInsets.all(14),
                      ),
                      onPressed: ownerId.isEmpty || ownerId == widget.currentUser.uid ? null : () {
                        Navigator.pop(sheetContext);
                        _openChat(context, ownerId, owner, post.id, equipment);
                      },
                      child: const Icon(Icons.message_outlined, color: Colors.white, size: 24),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Tooltip(
                    message: widget.arabic ? 'اتصال هاتفي' : 'پەیوەندی تەلەفۆنی',
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(58, 52),
                        padding: const EdgeInsets.all(14),
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFFFF8500)),
                      ),
                      onPressed: phone.isEmpty ? null : () async {
                        final uri = Uri(scheme: 'tel', path: phone);
                        if (await canLaunchUrl(uri)) {
                          await launchUrl(uri);
                        } else if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(widget.arabic ? 'تعذر فتح تطبيق الهاتف.' : 'نەتوانرا ئەپی تەلەفۆن بکرێتەوە.'),
                          ));
                        }
                      },
                      child: const Icon(Icons.phone_outlined, size: 24),
                    ),
                  ),
                ],
              ),
            ],
          )),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    floatingActionButton: FloatingActionButton.extended(
      heroTag: 'heavy_equipment_map',
      backgroundColor: const Color(0xFFFF8500),
      foregroundColor: Colors.white,
      onPressed: () => Navigator.push(context, MaterialPageRoute(
        builder: (_) => HeavyEquipmentMapScreen(arabic: widget.arabic),
      )),
      icon: const Icon(Icons.map_outlined),
      label: Text(widget.arabic ? 'الخريطة' : 'نەخشە'),
    ),
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.arabic ? 'المعدات الثقيلة' : 'ئامێرە قورسەکان',
                  textAlign: TextAlign.right,
                  style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _searchController,
                  textAlign: TextAlign.right,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: widget.arabic ? 'ابحث عن معدة أو مدينة...' : 'گەڕان بەدوای ئامێر یان شار...',
                    hintStyle: const TextStyle(color: Colors.white54),
                    prefixIcon: IconButton(
                      tooltip: widget.arabic ? 'بحث' : 'گەڕان',
                      icon: const Icon(Icons.search, color: Color(0xFFFF8500)),
                      onPressed: () => setState(() => _searchText = _searchController.text.trim().toLowerCase()),
                    ),
                    filled: true,
                    fillColor: const Color(0xFF142338),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFF314257)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: Color(0xFFFF8500)),
                    ),
                  ),
                  onSubmitted: (value) => setState(() => _searchText = value.trim().toLowerCase()),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('heavy_equipment')
                  .where('status', isEqualTo: 'بەردەست').snapshots(),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(child: Text(
                    widget.arabic ? 'تعذر تحميل المعدات.' : 'نەتوانرا پۆستەکانی ئامێرەکان باربکرێن.',
                    style: const TextStyle(color: Colors.white70),
                  ));
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator(color: Color(0xFFFF8500)));
                }
                final posts = snapshot.data!.docs.toList()
                  ..sort((a, b) {
                    final av = a.data()['createdAt'];
                    final bv = b.data()['createdAt'];
                    final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
                    final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
                    return bt.compareTo(at);
                  });
                final filteredPosts = posts.where((post) {
                  if (_searchText.isEmpty) return true;
                  final data = post.data();
                  final searchable = [
                    data['equipment'], data['location'], data['ownerName'], data['phone'],
                  ].whereType<Object>().join(' ').toLowerCase();
                  return searchable.contains(_searchText);
                }).toList();
                if (filteredPosts.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        widget.arabic ? 'لا توجد نتائج مطابقة' : 'هیچ ئەنجامێک نەدۆزرایەوە',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70, fontSize: 16),
                      ),
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: filteredPosts.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final post = filteredPosts[index];
                    final data = post.data();
                    final equipment = (data['equipment'] ?? (widget.arabic ? 'معدات ثقيلة' : 'ئامێری قورس')).toString();
                    final location = (data['location'] ?? '').toString();
                    final owner = (data['ownerName'] ?? (widget.arabic ? 'مالك المعدة' : 'خاوەنی ئامێر')).toString();
                    final ownerId = (data['ownerId'] ?? '').toString();
                    final phone = (data['phone'] ?? '').toString().trim();
                    final photoUrl = (data['photoUrl'] ?? '').toString().trim();
                    return InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => _openDetails(context, post),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF142338),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0xFF314257)),
                        ),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: SizedBox(
                                width: 112,
                                height: 112,
                                child: photoUrl.isNotEmpty
                                    ? Image.network(
                                        photoUrl,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => Container(
                                          color: const Color(0xFF20344C),
                                          alignment: Alignment.center,
                                          child: const Icon(Icons.image_not_supported_outlined,
                                            color: Colors.white54, size: 32),
                                        ),
                                      )
                                    : Container(
                                        color: const Color(0xFF20344C),
                                        alignment: Alignment.center,
                                        child: const Icon(Icons.front_loader,
                                          color: Color(0xFFFFA12B), size: 38),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(equipment, textAlign: TextAlign.right, maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
                                  if (location.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(location, textAlign: TextAlign.right, maxLines: 2, overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.white70, fontSize: 13)),
                                  ],
                                  const SizedBox(height: 5),
                                  const SizedBox(height: 7),
                                  InkWell(
                                    onTap: ownerId.isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(
                                      builder: (_) => PublicUserProfileScreen(
                                        userId: ownerId,
                                        currentUser: widget.currentUser,
                                      ),
                                    )),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(
                                          child: Text(owner, textAlign: TextAlign.right, maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
                                        ),
                                        const SizedBox(width: 4),
                                        const Icon(Icons.person_outline, color: Color(0xFFFFA12B), size: 16),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: widget.arabic ? 'محادثة' : 'چات',
                                        visualDensity: VisualDensity.compact,
                                        constraints: const BoxConstraints(minWidth: 36, minHeight: 34),
                                        padding: EdgeInsets.zero,
                                        icon: const Icon(Icons.chat_bubble_outline, color: Color(0xFFFFA12B), size: 20),
                                        onPressed: ownerId.isEmpty || ownerId == widget.currentUser.uid
                                            ? null
                                            : () => _openChat(context, ownerId, owner, post.id, equipment),
                                      ),
                                      IconButton(
                                        tooltip: widget.arabic ? 'اتصال' : 'پەیوەندی',
                                        visualDensity: VisualDensity.compact,
                                        constraints: const BoxConstraints(minWidth: 36, minHeight: 34),
                                        padding: EdgeInsets.zero,
                                        icon: const Icon(Icons.phone_outlined, color: Color(0xFFFFA12B), size: 20),
                                        onPressed: phone.isEmpty ? null : () async {
                                          final uri = Uri(scheme: 'tel', path: phone);
                                          if (await canLaunchUrl(uri)) {
                                            await launchUrl(uri);
                                          } else if (context.mounted) {
                                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                                              content: Text(widget.arabic ? 'تعذر فتح تطبيق الهاتف.' : 'نەتوانرا ئەپی تەلەفۆن بکرێتەوە.'),
                                            ));
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            if ((data['ownerId'] ?? '').toString() == widget.currentUser.uid)
                              IconButton(
                                tooltip: widget.arabic ? 'حذف المنشور' : 'سڕینەوەی پۆست',
                                icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                                onPressed: () => _deleteHeavyEquipmentPost(context, post),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}

class HeavyEquipmentMapScreen extends StatelessWidget {
  const HeavyEquipmentMapScreen({super.key, required this.arabic});
  final bool arabic;

  void _showEquipment(BuildContext context, Map<String, dynamic> data) {
    final equipment = (data['equipment'] ?? (arabic ? 'معدات ثقيلة' : 'ئامێری قورس')).toString();
    final location = (data['location'] ?? '').toString();
    final owner = (data['ownerName'] ?? (arabic ? 'مالك المعدة' : 'خاوەنی ئامێر')).toString();
    final ownerId = (data['ownerId'] ?? '').toString();
    final ownerPhotoUrl = (data['ownerPhotoUrl'] ?? '').toString();
    final phone = (data['phone'] ?? '').toString().trim();
    final postId = (data['id'] ?? '').toString();
    final currentUser = FirebaseAuth.instance.currentUser;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF102238),
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(equipment, textAlign: TextAlign.right,
              style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Text('${arabic ? 'الموقع' : 'شوێن'}: ${location.isEmpty ? '—' : location}',
              textAlign: TextAlign.right, style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 12),
            InkWell(
              onTap: ownerId.isEmpty ? null : () {
                Navigator.pop(sheetContext);
                Navigator.push(context, MaterialPageRoute(
                  builder: (_) => PublicUserProfileScreen(
                    userId: ownerId,
                    currentUser: currentUser!,
                  ),
                ));
              },
              child: Row(children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: const Color(0xFF263B55),
                  backgroundImage: garageProfileImage(ownerPhotoUrl),
                  child: ownerPhotoUrl.isEmpty
                      ? const Icon(Icons.person, color: Colors.white70)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(arabic ? 'المالك' : 'خاوەن ئامێر',
                      style: const TextStyle(color: Colors.white70)),
                    Text(owner, style: const TextStyle(
                      color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                    Text(arabic ? 'عرض الملف الشخصي' : 'کلیک بکە بۆ بینینی پرۆفایل',
                      style: const TextStyle(color: Color(0xFFFFA12B), fontSize: 12)),
                  ],
                )),
                const Icon(Icons.open_in_new, color: Color(0xFFFFA12B)),
              ]),
            ),
            if (phone.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('${arabic ? 'الهاتف' : 'تەلەفۆن'}: $phone',
                textAlign: TextAlign.right, style: const TextStyle(color: Colors.white70)),
            ],
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF8500), foregroundColor: Colors.white),
                onPressed: currentUser == null || ownerId.isEmpty || ownerId == currentUser.uid ? null : () async {
                  final ids = [currentUser.uid, ownerId]..sort();
                  final chatId = ids.join('_');
                  await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                    'participants': ids,
                    'type': 'direct',
                    'heavyEquipmentId': postId,
                    'equipmentTitle': equipment,
                    'cargoTitle': equipment,
                    'ownerId': ownerId,
                    'ownerName': owner,
                    'updatedAt': FieldValue.serverTimestamp(),
                  }, SetOptions(merge: true));
                  if (!sheetContext.mounted) return;
                  Navigator.pop(sheetContext);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                    user: currentUser,
                    chatId: chatId,
                    title: arabic ? 'محادثة مع $owner' : 'چات لەگەڵ $owner',
                  )));
                },
                icon: const Icon(Icons.chat_bubble_outline),
                label: Text(arabic ? 'محادثة' : 'چات'),
              ),
              const SizedBox(width: 14),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFFFFA12B)),
                ),
                onPressed: phone.isEmpty ? null : () async {
                  final uri = Uri(scheme: 'tel', path: phone);
                  if (await canLaunchUrl(uri)) {
                    await launchUrl(uri);
                  } else if (sheetContext.mounted) {
                    ScaffoldMessenger.of(sheetContext).showSnackBar(SnackBar(
                      content: Text(arabic ? 'تعذر فتح تطبيق الهاتف.' : 'نەتوانرا ئەپی تەلەفۆن بکرێتەوە.'),
                    ));
                  }
                },
                icon: const Icon(Icons.phone_outlined),
                label: Text(arabic ? 'اتصال' : 'تەلەفۆن'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    appBar: AppBar(title: Text(arabic ? 'خريطة المعدات الثقيلة' : 'نەخشەی ئامێرە قورسەکان')),
    body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('heavy_equipment')
          .where('status', isEqualTo: 'بەردەست').snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(child: Text(arabic ? 'تعذر تحميل الخريطة.' : 'نەتوانرا نەخشە باربکرێت.',
            style: const TextStyle(color: Colors.white70)));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator(color: Color(0xFFFF8500)));
        }
        final markers = <Marker>[];
        final points = <LatLng>[];
        for (final post in snapshot.data!.docs) {
          final data = post.data();
          final locationData = data['locationData'];
          final latValue = locationData is Map ? locationData['latitude'] : data['latitude'];
          final lngValue = locationData is Map ? locationData['longitude'] : data['longitude'];
          if (latValue is! num || lngValue is! num) continue;
          final point = LatLng(latValue.toDouble(), lngValue.toDouble());
          points.add(point);
          markers.add(Marker(
            point: point,
            width: 66,
            height: 72,
            child: GestureDetector(
              onTap: () => _showEquipment(context, {...data, 'id': post.id}),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF8500),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 5)],
                  ),
                  child: const Icon(Icons.agriculture, color: Colors.white, size: 25),
                ),
                const Icon(Icons.arrow_drop_down, color: Color(0xFFFF8500), size: 18),
              ]),
            ),
          ));
        }
        if (markers.isEmpty) {
          return Center(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              arabic
                ? 'لا توجد معدات مسجلة بإحداثيات GPS. افتح إضافة معدة وحدد موقعها على الخريطة ثم احفظها.'
                : 'هیچ ئامێرێک بە کۆئۆردیناتی GPS تۆمار نەکراوە. ئامێرەکە زیاد بکە و شوێنەکەی لەسەر نەخشە دیاری بکە.',
              textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70),
            ),
          ));
        }
        final bounds = LatLngBounds.fromPoints(points);
        return FlutterMap(
          options: MapOptions(
            initialCameraFit: CameraFit.bounds(
              bounds: bounds,
              padding: const EdgeInsets.all(56),
              maxZoom: 14,
            ),
            minZoom: 4,
            maxZoom: 18,
          ),
          children: [
            garageMapTileLayer(),
            MarkerLayer(markers: markers),
            const RichAttributionWidget(attributions: [
              TextSourceAttribution('© Mapbox'),
              TextSourceAttribution('© OpenStreetMap contributors'),
            ]),
          ],
        );
      },
    ),
  );
}


class GarageMarketplaceScreen extends StatelessWidget {
  const GarageMarketplaceScreen({super.key, required this.user, required this.arabic});
  final User user;
  final bool arabic;

  static const categories = <Map<String, dynamic>>[
    {'ku':'ئامێری کشتوکاڵ','ar':'المعدات الزراعية','icon':Icons.agriculture_rounded,'color':Color(0xFF82B968),'key':'agriculture','tag':'AGRICULTURE','image':'assets/agriculture.png'},
    {'ku':'ئامێری بیناسازی','ar':'معدات البناء','icon':Icons.construction_rounded,'color':Color(0xFFFFA13A),'key':'construction','tag':'CONSTRUCTION','image':'assets/file_00000000c3289210bfb3204f8a4c0603.png'},
    {'ku':'بارهەڵگر','ar':'الشاحنات','icon':Icons.local_shipping_rounded,'color':Color(0xFF65B5E8),'key':'trucks','tag':'TRUCKS','image':'assets/file_0000000034909210bcb74b6244d17a23.png'},
    {'ku':'ئۆتۆمبێل','ar':'السيارات','icon':Icons.directions_car_filled_rounded,'color':Color(0xFFB49AEF),'key':'cars','tag':'CARS','image':'assets/file_0000000095d09210ad0a4e903a3a17e4.png'},
    {'ku':'کەلوپەلی یەدەگ','ar':'قطع الغيار','icon':Icons.build_circle_rounded,'color':Color(0xFFE58A68),'key':'spare_parts','tag':'SPARE PARTS','image':'assets/file_0000000004849210a41bd4db5e51fc31.png'},
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    appBar: AppBar(
      title: Text(arabic ? 'السوق' : 'بازاڕ',
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 20)),
      centerTitle: true,
      backgroundColor: const Color(0xFF0B1B2D),
      foregroundColor: Colors.white,
      elevation: 0,
    ),
    body: Stack(
      children: [
        Positioned.fill(child: Image.asset('assets/market_background.png', fit: BoxFit.cover)),
        Positioned.fill(child: Container(color: const Color(0xCC071321))),
        SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 30),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF1B3A59), Color(0xFF102238), Color(0xFF0C1929)],
              ),
              border: Border.all(color: const Color(0xFF34516D), width: 1),
              boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 20, offset: Offset(0, 9))],
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('GARAGE  /  MARKET',
                        style: TextStyle(color: Color(0xFFFF9A2E), fontSize: 11, fontWeight: FontWeight.w900, letterSpacing: 1.3)),
                      const SizedBox(height: 10),
                      Text(arabic ? 'سوق البيع والشراء' : 'بازاڕی کڕین و فرۆشتن',
                        textAlign: TextAlign.right,
                        style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 7),
                      Text(
                        arabic ? 'كل ما تحتاجه للمركبات والمعدات في مكان واحد' : 'ئامێر و ئۆتۆمبێل و کەلوپەلی یەدەگ لە یەک شوێن',
                        textAlign: TextAlign.right,
                        style: const TextStyle(color: Colors.white70, fontSize: 12, height: 1.5),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  width: 66, height: 66,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF9828).withOpacity(.13),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: const Color(0x55FF9828)),
                  ),
                  child: const Icon(Icons.storefront_rounded, color: Color(0xFFFF9828), size: 36),
                ),
              ],
            ),
          ),
          const SizedBox(height: 25),
          Row(
            children: [
              Container(width: 4, height: 22, decoration: BoxDecoration(color: const Color(0xFFFF9828), borderRadius: BorderRadius.circular(4))),
              const SizedBox(width: 9),
              Expanded(
                child: Text(arabic ? 'تصفح الأقسام' : 'بەشەکانی بازاڕ',
                  textAlign: TextAlign.right,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 18)),
              ),
            ],
          ),
          const SizedBox(height: 13),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: categories.length + 1,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2, crossAxisSpacing: 12, mainAxisSpacing: 12, childAspectRatio: 0.90,
            ),
            itemBuilder: (context, index) {
              if (index == categories.length) {
                return Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(22),
                    onTap: () => Navigator.push(context, MaterialPageRoute(
                      builder: (_) => GarageSellCategoryScreen(arabic: arabic),
                    )),
                    child: Ink(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft, end: Alignment.bottomRight,
                          colors: [Color(0xFF172D45), Color(0xFF0C1929)],
                        ),
                        border: Border.all(color: const Color(0xFFFF9828), width: 1.7),
                        boxShadow: const [BoxShadow(color: Color(0x33FF9828), blurRadius: 14, offset: Offset(0, 4))],
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Image.asset(
                            'assets/file_0000000011ac9210a863db6670f1c145.png',
                            width: 86, height: 82, fit: BoxFit.contain,
                          ),
                          const SizedBox(height: 5),
                          Text(
                            arabic ? 'أضف معدّاتك للبيع' : 'ئامێرەکەت بۆ فرۆشتن دابنێ',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w900),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            arabic ? 'انشر إعلان معدّاتك بسهولة' : 'ئامێرەکەت وێنە بکە و ئیعلانەکەت بڵاو بکەرەوە',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70, fontSize: 9, height: 1.15),
                          ),
                          const SizedBox(height: 7),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF9828),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Flexible(
                                  child: Text(
                                    arabic ? 'أضف إعلانك' : 'دانانەوەی ئیعلان',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Color(0xFF101820), fontWeight: FontWeight.w900, fontSize: 12),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                const Icon(Icons.arrow_forward_rounded, color: Color(0xFF101820), size: 17),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }
              final item = categories[index];
              final accent = item['color'] as Color;
              return Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(21),
                  onTap: () => Navigator.push(context, MaterialPageRoute(
                    builder: (_) => GarageMarketCategoryScreen(
                      user: user, arabic: arabic,
                      category: item['key'] as String,
                      title: (arabic ? item['ar'] : item['ku']) as String,
                    ),
                  )),
                  child: Ink(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(21),
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft, end: Alignment.bottomRight,
                        colors: [Color(0xFF1B3047), Color(0xFF101D2D)],
                      ),
                      border: Border.all(color: const Color(0xFF30465E)),
                    ),
                    child: Stack(
                      children: [
                        Positioned(
                          left: -15, top: 25,
                          child: Icon(item['icon'] as IconData, size: 94, color: accent.withOpacity(.055)),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Container(
                                width: 142, height: 88,
                                decoration: BoxDecoration(
                                  color: accent.withOpacity(.15),
                                  borderRadius: BorderRadius.circular(17),
                                  border: Border.all(color: accent.withOpacity(.28)),
                                ),
                                child: item['image'] != null
                                    ? ClipRRect(borderRadius: BorderRadius.circular(15), child: Image.asset(item['image'] as String, width: 142, height: 88, fit: BoxFit.contain))
                                    : Icon(item['icon'] as IconData, color: accent, size: 31),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text((arabic ? item['ar'] : item['ku']) as String,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14)),
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Text(arabic ? 'عرض المنتجات' : 'بینینی کاڵاکان',
                                        style: const TextStyle(color: Color(0xFFFFA12B), fontSize: 11, fontWeight: FontWeight.w800)),
                                      const SizedBox(width: 4),
                                      const Icon(Icons.arrow_forward_rounded, color: Color(0xFFFFA12B), size: 15),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 18),

          Center(
            child: Text(
              arabic ? 'GARAGE MARKET • KURDISTAN & IRAQ' : 'GARAGE MARKET • کوردستان و عێراق',
              style: const TextStyle(color: Colors.white30, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: .7),
            ),
          ),
        ],
      ),
    ),
      ],
    ),
  );
}

class GarageMarketCategoryScreen extends StatelessWidget {
  const GarageMarketCategoryScreen({super.key,required this.user,required this.arabic,required this.category,required this.title});
  final User user; final bool arabic; final String category; final String title;
  @override
  Widget build(BuildContext context)=>Scaffold(backgroundColor:const Color(0xFF071321),appBar:AppBar(title:Text(title,style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold)),backgroundColor:const Color(0xFF0B1B2D),foregroundColor:Colors.white),
    body:StreamBuilder<QuerySnapshot<Map<String,dynamic>>>(stream:FirebaseFirestore.instance.collection('market_listings').where('category',isEqualTo:category).snapshots(),builder:(context,snapshot){
      if(snapshot.hasError)return const Center(child:Text('هەڵە لە بارکردنی کاڵاکان',style:TextStyle(color:Colors.white70)));
      if(!snapshot.hasData)return const Center(child:CircularProgressIndicator(color:Color(0xFFFF8500)));
      final docs=snapshot.data!.docs;if(docs.isEmpty)return Center(child:Column(mainAxisSize:MainAxisSize.min,children:[const Icon(Icons.storefront_outlined,color:Colors.white24,size:58),const SizedBox(height:12),Text(arabic?'لا توجد إعلانات في هذا القسم بعد':'هێشتا هیچ کاڵایەک لەم بەشەدا تۆمار نەکراوە',style:const TextStyle(color:Colors.white70))]));
      return ListView.builder(padding:const EdgeInsets.all(14),itemCount:docs.length,itemBuilder:(context,i){final d=docs[i].data();return Container(margin:const EdgeInsets.only(bottom:10),padding:const EdgeInsets.all(14),decoration:BoxDecoration(color:const Color(0xFF142338),borderRadius:BorderRadius.circular(16),border:Border.all(color:const Color(0xFF30465E))),child:Column(crossAxisAlignment:CrossAxisAlignment.end,children:[Text((d['title']??'').toString(),style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold,fontSize:16)),if((d['details']??'').toString().isNotEmpty)Text(d['details'].toString(),style:const TextStyle(color:Colors.white70)),if((d['price']??'').toString().isNotEmpty)Text(d['price'].toString(),style:const TextStyle(color:Color(0xFFFFA12B),fontWeight:FontWeight.bold))]));});
    }));
}
class MarketScreen extends StatefulWidget {
  const MarketScreen({super.key, required this.user});
  final User user;

  @override
  State<MarketScreen> createState() => _MarketScreenState();
}

const String _garageTruckLogoBase64 = '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgwKCA0MCwwPDg0QFCIWFBISFCkdHxgiMSszMjArLy42PE1CNjlJOi4vQ1xESVBSV1dXNEFfZl5UZU1VV1P/2wBDAQ4PDxQSFCcWFidTNy83U1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1NTU1P/wgARCABIAJoDASIAAhEBAxEB/8QAGgAAAgMBAQAAAAAAAAAAAAAAAAUDBAYBAv/EABcBAQEBAQAAAAAAAAAAAAAAAAABAwL/2gAMAwEAAhADEAAAAc4B1yABzocLN/LVRM7q56Va9jTa5ZLy1v8AfGXLsNkAAAUAQHWPHdZhUiz0t+Wrm8p/bpLpxldzjdnZLEsQj3mZB/Uo3KW99eU575JLPX4yl7bnZpVuyi9RPM+irUZt/XnO7D1GFj26WkHW0NkVS+vJL3uaW4wzsZpY0Fss0194rUrl2lbS2rh22x7aJ1LDgi8yy17TvEdhOBF0D1wDvsCOQA8AerQHsBedBKcAV//EACcQAAICAQIFBAMBAAAAAAAAAAIDAAEEBREQEhMUIiEjJDAgMjQz/9oACAEBAAEFAvppRlO2OWEFRnCAw+0EmcHFGpsC6LJjMizBPKjAPHNxWGYCbdZS7C/pWkmSgUmFlQOs616fvM4RVhVW9tDcbYNS3iM+HveEg5emnUbiMBX4VV3YrBUPIIotTHEnAAJ4hU1T+dFbvrzdqR2sEeTuAtMYGY+F+3ABs76lLoRJpilSoOTZwFuugWIcNV/ywvXLRe7c3GLIq0sQ9oGB7Xxya85Vb3Zeg8sWGQ0QwFhS+Tbjq366f/Zh+tWezbASjhBol0AnsXOgJWdfFgARQcaopVDORpT2F2eagZepBC1JkLMeUIyKIbaWIakVY+QhhwmATMwQFu2PLoBrIX08OY7EAnv6GFmvKbPZQ4m8HBGcnmDiIHctZAvVUvMTy5B9xkNTSltzbAiUbcQ1t7azuK909QvjTNrsrIt5z3LK7gnY0txLhHZl1mTrMlHdMJpEA5rhHv3zv3zv3zv3xrjdc//EACERAAECBQUBAAAAAAAAAAAAAAIAAQMQERIgEzEyQEJh/9oACAEDAQE/AZjCIlpCPJ0VvnIQqrhHZPEJ5Ni31OVe7//EACERAAIBAwMFAAAAAAAAAAAAAAECAAMQIBESMBMxMkJh/9oACAECAQE/AbtVVZ1mbxETd7ZM4WbWfvBTUQQ4n5ANMDbXkHH/AP/EADMQAAEDAgMFBAoDAQAAAAAAAAEAAhEDIRIiMRBBUWFxIDJCkQQTIzBSYnKBgrEzkqHB/9oACAEBAAY/Avc2aVcgLLJHGFlErM0j3ukdVmMrc1ZGyoiE0u0hTRoGmOJK77XRuUupsP4rulv39zwHFX1WQeayS79LFXfiPAIhjQJKhU2bsQWqzZRzRipE81La3+ysr2nqsRZBbrG/swFNQyeCy5QsonmpqHEeCiwGwfUqY+ZPB0bCYGHDPBAHxW25XuH3UYp6o2jltgKKeu9ygAucpqnG74WrAxtvhpj/AKrkUhwFz5qwvxOxnVU+qr/Wm4SJHFNBGabI42lvYDvjE7cLdP2s3kFFNvq2KarsX6UUxbkOxTTVVPGoUGYTfegS0Eherd4tE0OdVaY3FfzH8mLJVYUJ1Y/DshgJXtKgHJtyvZ0CfmqLNUj6Aszmz8xXenosrCVZrQv5I6LM4nqsYuVNQvxEzZYWyDz2U3YsMHeNUfWB1zIIXeqD7KWVTPRM5mf82RUxOM6BRSohq1DegUufb5nK9Vn7WaofsE7BoOKJp0qQw62WLDYwYWlFv4ysuv0oNbpoE2rTcbHeowTaVRwRIvdD2bC5vh1V/R2f1UD0YdbrQgTads4WouOp7BjejEX4rEdV3l3isfimUGeEXQaCIHJat8lq3yWo8lqPJS/Z/8QAJxABAAIBAwQBBAMBAAAAAAAAAQARITFBURBhcZGBMKGxwSDh8NH/2gAIAQEAAT8h+lyKrLNbYtKTeCEYnwJfqOU/3Pq5Qo5jWB+oWlFzBLsJqsZV24ZsCXfmAuwCubKnZaz5NuH4mho7WPo54O4gNseTLMfLGFCc6CAhHxEKIgYJR8mpQmizwRqs3gzEvcYfbWAs+V4ZMqs9kZDxKop5ALBz/E0FrBQ2zOM/Ylafls9ym7PYII+xGnTTx3sH5i1aArvGsWN6Jubll3iU10+xhFsrvjGXzhXo26+0jxHVuCyITTGb2DyzJo2flRmUf7WMtZyLffRY+f1h9pLr4eiVHrcboMhoQN3LARbpIhqJ8dPECvoPz3+/RqiV6fewNSfyTMO8Yv51YRvDZahCgB2D+Cw92G+yL9ukg9l0uuhHkgsU0m+O3yldY2chE0/czUq4yR1qqAnGvRNsmtEM5/8A1VM+5yV9obG8fsZVjuNr95+m0N92ai/+7N8eCojfmVwWIBVMYXoQkJ2w8bnprQhLg2azULipSSzTzCxBgmly5RNj6CgU22ohpXf+pbVQgkItvTOS+zFO0/DENbLR/viUVFlvjFQgu20lQ+5gqqNMVCLxx44nJhvd3JSucBvklwq+GlmR2bIonaX8ZO4hQ1nOAIiA4zZwbHXBrxsxNYgtnidcB3ZphIKNguNVymDV6gcglrGRjIoRAd5S6lF9EWRYIgiaDRRR0//aAAwDAQACAAMAAAAQCCT6AVmBLMCOB70gdKMqVN/EPF3irm245mUyv/8AtYownwon/AYP/8QAHREAAgMBAAMBAAAAAAAAAAAAAAEQETEhIDBBUf/aAAgBAwEBPxCcJDId6FeLO8Qse3+s1GNt9cLLLUKtwM4+SxFFFDi0WzsYXL9f/8QAHhEAAwADAAIDAAAAAAAAAAAAAAERECExIFEwQcH/2gAIAQIBAT8QzrmxfqxpovjqOv0Puxekc9CTSwSuyM3hnwL3+xvC7gnBCiHSMiIsdGhFOPghBH//xAAnEAEAAgECBQQDAQEAAAAAAAABABEhMUFRYXGBkRChsdEgwfAw8f/aAAgBAQABPxD/AABWgV4EKtg7pR7wDMVqyjtE4KyGQaUH/eLnJADkP9K6y8olc8KGEwcG6r+5zcQgItwUtglVAmFq5V1zUtOW8DwNOnaY47T1nVMsaQd0m3zSFP8AEqnPv+FfjTe4Xobwf17XsQm0f60iLemQebN4hGod/qpSsb1Xm88dIwepDu1HDe0W/kISQXQV+C4iVV9ZT8Jdi2g+32hDaZfyuP1zYe3zEGahyYbibkPwRnpglPYWGa7by6PZK/baOl95NHWHCtUan9swT2DodiGQeMXVD4YLpYVx3IU9qXkAYx1iMO2XLQnzEZajTDWVdabIHiBGRgDRvFLHqt7ChXkPUYJxRoHFiKvdTV5cpdUNtZerHqWdrDhp9pXg+Mp3MHYlc1YynUmdS6sfuz6V8aviBG7LDkLK1boHskeEXUVat+0q00yFZUuJWEBlvDvBL6sj0FEcEbJWOj/AFFew+gje1XQOLByll6S+Ly5QquhoGe50JWPqXD1KDQ+AF9wxgV+4qn0uXKN6v7Etq/xPmLiKfiG8LsO2wmUBlo0zFFLQsZAXZzlSUQom0SnmMJa3S9wTFUrSN1yMQRh+7RY5l6eicfAXeeEPPUE9tENq/QneLPghxXVtPkfiZOBr86NdpaA0bO++kORbZIfuMNVstog6InYvgQMiNFaeY3eA0c9JniCdV0whcBg8+JcuZdQlq6TdLAsSiiWHBSiO4r5iIteQezMuaVa8ljK9K6lU3736MhpYSu15Bh4l0fpSUczJAEO+YGENgAnRf1HyAtmXsSgEuh+1L6FoIdBW9t0IGhYFVLi+ksRieEBTGhcCHjAcd2Z/irQXttpLQooFWat8/EzB9gFhxRtY4heiGWaDw5xuJfHdhkbPmXtjCdFw5YeUtTHCYXhlKukChvVzAAhuoIA8Et139BlQcTIxXeMjaKOLL7WdIGUNHAX7glKnRYgZVglpqY7Kd43LBaYTF+8J4rbRQcAOECoVdH1FcF4h7qWot5yogIqz/MSrBVStHOf85FVsckRp48EavbHPlRQHaVP/9k=';

class _MarketScreenState extends State<MarketScreen> {
  int tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _routeNewDriverToSetup());
  }

  Future<void> _routeNewDriverToSetup() async {
    try {
      final profile = await FirebaseFirestore.instance
          .collection('users').doc(widget.user.uid).get();
      if (!mounted || profile.data()?['role'] != 'driver') return;
      final driver = await FirebaseFirestore.instance
          .collection('driver_locations').doc(widget.user.uid).get();
      if (!mounted || driver.exists) return;
      Navigator.push(context, MaterialPageRoute(
        builder: (_) => DriverSetupScreen(user: widget.user),
      ));
    } catch (e) {
      debugPrint('GARAGE driver setup routing failed: $e');
    }
  }
  String search = '';
  bool arabic = false;
  String bioDraft = '';
  String businessNameDraft = '';
  String profilePhoneDraft = '';
  bool profilePhoneEdited = false;
  bool bioEdited = false;
  bool businessNameEdited = false;
  String profileLocationDraft = '';
  bool profileLocationEdited = false;

  String tr(String ku, String ar) => arabic ? ar : ku;

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: FirebaseFirestore.instance.collection('users').doc(widget.user.uid).snapshots(),
    builder: (context, profileSnapshot) {
      final role = profileSnapshot.data?.data()?['role']?.toString() ?? 'owner';
      final isOwner = role != 'driver';
      return Scaffold(
        backgroundColor: const Color(0xFF071321),
        appBar: tab == 0 || tab == 1 ? null : _garageTopBar(),
        body: SafeArea(
          child: tab == 0
              ? RefreshIndicator(
                  color: const Color(0xFFFF8500),
                  backgroundColor: const Color(0xFF142338),
                  onRefresh: () async {
                    if (mounted) setState(() {});
                    await Future<void>.delayed(const Duration(milliseconds: 500));
                  },
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(                      parent: ClampingScrollPhysics(),
                    ),
                    child: Column(children: [
                       _garageScrollingHeader(),
                       _marketHeader(isOwner),
                       latestPostsFeed(),
                     ]),
                  ),
                )
              : tab == 1
                  ? LocationInfoScreen(user: widget.user)
                  : tab == 2
                      ? ChatListScreen(user: widget.user)
                      : profile(),
        ),
        bottomNavigationBar: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xFF03070D),
                Color(0xFF102039),
                Color(0xFF071321),
                Color(0xFF010306),
              ],
            ),
          ),
          child: NavigationBarTheme(
          data: NavigationBarThemeData(
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            labelTextStyle: MaterialStateProperty.resolveWith<TextStyle?>((states) {
              final selected = states.contains(MaterialState.selected);
              return TextStyle(
                color: selected ? const Color(0xFFFF8500) : const Color(0xFFE2E5E9),
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                letterSpacing: 0.15,
                height: 1.15,
              );
            }),
          ),
          child: NavigationBar(
          height: 82,
          backgroundColor: Colors.transparent,
          indicatorColor: Colors.transparent,
          selectedIndex: tab == 3 ? 0 : tab == 2 ? 1 : tab == 1 ? 3 : 4,
          onDestinationSelected: (v) {
            if (v == 2) {
              Navigator.push(context, MaterialPageRoute(builder: (_) => AddRoleChoiceScreen(user: widget.user)));
              return;
            }
            setState(() => tab = v == 0 ? 3 : v == 1 ? 2 : v == 3 ? 1 : 0);
          },
          destinations: [
            NavigationDestination(
              icon: const Icon(Icons.person_outline_rounded, color: Colors.white70, size: 27),
              selectedIcon: const Icon(Icons.person_rounded, color: Color(0xFFFF8500), size: 27),
              label: tr('پرۆفایل', 'الملف الشخصي'),
            ),
            NavigationDestination(
              icon: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: FirebaseFirestore.instance.collection('chats').where('participants', arrayContains: widget.user.uid).snapshots(),
                builder: (context, snap) {
                  final count = (snap.data?.docs ?? []).fold<int>(0, (sum, d) => sum + ((d.data()['unreadCounts'] is Map ? (d.data()['unreadCounts'][widget.user.uid] as num? ?? 0).toInt() : 0)));
                  return Stack(clipBehavior: Clip.none, children: [
                    const Icon(Icons.chat_bubble_outline_rounded, color: Colors.white70, size: 27),
                    if (count > 0) Positioned(right: -9, top: -8, child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      decoration: const BoxDecoration(color: Color(0xFFFF8500), shape: BoxShape.circle),
                      child: Text(count > 99 ? '99+' : '$count', style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                    )),
                  ]);
                },
              ),
              selectedIcon: const Icon(Icons.chat_bubble_rounded, color: Color(0xFFFF8500), size: 27),
              label: tr('چات', 'المحادثات'),
            ),
            NavigationDestination(
              icon: Container(
                width: 54, height: 54,
                decoration: const BoxDecoration(color: Color(0xFFFF8500), shape: BoxShape.circle),
                child: const Icon(Icons.add_rounded, color: Colors.white, size: 36),
              ),
              label: tr('زیادکردن', 'إضافة'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.map_outlined, color: Colors.white70, size: 28),
              selectedIcon: const Icon(Icons.map_rounded, color: Color(0xFFFF8500), size: 28),
              label: tr('خەریتە', 'الخريطة'),
            ),
            NavigationDestination(
              icon: const Icon(Icons.home_outlined, color: Colors.white70, size: 28),
              selectedIcon: const Icon(Icons.home_rounded, color: Color(0xFFFF8500), size: 28),
              label: tr('سەرەکی', 'الرئيسية'),
            ),
          ],
          ),
          ),
        ),
      );
    },
  );

  Widget _garageScrollingHeader() {
    final bar = _garageTopBar() as AppBar;
    return Container(
      height: 88,
      padding: const EdgeInsets.only(left: 8, right: 4),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF020611),
            Color(0xFF12345A),
            Color(0xFF0A1B30),
            Color(0xFF03070D),
          ],
        ),
      ),
      child: Row(
        children: [
          Expanded(child: bar.title ?? const SizedBox.shrink()),
          ...(bar.actions ?? const <Widget>[]),
        ],
      ),
    );
  }

  PreferredSizeWidget _garageTopBar() => AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        toolbarHeight: 88,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        flexibleSpace: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xFF020611),
                Color(0xFF12345A),
                Color(0xFF0A1B30),
                Color(0xFF03070D),
              ],
            ),
          ),
        ),
        titleSpacing: 14,
        title: SizedBox(
          width: 232,
          height: 80,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Image.asset(
              'assets/garage-logo.png',
              width: 228,
              height: 76,
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
              filterQuality: FilterQuality.high,
            ),
          ),
        ),
        actions: [
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance.collection('users').doc(widget.user.uid)
                .collection('notifications').where('read', isEqualTo: false).snapshots(),
            builder: (context, snap) {
              final count = snap.data?.docs.length ?? 0;
              return IconButton(
                tooltip: tr('ئاگادارکردنەوەکان', 'الإشعارات'),
                onPressed: () => Navigator.push(context, MaterialPageRoute(
                  builder: (_) => NotificationsScreen(user: widget.user))),
                icon: Stack(clipBehavior: Clip.none, children: [
                  const Icon(Icons.notifications_none_rounded, color: Colors.white, size: 29),
                  if (count > 0) Positioned(right: -8, top: -7, child: Container(
                    constraints: const BoxConstraints(minWidth: 19, minHeight: 19),
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF8500),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFF050607), width: 1.5),
                    ),
                    child: Text(count > 99 ? '99+' : '$count',
                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                  )),
                ]),
              );
            },
          ),
          PopupMenuButton<String>(
            tooltip: tr('زیاتر', 'المزيد'),
            icon: const Icon(Icons.menu_rounded, color: Colors.white, size: 31),
            color: const Color(0xFF142338),
            onSelected: (value) {
              if (value == 'ku') setState(() => arabic = false);
              if (value == 'ar') setState(() => arabic = true);
              if (value == 'account') Navigator.push(context, MaterialPageRoute(
                builder: (_) => ProfileSettingsScreen(user: widget.user)));
              if (value == 'profile') setState(() => tab = 3);
              if (value == 'report') Navigator.push(context, MaterialPageRoute(
                builder: (_) => ReportScreen(user: widget.user, arabic: arabic)));
              if (value == 'logout') FirebaseAuth.instance.signOut();
            },
            itemBuilder: (context) => [
              PopupMenuItem(value: 'ku', child: Row(children: [
                const Icon(Icons.language, color: Color(0xFFFF8500)), const SizedBox(width: 10),
                const Text('کوردی', style: TextStyle(color: Colors.white)),
                if (!arabic) const Spacer(),
                if (!arabic) const Icon(Icons.check, color: Color(0xFFFF8500), size: 18),
              ])),
              PopupMenuItem(value: 'ar', child: Row(children: [
                const Icon(Icons.language, color: Color(0xFFFF8500)), const SizedBox(width: 10),
                const Text('العربية', style: TextStyle(color: Colors.white)),
                if (arabic) const Spacer(),
                if (arabic) const Icon(Icons.check, color: Color(0xFFFF8500), size: 18),
              ])),
              const PopupMenuDivider(),
              PopupMenuItem(value: 'account', child: Row(children: [
                const Icon(Icons.manage_accounts_rounded, color: Color(0xFFFF8500)), const SizedBox(width: 10),
                Text(tr('ڕێکخستن و دەستکاری پرۆفایل', 'إعدادات وتعديل الملف الشخصي'), style: const TextStyle(color: Colors.white)),
              ])),
              PopupMenuItem(value: 'profile', child: Row(children: [
                const Icon(Icons.person_outline_rounded, color: Colors.white70), const SizedBox(width: 10),
                Text(tr('بینینی پرۆفایل', 'عرض الملف الشخصي'), style: const TextStyle(color: Colors.white)),
              ])),
              PopupMenuItem(value: 'report', child: Row(children: [
                const Icon(Icons.support_agent, color: Colors.white70), const SizedBox(width: 10),
                Text(tr('ڕاپۆرت و پەیوەندی بە ئەدمین', 'بلاغ ومراسلة الإدارة'), style: const TextStyle(color: Colors.white)),
              ])),
              PopupMenuItem(value: 'logout', child: Row(children: [
                const Icon(Icons.logout, color: Colors.white70), const SizedBox(width: 10),
                Text(tr('چوونەدەرەوە', 'تسجيل الخروج'), style: const TextStyle(color: Colors.white)),
              ])),
            ],
          ),
          const SizedBox(width: 7),
        ],
      );

  Widget _marketHeader(bool owner) => Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF071321), Color(0xFF10243A)]),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              textAlign: arabic ? TextAlign.right : TextAlign.left,
              onChanged: (v) => setState(() => search = v.trim()),
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, color: Colors.white70),
                hintText: tr('گەڕان بۆ بار یان بارهەڵگر...', 'ابحث عن حمولة أو شاحنة...'),
                hintStyle: const TextStyle(color: Colors.white60),
                filled: true,
                fillColor: const Color(0xFF1B2A3D),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _homeShortcutCard(
                    icon: Icons.inventory_2_rounded,
                    label: tr('بارەکان', 'الحمولات'),
                    onTap: () => Navigator.push(context, MaterialPageRoute(
                      builder: (_) => CargoDirectoryScreen(currentUser: widget.user))),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _homeShortcutCard(
                    icon: Icons.local_shipping_rounded,
                    label: tr('بارهەڵگرەکان', 'الشاحنات'),
                    onTap: () => Navigator.push(context, MaterialPageRoute(
                      builder: (_) => DriverDirectoryScreen(currentUser: widget.user))),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 9),
            _homeShortcutCard(
              icon: Icons.agriculture_rounded,
              customIcon: const CustomPaint(size: Size(27, 24), painter: _LoaderIconPainter()),
              label: tr('ئامێرە قورسەکان', 'المعدات الثقيلة'),
              onTap: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => HeavyEquipmentScreen(arabic: arabic, currentUser: widget.user))),
            ),
            const SizedBox(height: 14),
            _marketplaceBanner(),
            const SizedBox(height: 18),
            Row(children: [
              const Icon(Icons.widgets_rounded, color: Color(0xFFFF8500)),
              const SizedBox(width: 8),
              Text(tr('نوێترینەکان', 'الأحدث'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18)),
              const Spacer(),
              Text(tr('بینینی هەموو ←', 'عرض الكل ←'), style: const TextStyle(color: Color(0xFFFF9B28), fontSize: 12)),
            ]),
          ],
        ),
      );


  Widget _marketplaceBanner() => InkWell(
    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => GarageMarketplaceScreen(user: widget.user, arabic: arabic))),
    borderRadius: BorderRadius.circular(18),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AspectRatio(
        aspectRatio: 2.85,
        child: Image.asset(
          'assets/market_banner.png',
          fit: BoxFit.contain,
          alignment: Alignment.center,
          width: double.infinity,
        ),
      ),
    ),
  );

  Widget _homeShortcutCard({required IconData icon, Widget? customIcon, required String label, required VoidCallback onTap}) =>
    InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1A2B40), Color(0xFF101C2C)],
          ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF30445D), width: 1),
          boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 6, offset: Offset(0, 2))],
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            customIcon ?? Icon(icon, color: const Color(0xFFFF900A), size: 21),
            const SizedBox(width: 8),
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      ),
    );

  Widget _roleActionCard({required IconData icon, required String title, required String subtitle, required bool orange, required VoidCallback onTap}) =>
    InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        height: 112,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: orange ? const Color(0xFFFF8500) : const Color(0xFF1B2A3D),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: orange ? const Color(0xFFFFA33D) : const Color(0xFF304157)),
        ),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, color: Colors.white, size: 29),
          const SizedBox(height: 7),
          Text(title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          Text(subtitle, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 11)),
        ]),
      ),
    );

  Widget _latestInfo(IconData icon, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 2),
    child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      Expanded(child: Text(value, textAlign: TextAlign.right, maxLines: 2,
        overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12))),
      const SizedBox(width: 5),
      Icon(icon, color: const Color(0xFFFFA12B), size: 14),
    ]),
  );

  Widget latestPostsFeed() => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
    stream: FirebaseFirestore.instance.collection('cargo').snapshots(),
    builder: (context, cargoSnap) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('driver_locations')
          .where('availableForCargo', isEqualTo: true).snapshots(),
      builder: (context, driverSnap) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance.collection('heavy_equipment')
            .where('status', isEqualTo: 'بەردەست').snapshots(),
        builder: (context, equipmentSnap) {
          if (cargoSnap.hasError || driverSnap.hasError || equipmentSnap.hasError) {
            return const Padding(
              padding: EdgeInsets.all(20),
              child: Text('نەتوانرا نوێترین پۆستەکان باربکرێن.', style: TextStyle(color: Colors.white70)),
            );
          }
          if (!cargoSnap.hasData || !driverSnap.hasData || !equipmentSnap.hasData) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator(color: Color(0xFFFF8500))),
            );
          }
          final items = <Map<String, dynamic>>[];
          for (final doc in cargoSnap.data!.docs) {
            final d = doc.data();
            if (d['status'] == 'گواستراوەتەوە') continue;
            items.add({'type': 'cargo', 'id': doc.id, 'data': d,
              'time': d['createdAt'] is Timestamp ? (d['createdAt'] as Timestamp).millisecondsSinceEpoch : 0});
          }
          for (final doc in driverSnap.data!.docs) {
            final d = doc.data();
            items.add({'type': 'driver', 'id': doc.id, 'data': d,
              'time': d['updatedAt'] is Timestamp ? (d['updatedAt'] as Timestamp).millisecondsSinceEpoch :
                d['createdAt'] is Timestamp ? (d['createdAt'] as Timestamp).millisecondsSinceEpoch : 0});
          }
          for (final doc in equipmentSnap.data!.docs) {
            final d = doc.data();
            items.add({'type': 'equipment', 'id': doc.id, 'data': d,
              'time': d['createdAt'] is Timestamp ? (d['createdAt'] as Timestamp).millisecondsSinceEpoch : 0});
          }
          items.removeWhere((item) {
            final d = item['data'] as Map<String, dynamic>;
            final searchable = item['type'] == 'cargo'
                ? '${d['from'] ?? ''} ${d['to'] ?? ''} ${d['kind'] ?? ''} ${d['vehicle'] ?? ''} ${d['ownerName'] ?? ''}'
                : item['type'] == 'driver'
                    ? '${d['name'] ?? ''} ${d['vehicle'] ?? ''} ${d['destination'] ?? ''}'
                    : '${d['equipment'] ?? ''} ${d['location'] ?? ''} ${d['ownerName'] ?? ''}';
            return !searchable.toLowerCase().contains(search.toLowerCase());
          });
          items.sort((a, b) => (b['time'] as int).compareTo(a['time'] as int));
          if (items.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('هێشتا هیچ پۆستێک تۆمار نەکراوە.', style: TextStyle(color: Colors.white70))),
            );
          }
          return ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 90),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = items[index];
              final d = item['data'] as Map<String, dynamic>;
              final type = item['type'] as String;
              final isCargo = type == 'cargo';
              final isDriver = type == 'driver';
              final title = isCargo ? (d['kind'] ?? 'بار').toString()
                  : isDriver ? (d['vehicle'] ?? 'بارهەڵگر').toString()
                  : (d['equipment'] ?? 'ئامێری قورس').toString();
              final subtitle = isCargo ? '${d['from'] ?? ''}  ←  ${d['to'] ?? ''}'
                  : isDriver ? 'شوێن: ${d['currentCity'] ?? d['currentLocation'] ?? 'شوێنی ئێستا'}  •  مەبەست: ${d['destination'] ?? 'دیاری نەکراوە'}'
                  : (d['location'] ?? '').toString();
              final postPhoto = (d['photoUrl'] ?? '').toString();
              final accountPhoto = (d[isCargo ? 'ownerPhotoUrl' : isDriver ? 'photoUrl' : 'ownerPhotoUrl'] ?? '').toString();
              final ownerName = (d[isCargo ? 'ownerName' : isDriver ? 'name' : 'ownerName'] ?? (isDriver ? 'شۆفێر' : 'بەکارهێنەر')).toString();
              final ownerId = (d[isCargo ? 'ownerId' : isDriver ? 'userId' : 'ownerId'] ?? item['id']).toString();
              final tag = isCargo ? 'بار' : isDriver ? 'بارهەڵگر' : 'ئامێری قورس';
              final icon = isCargo ? Icons.inventory_2_rounded : isDriver ? Icons.local_shipping_rounded : Icons.agriculture_rounded;
              final detailLines = <Widget>[];
              if (isCargo) {
                detailLines.add(_latestInfo(Icons.route_rounded, '${d['from'] ?? 'شوێنی بار'}  ←  ${d['to'] ?? 'شوێنی گەیاندن'}'));
                if ((d['weight'] ?? '').toString().isNotEmpty) detailLines.add(_latestInfo(Icons.scale_outlined, 'کێش: ${d['weight']}'));
                if ((d['vehicle'] ?? '').toString().isNotEmpty) detailLines.add(_latestInfo(Icons.local_shipping_outlined, 'ئۆتۆمبێلی پێویست: ${d['vehicle']}'));
              } else if (isDriver) {
                detailLines.add(_latestInfo(Icons.my_location_rounded, 'شوێنی ئێستا: ${d['currentCity'] ?? d['currentLocation'] ?? 'دیاری نەکراوە'}'));
                detailLines.add(_latestInfo(Icons.flag_rounded, 'مەبەست: ${d['destination'] ?? 'دیاری نەکراوە'}'));
              } else {
                detailLines.add(_latestInfo(Icons.location_on_outlined, 'شوێن: ${d['location'] ?? 'دیاری نەکراوە'}'));
              }
              if ((d['phone'] ?? '').toString().isNotEmpty) detailLines.add(_latestInfo(Icons.phone_outlined, d['phone'].toString()));
              if ((d['notes'] ?? '').toString().trim().isNotEmpty) detailLines.add(_latestInfo(Icons.notes_rounded, 'تێبینی: ${d['notes']}'));
              return InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () {
                  if (isCargo) {
                    Navigator.push(context, MaterialPageRoute(builder: (_) =>
                      CargoDetailsScreen(user: widget.user, cargoId: item['id'] as String, cargo: d)));
                  } else if (isDriver) {
                    Navigator.push(context, MaterialPageRoute(builder: (_) =>
                      DriverListingDetailsScreen(driverId: item['id'] as String, driverData: d, currentUser: widget.user)));
                  } else {
                    showModalBottomSheet<void>(
                      context: context, isScrollControlled: true,
                      backgroundColor: const Color(0xFF102238),
                      builder: (sheetContext) => SafeArea(child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Text(title, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.bold)),
                          if (postPhoto.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            ClipRRect(borderRadius: BorderRadius.circular(12), child: Image.network(postPhoto, height: 190, fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => const SizedBox(height: 80, child: Icon(Icons.image_not_supported, color: Colors.white54)))),
                          ],
                          const SizedBox(height: 12),
                          Text('شوێن: ${d['location'] ?? '—'}', style: const TextStyle(color: Colors.white)),
                          if ((d['notes'] ?? '').toString().isNotEmpty)
                            Text('تێبینی: ${d['notes']}', style: const TextStyle(color: Colors.white70)),
                          if ((d['phone'] ?? '').toString().isNotEmpty)
                            Text('تەلەفۆن: ${d['phone']}', style: const TextStyle(color: Colors.white70)),
                          const SizedBox(height: 14),
                          Row(children: [
                            Expanded(child: OutlinedButton.icon(
                              onPressed: ownerId.isEmpty ? null : () async {
                                final ids = [widget.user.uid, ownerId]..sort();
                                final chatId = ids.join('_');
                                await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                                  'participants': ids,
                                  'type': 'direct',
                                  'updatedAt': FieldValue.serverTimestamp(),
                                }, SetOptions(merge: true));
                                if (!sheetContext.mounted) return;
                                Navigator.pop(sheetContext);
                                Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                                  user: widget.user,
                                  chatId: chatId,
                                  title: 'چات لەگەڵ $ownerName',
                                )));
                              },
                              icon: const Icon(Icons.chat_bubble_outline),
                              label: const Text('چات'),
                            )),
                            const SizedBox(width: 10),
                            Expanded(child: FilledButton.icon(
                              onPressed: (d['phone'] ?? '').toString().trim().isEmpty ? null : () async {
                                final phoneUri = Uri.parse('tel:${d['phone'].toString().trim()}');
                                if (await canLaunchUrl(phoneUri)) await launchUrl(phoneUri);
                              },
                              icon: const Icon(Icons.phone),
                              label: const Text('پەیوەندی'),
                            )),
                          ]),
                          const SizedBox(height: 10),
                          OutlinedButton(
                            onPressed: () => Navigator.pop(sheetContext),
                            child: const Text('داخستن'),
                          ),
                        ]),
                      )),
                    );
                  }
                },
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF142338),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xFF344A63)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: isCargo ? const Color(0xFF087F55) : isDriver ? const Color(0xFF1769AA) : const Color(0xFF9A6716),
                          borderRadius: BorderRadius.circular(8)),
                        child: Text(tag, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                      const Spacer(),
                      InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: ownerId.isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(
                          builder: (_) => PublicUserProfileScreen(userId: ownerId, currentUser: widget.user))),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 155),
                            child: Text(ownerName, maxLines: 1, overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
                          ),
                          const SizedBox(width: 8),
                          CircleAvatar(radius: 19, backgroundColor: const Color(0xFF30465F),
                            backgroundImage: garageProfileImage(accountPhoto),
                            child: accountPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white70, size: 20) : null),
                        ]),
                      ),
                    ]),
                    const SizedBox(height: 11),
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 108, height: 108,
                          child: postPhoto.isNotEmpty
                              ? Image.network(postPhoto, fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Container(color: const Color(0xFF20344C), alignment: Alignment.center,
                                    child: Icon(icon, color: const Color(0xFFFFA12B), size: 32)))
                              : Container(color: const Color(0xFF20344C), alignment: Alignment.center,
                                  child: Icon(icon, color: const Color(0xFFFFA12B), size: 34)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Text(title, textAlign: TextAlign.right, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                        const SizedBox(height: 7),
                        ...detailLines.map((line) => Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: line,
                        )),
                        const Align(alignment: Alignment.centerLeft,
                          child: Icon(Icons.chevron_left, color: Color(0xFFFFA12B), size: 19)),
                      ])),
                    ]),
                  ]),
                ),
              );
            },
          );
        },
      ),
    ),
  );

  Widget cargoFeed() => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('cargo').orderBy('createdAt', descending: true).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('هەڵەی داتابەیس: ${snapshot.error}', style: const TextStyle(color: Colors.white)));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator(color: Color(0xFFFF8500)));
        final docs = snapshot.data!.docs.where((d) {
          final x = d.data();
          final haystack = '${x['from'] ?? ''} ${x['to'] ?? ''} ${x['kind'] ?? ''} ${x['vehicle'] ?? ''}';
          return haystack.toLowerCase().contains(search.toLowerCase());
        }).toList();
        if (docs.isEmpty) return const Center(child: Text('هێشتا هیچ باری تۆمارکراو نییە', style: TextStyle(color: Colors.white70)));
        return ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 90),
          itemCount: docs.length,
          itemBuilder: (context, i) {
            final x = docs[i].data();
            return Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: const Color(0xFF142338),
                borderRadius: BorderRadius.circular(19),
                border: Border.all(color: const Color(0xFF293A50)),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: (x['ownerId'] ?? '').toString().isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: x['ownerId'].toString(), currentUser: widget.user))),
                    child: Row(children: [
                      CircleAvatar(radius: 16, backgroundColor: const Color(0xFF263B55), backgroundImage: garageProfileImage((x['ownerPhotoUrl'] ?? '').toString()), child: (x['ownerPhotoUrl'] ?? '').toString().isEmpty ? const Icon(Icons.person, size: 18, color: Colors.white70) : null),
                      const SizedBox(width: 8),
                      Expanded(child: Text((x['ownerName'] ?? 'خاوەن بار').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600))),
                    ]),
                  )),
                  Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5), decoration: BoxDecoration(color: const Color(0xFF079B62), borderRadius: BorderRadius.circular(8)), child: const Text('بار', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                  const Spacer(),
                  Expanded(child: Text(x['kind'] ?? 'بار', textAlign: TextAlign.right, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17))),
                ]),
                const SizedBox(height: 13),
                Row(children: [
                  const Icon(Icons.trip_origin, color: Color(0xFFFF8500), size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text('${x['from'] ?? ''}  ←  ${x['to'] ?? ''}', textAlign: TextAlign.right, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600))),
                ]),
                const SizedBox(height: 10),
                Wrap(spacing: 14, runSpacing: 7, children: [
                  _cargoMeta(Icons.scale_outlined, '${x['weight'] ?? ''}'),
                  _cargoMeta(Icons.local_shipping_outlined, '${x['vehicle'] ?? ''}'),
                ]),
                if ((x['notes'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 9), child: Text('تێبینی: ${x['notes']}', style: const TextStyle(color: Colors.white70))),
                if (x['showPhone'] == true && x['phone'] != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('مۆبایل: ${x['phone']}', style: const TextStyle(color: Colors.white70))),
                if (x['status'] == 'گواستراوەتەوە')
                  Container(width: double.infinity, padding: const EdgeInsets.all(9), margin: const EdgeInsets.only(top: 8), decoration: BoxDecoration(color: const Color(0xFF087F55), borderRadius: BorderRadius.circular(10)), child: const Text('گواستراوەتەوە', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                Row(children: [
                  Expanded(child: OutlinedButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CargoDetailsScreen(user: widget.user, cargoId: docs[i].id, cargo: x))), icon: const Icon(Icons.visibility_outlined), label: const Text('وردەکاری بار'))),
                  if (x['ownerId'] != widget.user.uid && x['status'] != 'گواستراوەتەوە')
                    IconButton(onPressed: () => openCargoChat(context, widget.user, docs[i].id, x), icon: const Icon(Icons.chat_bubble_outline, color: Color(0xFFFF9B28))),
                  if (x['ownerId'] == widget.user.uid && x['status'] == 'بەردەست')
                    IconButton(tooltip: 'گواستراوەتەوە', onPressed: () async {
                      final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
                        title: const Text('گواستنەوەی بار'),
                        content: const Text('دڵنیایت ئەم بارە گواستراوەتەوە؟ دوای ئەمە شۆفێران ناتوانن داوای بکەن.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('نەخێر')), FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('بەڵێ'))],
                      ));
                      if (ok == true) await docs[i].reference.update({'status': 'گواستراوەتەوە', 'transferredAt': FieldValue.serverTimestamp()});
                    }, icon: const Icon(Icons.local_shipping, color: Color(0xFF36C98F))),
                  if (x['ownerId'] == widget.user.uid)
                    IconButton(tooltip: 'سڕینەوەی بار', onPressed: () async {
                      final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
                        title: const Text('سڕینەوەی بار'),
                        content: const Text('دڵنیایت دەتەوێت ئەم بارە بسڕیتەوە؟ ئەم کردارە ناگەڕێتەوە.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('پاشگەزبوونەوە')), FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('سڕینەوە'))],
                      ));
                      if (ok == true) {
                        await docs[i].reference.delete();
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('بارەکە سڕایەوە.')));
                      }
                    }, icon: const Icon(Icons.delete_outline, color: Colors.redAccent)),
                ]),
              ]),
            );
          },
        );
      },
    );

  Widget _cargoMeta(IconData icon, String value) => Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(icon, color: Colors.white54, size: 16),
    const SizedBox(width: 5),
    Text(value, style: const TextStyle(color: Colors.white70, fontSize: 12)),
  ]);

  Widget profile() => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: FirebaseFirestore.instance.collection('users').doc(widget.user.uid).snapshots(),
    builder: (context, snapshot) {
      final data = snapshot.data?.data() ?? <String, dynamic>{};
      final photo = (data['photoUrl'] ?? '').toString();
      final name = (data['name'] ?? data['username'] ?? '').toString();
      final phone = (data['phone'] ?? widget.user.phoneNumber ?? '').toString();
      final accountType = (data['accountType'] ?? data['role'] ?? 'owner').toString();
      final role = accountType == 'driver' ? 'شۆفێر' : accountType == 'heavy_equipment_owner' ? 'خاوەنی ئامێری بیناسازی' : 'خاوەنی بار';
      final savedLocation = (data['profileLocation'] ?? '').toString().trim();
      final registrationLocation = [data['governorate'], data['city']]
          .where((value) => value != null && value.toString().trim().isNotEmpty)
          .join(' - ');
      final profileLocation = savedLocation.isNotEmpty ? savedLocation : registrationLocation;
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
        padding: EdgeInsets.zero,
        children: [
          // The complete profile, including its header and posts, scrolls together.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            decoration: const BoxDecoration(
              color: Color(0xFF071321),
              border: Border(bottom: BorderSide(color: Color(0xFF263B55))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: () async {
                    try {
                      final picked = await ImagePicker().pickImage(
                        source: ImageSource.gallery,
                        imageQuality: 55,
                        maxWidth: 320,
                        maxHeight: 320,
                      );
                      if (picked == null) return;
                      final bytes = await picked.readAsBytes();
                      final photoData = 'data:image/jpeg;base64,${base64Encode(bytes)}';
                      await FirebaseFirestore.instance.collection('users').doc(widget.user.uid)
                          .set({'photoUrl': photoData}, SetOptions(merge: true));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('وێنەی هەژمار نوێکرایەوە.')),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                      }
                    }
                  },
                  child: Stack(alignment: Alignment.bottomRight, children: [
                    CircleAvatar(
                      radius: 43,
                      backgroundColor: const Color(0xFF263B55),
                      backgroundImage: garageProfileImage(photo),
                      child: photo.isEmpty ? const Icon(Icons.person, size: 46, color: Colors.white70) : null,
                    ),
                    const CircleAvatar(
                      radius: 14,
                      backgroundColor: Color(0xFFFF8500),
                      child: Icon(Icons.camera_alt, size: 15, color: Colors.white),
                    ),
                  ]),
                ),
                const SizedBox(height: 7),
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
                if (phone.isNotEmpty)
                  Text(phone, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 3),
                Text(role, style: const TextStyle(color: Color(0xFFFFA52F), fontWeight: FontWeight.w700, fontSize: 12)),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: const Color(0xFF172B40),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFF263B55)),
                  ),
                  child: Column(children: [
                    _profileInfoRow(Icons.business, 'کۆمپانیا', (data['businessName'] ?? '').toString()),
                    _profileInfoRow(Icons.location_on_outlined, 'شوێن', profileLocation),
                    _profileInfoRow(Icons.badge_outlined, 'جۆری هەژمار', role),
                    _profileInfoRow(Icons.info_outline, 'بایۆ', (data['bio'] ?? '').toString()),
                    if (data['showProfilePhone'] == true && phone.trim().isNotEmpty)
                      _profileInfoRow(Icons.phone, 'ژمارەی تەلەفۆن', phone.trim()),
                  ]),
                ),
                StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance.collection('driver_locations').doc(widget.user.uid).snapshots(),
                  builder: (context, driverSnapshot) {
                    final driver = driverSnapshot.data?.data();
                    if (driver == null) return const SizedBox.shrink();
                    final vehicle = (driver['vehicle'] ?? '').toString().trim();
                    final current = [driver['currentGovernorate'], driver['currentCity']]
                        .where((v) => v != null && v.toString().trim().isNotEmpty).join(' - ');
                    final destination = (driver['destination'] ?? '').toString().trim();
                    if (vehicle.isEmpty && current.isEmpty && destination.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(color: const Color(0xFF172B40), borderRadius: BorderRadius.circular(12)),
                        child: Wrap(
                          alignment: WrapAlignment.spaceAround,
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            if (vehicle.isNotEmpty) _compactProfileMeta(Icons.local_shipping, vehicle),
                            if (current.isNotEmpty) _compactProfileMeta(Icons.place, current),
                            if (destination.isNotEmpty) _compactProfileMeta(Icons.flag, destination),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance.collection('cargo')
                      .where('ownerId', isEqualTo: widget.user.uid).snapshots(),
                  builder: (context, cargoSnapshot) {
                    if (cargoSnapshot.hasError) {
                      return const Text('نەتوانرا پۆستەکان بخوێندرێنەوە.', style: TextStyle(color: Colors.white70));
                    }
                    if (!cargoSnapshot.hasData) {
                      return const Center(child: CircularProgressIndicator(color: Color(0xFFFF8500)));
                    }
                    final posts = cargoSnapshot.data!.docs.toList()
                      ..sort((a, b) {
                        final av = a.data()['createdAt']; final bv = b.data()['createdAt'];
                        final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
                        final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
                        return bt.compareTo(at);
                      });
                    if (posts.isEmpty) {
                      return Card(
                        color: const Color(0xFF172B40),
                        child: Padding(
                          padding: const EdgeInsets.all(18),
                          child: Column(children: const [
                            Icon(Icons.inventory_2_outlined, color: Color(0xFFFFA52F), size: 30),
                            SizedBox(height: 8),
                            Text('هێشتا هیچ پۆستێکت نییە', style: TextStyle(color: Colors.white70)),
                          ]),
                        ),
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6, top: 2),
                          child: Text('پۆستەکانی من', style: TextStyle(color: Color(0xFFFFA52F), fontSize: 16, fontWeight: FontWeight.bold)),
                        ),
                        ...posts.asMap().entries.map((entry) {
                          final post = entry.value;
                          final cargo = post.data();
                          final kind = (cargo['kind'] ?? 'بار').toString();
                          final from = (cargo['from'] ?? '').toString();
                          final to = (cargo['to'] ?? '').toString();
                          final status = (cargo['status'] ?? 'بەردەست').toString();
                          final weight = (cargo['weight'] ?? '').toString().trim();
                          final vehicle = (cargo['vehicle'] ?? '').toString().trim();
                          final meta = [weight, vehicle].where((v) => v.isNotEmpty).join(' · ');
                          return Column(
                            children: [
                              InkWell(
                                onTap: () => Navigator.push(context, MaterialPageRoute(
                                  builder: (_) => CargoDetailsScreen(user: widget.user, cargoId: post.id, cargo: cargo))),
                                borderRadius: BorderRadius.circular(9),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.inventory_2_outlined, color: Color(0xFFFFA52F), size: 20),
                                      const SizedBox(width: 9),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Row(children: [
                                              Expanded(child: Text(kind, maxLines: 1, overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13))),
                                              const SizedBox(width: 6),
                                              Text(status, style: const TextStyle(color: Color(0xFFFFB45C), fontSize: 10)),
                                            ]),
                                            const SizedBox(height: 2),
                                            Text('$from ← $to', maxLines: 1, overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                            if (meta.isNotEmpty)
                                              Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(color: Colors.white54, fontSize: 10)),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      const Icon(Icons.chevron_right, color: Color(0xFFFFA52F), size: 19),
                                      IconButton(
                                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                        padding: EdgeInsets.zero,
                                        tooltip: 'سڕینەوەی پۆست',
                                        icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                                        onPressed: () async {
                                          final ok = await showDialog<bool>(
                                            context: context,
                                            builder: (dialogContext) => AlertDialog(
                                              title: const Text('سڕینەوەی پۆست'),
                                              content: const Text('دڵنیایت دەتەوێت ئەم پۆستە بسڕیتەوە؟'),
                                              actions: [
                                                TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('نەخێر')),
                                                FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('بەڵێ، بیسڕەوە')),
                                              ],
                                            ),
                                          );
                                          if (ok == true) {
                                            try {
                                              await FirebaseFirestore.instance.collection('cargo').doc(post.id).delete();
                                              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                                const SnackBar(content: Text('پۆستەکە سڕایەوە.')));
                                            } on FirebaseException catch (e) {
                                              if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(content: Text(e.message ?? e.code)));
                                            }
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (entry.key != posts.length - 1)
                                const Divider(height: 1, color: Color(0xFF263B55)),
                            ],
                          );
                        }),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),
                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance.collectionGroup('requests')
                      .where('driverId', isEqualTo: widget.user.uid).snapshots(),
                  builder: (context, requestSnapshot) {
                    if (requestSnapshot.hasError || !requestSnapshot.hasData || requestSnapshot.data!.docs.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    final requests = requestSnapshot.data!.docs.toList()
                      ..sort((a, b) {
                        final av = a.data()['createdAt']; final bv = b.data()['createdAt'];
                        final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
                        final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
                        return bt.compareTo(at);
                      });
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const Padding(
                        padding: EdgeInsets.only(bottom: 10),
                        child: Text('داواکارییەکانی من', style: TextStyle(color: Color(0xFFFFA52F), fontSize: 18, fontWeight: FontWeight.bold)),
                      ),
                      ...requests.map((request) {
                        final item = request.data();
                        return Card(
                          color: const Color(0xFF172B40),
                          margin: const EdgeInsets.only(bottom: 9),
                          child: ListTile(
                            leading: const CircleAvatar(backgroundColor: Color(0xFFFF8500),
                              child: Icon(Icons.local_shipping_outlined, color: Colors.white)),
                            title: Text((item['cargoTitle'] ?? 'داواکاریی بار').toString(),
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            subtitle: Text(
                              '${(item['cargoFrom'] ?? '').toString()}  ←  ${(item['cargoTo'] ?? '').toString()}\nدۆخ: ${(item['status'] ?? 'pending').toString()}',
                              style: const TextStyle(color: Colors.white70),
                            ),
                            isThreeLine: true,
                          ),
                        );
                      }),
                    ]);
                  },
                ),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _compactProfileMeta(IconData icon, String value) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, color: const Color(0xFFFFA52F), size: 15),
      const SizedBox(width: 5),
      Text(value, style: const TextStyle(color: Colors.white70, fontSize: 11)),
    ],
  );

  Widget _profileInfoRow(IconData icon, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: const Color(0xFFFFA52F), size: 20),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text(label, style: const TextStyle(color: Colors.white60, fontSize: 12)),
        const SizedBox(height: 3),
        Text(value.isEmpty ? 'دیاری نەکراوە' : value, textAlign: TextAlign.right),
      ])),
    ]),
  );
}

class ProfileSettingsScreen extends StatefulWidget {
  const ProfileSettingsScreen({super.key, required this.user});
  final User user;
  @override
  State<ProfileSettingsScreen> createState() => _ProfileSettingsScreenState();
}

class _ProfileSettingsScreenState extends State<ProfileSettingsScreen> {
  final name = TextEditingController();
  final phone = TextEditingController();
  final company = TextEditingController();
  final location = TextEditingController();
  final bio = TextEditingController();
  final currentPassword = TextEditingController();
  final newPassword = TextEditingController();
  bool showPhone = false;
  bool loading = true;
  bool saving = false;
  bool initialized = false;
  String? error;

  @override
  void dispose() {
    name.dispose(); phone.dispose(); company.dispose(); location.dispose(); bio.dispose();
    currentPassword.dispose(); newPassword.dispose(); super.dispose();
  }

  String _emailForUsername(String value) {
    final normalized = value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final encoded = base64Url.encode(utf8.encode(normalized)).replaceAll('=', '');
    return 'u$encoded@garage-c1f24.firebaseapp.com';
  }

  Future<void> _save() async {
    final newName = name.text.trim();
    final oldName = (name.text.trim());
    if (newName.runes.length < 3 || newName.contains('@')) {
      setState(() => error = 'ناوی بەکارهێنەر لانیکەم ٣ پیت بێت و @ تێدا نەبێت.');
      return;
    }
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final doc = FirebaseFirestore.instance.collection('users').doc(user.uid);
    setState(() { saving = true; error = null; });
    try {
      final existing = await doc.get();
      final oldData = existing.data() ?? <String, dynamic>{};
      final oldUsername = (oldData['username'] ?? oldData['name'] ?? '').toString().trim();
      final usernameChanged = newName.toLowerCase() != oldUsername.toLowerCase();
      final passwordChanged = newPassword.text.isNotEmpty;
      if ((usernameChanged || passwordChanged) && currentPassword.text.isEmpty) {
        throw FirebaseAuthException(code: 'requires-recent-login', message: 'بۆ گۆڕینی ناو یان وشەی نهێنی، وشەی نهێنی ئێستات بنووسە.');
      }
      if (usernameChanged || passwordChanged) {
        final credential = EmailAuthProvider.credential(
          email: user.email ?? _emailForUsername(oldUsername),
          password: currentPassword.text,
        );
        await user.reauthenticateWithCredential(credential);
      }
      if (usernameChanged) {
        await user.updateEmail(_emailForUsername(newName));
      }
      if (passwordChanged) {
        if (newPassword.text.length < 6) throw FirebaseAuthException(code: 'weak-password', message: 'وشەی نهێنی نوێ لانیکەم ٦ پیت بێت.');
        await user.updatePassword(newPassword.text);
      }
      await doc.set({
        'name': newName,
        'username': newName,
        'phone': phone.text.trim(),
        'businessName': company.text.trim(),
        'profileLocation': location.text.trim(),
        'bio': bio.text.trim(),
        'showProfilePhone': showPhone,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (!mounted) return;
      currentPassword.clear(); newPassword.clear();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ڕێکخستنەکانی پرۆفایل پاشەکەوت کران.')));
      Navigator.pop(context);
    } on FirebaseAuthException catch (e) {
      if (mounted) setState(() => error = e.code == 'email-already-in-use'
          ? 'ئەم ناوی بەکارهێنەرە پێشتر هەیە؛ ناوێکی تر هەڵبژێرە.'
          : e.code == 'wrong-password' || e.code == 'invalid-credential'
              ? 'وشەی نهێنی ئێستا هەڵەیە.'
              : e.message ?? e.code);
    } on FirebaseException catch (e) {
      if (mounted) setState(() => error = e.message ?? e.code);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _field(String label, TextEditingController controller, {String? hint, int lines = 1, TextInputType? keyboard}) =>
    Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(controller: controller, textAlign: TextAlign.right, minLines: lines, maxLines: lines,
        keyboardType: keyboard, decoration: InputDecoration(labelText: label, hintText: hint)),
    );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('ڕێکخستنەکانی پرۆفایل')),
    body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('users').doc(widget.user.uid).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasData && !initialized) {
          final data = snapshot.data!.data() ?? <String, dynamic>{};
          name.text = (data['username'] ?? data['name'] ?? '').toString();
          phone.text = (data['phone'] ?? widget.user.phoneNumber ?? '').toString();
          company.text = (data['businessName'] ?? '').toString();
          location.text = (data['profileLocation'] ?? '').toString().trim().isNotEmpty
              ? data['profileLocation'].toString()
              : [data['governorate'], data['city']]
                  .where((value) => value != null && value.toString().trim().isNotEmpty)
                  .join(' - ');
          bio.text = (data['bio'] ?? '').toString();
          showPhone = data['showProfilePhone'] == true;
          initialized = true; loading = false;
        }
        if (loading) return const Center(child: CircularProgressIndicator());
        return ListView(padding: const EdgeInsets.all(18), children: [
          const Text('زانیارییەکانی هەژمار', textAlign: TextAlign.right,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFFFFA52F))),
          const SizedBox(height: 14),
          _field('ناوی بەکارهێنەر', name, hint: 'ناوی نوێی بەکارهێنەر'),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: TextFormField(
              controller: phone,
              enabled: true,
              readOnly: false,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.telephoneNumber],
              textAlign: TextAlign.right,
              decoration: const InputDecoration(
                labelText: 'ژمارەی تەلەفۆن',
                hintText: '+9647XXXXXXXXX',
                prefixIcon: Icon(Icons.phone_android),
                helperText: 'ژمارەی تەلەفۆنەکەت لێرە بنووسە.',
              ),
            ),
          ),
          _field('ناوی کۆمپانیا / کارگە / عەلوە', company),
          _field('شوێنی تۆ / شار و پارێزگا', location),
          _field('بایۆ / دەربارەی خۆت', bio, lines: 3),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('پیشاندانی ژمارەی تەلەفۆن لە پرۆفایل'),
            subtitle: const Text('کاتێک چالاک بێت، کەسانی تر ژمارەکەت دەبینن.'),
            value: showPhone, activeColor: const Color(0xFFFF8500),
            onChanged: (v) => setState(() => showPhone = v),
          ),
          const Divider(height: 30),
          const Text('گۆڕینی وشەی نهێنی', textAlign: TextAlign.right,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFFFFA52F))),
          const SizedBox(height: 8),
          _field('وشەی نهێنی ئێستا (بۆ پاراستنی هەژمار)', currentPassword, lines: 1),
          _field('وشەی نهێنی نوێ', newPassword, hint: 'لانیکەم ٦ پیت'),
          if (error != null) Padding(padding: const EdgeInsets.only(bottom: 12),
            child: Text(error!, textAlign: TextAlign.right, style: const TextStyle(color: Colors.redAccent))),
          FilledButton.icon(
            onPressed: saving ? null : _save,
            icon: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.save),
            label: Text(saving ? 'پاشەکەوت دەکرێت...' : 'پاشەکەوتکردنی گۆڕانکارییەکان'),
          ),
        ]);
      },
    ),
  );
}

class IraqPlace {
  final String governorate;
  final String city;
  final double lat;
  final double lng;
  const IraqPlace(this.governorate, this.city, this.lat, this.lng);
}

const iraqPlaces = <IraqPlace>[
  IraqPlace('سلێمانی','ناوەندی سلێمانی',35.561,45.430),
  IraqPlace('سلێمانی','چەمچەماڵ',35.535,44.835),
  IraqPlace('سلێمانی','ڕانیە',36.255,44.883),
  IraqPlace('سلێمانی','پێنجوێن',35.618,45.950),
  IraqPlace('سلێمانی','قەڵادزێ',36.185,45.100),
  IraqPlace('سلێمانی','دوکان',35.930,44.960),
  IraqPlace('سلێمانی','ماوەت',35.880,45.430),
  IraqPlace('سلێمانی','شارباژێڕ',35.650,45.550),
  IraqPlace('سلێمانی','کەلار',34.627,45.323),
  IraqPlace('سلێمانی','خانەقین',34.348,45.387),
  IraqPlace('هەولێر','ناوەندی هەولێر',36.191,44.009),
  IraqPlace('هەولێر','کۆیە',36.083,44.628),
  IraqPlace('هەولێر','شەقڵاوە',36.404,44.325),
  IraqPlace('هەولێر','سۆران',36.653,44.544),
  IraqPlace('هەولێر','ڕەواندز',36.613,44.523),
  IraqPlace('هەولێر','مێرگەسۆر',36.835,44.318),
  IraqPlace('دهۆک','ناوەندی دهۆک',36.867,42.950),
  IraqPlace('دهۆک','زاخۆ',37.145,42.687),
  IraqPlace('دهۆک','ئاکرێ',36.741,43.895),
  IraqPlace('دهۆک','ئامێدی',37.092,43.487),
  IraqPlace('دهۆک','سێمێل',36.862,42.850),
  IraqPlace('هەڵەبجە','ناوەندی هەڵەبجە',35.177,45.987),
  IraqPlace('کەرکووک','ناوەندی کەرکووک',35.468,44.392),
  IraqPlace('کەرکووک','حەویجە',35.326,43.772),
  IraqPlace('کەرکووک','داقوق',35.117,44.225),
  IraqPlace('بەغدا','ناوەندی بەغدا',33.315,44.366),
  IraqPlace('بەغدا','ئەبوغورەیب',33.305,44.185),
  IraqPlace('بەغدا','مەحمودیە',33.052,44.365),
  IraqPlace('بەسرە','ناوەندی بەسرە',30.508,47.780),
  IraqPlace('بەسرە','زوبەیر',30.390,47.708),
  IraqPlace('بەسرە','فەو',29.974,48.474),
  IraqPlace('نەجەف','ناوەندی نەجەف',32.000,44.335),
  IraqPlace('کەربەلا','ناوەندی کەربەلا',32.616,44.024),
  IraqPlace('مووسڵ','ناوەندی مووسڵ',36.340,43.130),
  IraqPlace('نینەوا','تەلەعفەر',36.376,42.449),
  IraqPlace('نینەوا','سەنجار',36.320,41.875),
  IraqPlace('ئەنبار','ڕەمادی',33.425,43.300),
  IraqPlace('ئەنبار','فەللوجە',33.353,43.780),
  IraqPlace('ئەنبار','قائیم',34.380,41.000),
  IraqPlace('دیالە','بەعقوبە',33.747,44.643),
  IraqPlace('دیالە','خانەقین',34.348,45.387),
  IraqPlace('سەلاحەدین','تکریت',34.615,43.679),
  IraqPlace('سەلاحەدین','سامەڕا',34.195,43.875),
  IraqPlace('میسان','عەمارە',31.835,47.145),
  IraqPlace('زیقار','ناسیریە',31.057,46.257),  IraqPlace('قادیسیە','دیوانیە',31.992,44.925),
  IraqPlace('موسەننا','سەماوە',31.318,45.280),
  IraqPlace('واست','کوت',32.512,45.818),
  IraqPlace('بابڵ','حیللە',32.481,44.432),
];

class CargoLocationPicker extends StatefulWidget {
  const CargoLocationPicker({super.key, this.initial, this.title = 'دیاریکردنی شوێن'});
  final IraqPlace? initial;
  final String title;
  @override
  State<CargoLocationPicker> createState() => _CargoLocationPickerState();
}

class _CargoLocationPickerState extends State<CargoLocationPicker> {
  late IraqPlace selected;
  late final MapController controller;
  LatLng? tapped;
  bool locating = false;
  String? locationError;

  @override
  void initState() {
    super.initState();
    selected = widget.initial ?? iraqPlaces.first;
    controller = MapController();
  }

  IraqPlace _nearestPlace(LatLng point) {
    final distance = Distance();
    return iraqPlaces.reduce((a, b) {
      final da = distance.as(LengthUnit.Kilometer, point, LatLng(a.lat, a.lng));
      final db = distance.as(LengthUnit.Kilometer, point, LatLng(b.lat, b.lng));
      return da <= db ? a : b;
    });
  }

  void _selectMapPoint(LatLng point) {
    setState(() {
      tapped = point;
      selected = _nearestPlace(point);
    });
  }

  Future<void> useCurrentLocation() async {
    setState(() { locating = true; locationError = null; });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw Exception('GPS ـی مۆبایل چالاک نییە؛ تکایە چالاکی بکە.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        throw Exception('مۆڵەتی شوێنپێدان ڕێگەپێبدە لە ڕێکخستنەکانی مۆبایل.');
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      if (!mounted) return;
      final point = LatLng(position.latitude, position.longitude);
      setState(() { tapped = point; selected = _nearestPlace(point); });
      controller.move(point, 16);
    } catch (e) {
      if (mounted) setState(() => locationError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => locating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final governorates = iraqPlaces.map((p) => p.governorate).toSet().toList();
    final cities = iraqPlaces.where((p) => p.governorate == selected.governorate).toList();
    final point = tapped ?? LatLng(selected.lat, selected.lng);
    return Scaffold(
      backgroundColor: const Color(0xFF071321),
      appBar: AppBar(title: Text(widget.title)),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: Column(children: [
          DropdownButtonFormField<String>(
            value: selected.governorate,
            decoration: const InputDecoration(labelText: 'پارێزگا / شارستان'),
            items: governorates.map((g) => DropdownMenuItem(value: g, child: Text(g))).toList(),
            onChanged: (v) {
              if (v == null) return;
              final first = iraqPlaces.firstWhere((p) => p.governorate == v);
              setState(() { selected = first; tapped = null; });
              controller.move(LatLng(first.lat, first.lng), 10);
            },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<IraqPlace>(
            value: selected,
            decoration: const InputDecoration(labelText: 'شار / شارۆچکە'),
            items: cities.map((p) => DropdownMenuItem(value: p, child: Text(p.city))).toList(),
            onChanged: (v) {
              if (v == null) return;
              setState(() { selected = v; tapped = null; });
              controller.move(LatLng(v.lat, v.lng), 13);
            },
          ),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: locating ? null : useCurrentLocation,
            icon: locating ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.my_location),
            label: Text(locating ? 'شوێنەکەت دەدۆزرێتەوە...' : 'دیاریکردنی شوێنی ئێستام بە GPS'),
          )),
          if (locationError != null) Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(locationError!, style: const TextStyle(color: Colors.redAccent)),
          ),
          const Text('یان لەسەر نەخشە کلیک بکە بۆ دیاریکردنی وردی شوێن.', style: TextStyle(color: Colors.white70)),
        ])),
        Expanded(child: FlutterMap(
          mapController: controller,
          options: MapOptions(initialCenter: point, initialZoom: 7, onTap: (tap, latlng) => _selectMapPoint(latlng)),
          children: [
            garageMapTileLayer(),
            MarkerLayer(markers: [Marker(point: point, width: 48, height: 52, child: const Icon(Icons.location_pin, color: Color(0xFFFF8500), size: 44))]),
            const RichAttributionWidget(attributions: [TextSourceAttribution('© Mapbox'), TextSourceAttribution('© OpenStreetMap contributors')]),
          ],
        )),
        Padding(padding: const EdgeInsets.all(14), child: SizedBox(width: double.infinity, child: FilledButton.icon(
          onPressed: () => Navigator.pop(context, IraqPlace(selected.governorate, selected.city, point.latitude, point.longitude)),
          icon: const Icon(Icons.check_circle_outline), label: const Text('پشتڕاستکردنەوەی شوێن'),
        ))),
      ]),
    );
  }
}

IconData _vehicleIcon(String vehicle) {
  if (vehicle.contains('پیکاپ')) return Icons.directions_car;
  if (vehicle.contains('تەخت')) return Icons.local_shipping;
  if (vehicle.contains('قورس')) return Icons.inventory_2;
  if (vehicle.contains('ساردکەرەوە')) return Icons.ac_unit;
  if (vehicle.contains('چادر')) return Icons.airport_shuttle;
  if (vehicle.contains('١٨')) return Icons.local_shipping;
  if (vehicle.contains('١٠')) return Icons.local_shipping_outlined;
  if (vehicle.contains('٦')) return Icons.directions_bus;
  if (vehicle.contains('٢')) return Icons.airport_shuttle;
  return Icons.local_shipping;
}

class AddRoleChoiceScreen extends StatefulWidget {
  const AddRoleChoiceScreen({super.key, required this.user});
  final User user;

  @override
  State<AddRoleChoiceScreen> createState() => _AddRoleChoiceScreenState();
}

class _AddRoleChoiceScreenState extends State<AddRoleChoiceScreen> {
  bool saving = false;
  String? error;

  Future<void> chooseRole(String role) async {
    if (saving) return;
    setState(() { saving = true; error = null; });
    try {
      await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).set({
        'role': role,
        'roleSelectedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(
        builder: (_) => role == 'driver'
            ? DriverRegistrationScreen(user: widget.user)
            : const AddCargoScreen(),
      ));
    } on FirebaseException catch (e) {
      if (mounted) setState(() { error = e.message ?? e.code; saving = false; });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('زیادکردن')),
    body: Padding(
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('تۆ کێیت؟', textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontSize: 25, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('تکایە جۆری بەکارهێنانت هەڵبژێرە.',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 28),
          _choiceCard(
            icon: Icons.inventory_2_rounded,
            title: 'خاوەنی بارم',
            subtitle: 'دەمەوێت بار زیاد بکەم',
            onTap: () => chooseRole('owner'),
          ),
          const SizedBox(height: 14),
          _choiceCard(
            icon: Icons.precision_manufacturing_rounded,
            title: 'خاوەنی ئامێری قورسم',
            subtitle: 'دەمەوێت ئامێری قورسم بۆ کرێ دابنێم',
            onTap: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => const AddHeavyEquipmentScreen(),
            )),
          ),
          const SizedBox(height: 14),
          _choiceCard(
            icon: Icons.local_shipping_rounded,
            title: 'شۆفێرم',
            subtitle: 'دەمەوێت وەک شۆفێر تۆمار بم و شوێنم دیاری بکەم',
            onTap: () => chooseRole('driver'),
          ),
          if (saving) ...[
            const SizedBox(height: 18),
            const Center(child: CircularProgressIndicator(color: Color(0xFFFF8500))),
          ],
          if (error != null) ...[
            const SizedBox(height: 12),
            Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.red)),
          ],
        ],
      ),
    ),
  );

  Widget _choiceCard({required IconData icon, required String title,
    required String subtitle, required VoidCallback onTap}) => InkWell(
      onTap: saving ? null : onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: const Color(0xFF1B2A3D),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFFF8500), width: 1.2),
        ),
        child: Row(children: [
          Icon(icon, color: const Color(0xFFFF9500), size: 34),
          const SizedBox(width: 16),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(subtitle, style: const TextStyle(color: Colors.white70, fontSize: 13)),
          ])),
          const Icon(Icons.chevron_right, color: Colors.white70),
        ]),
      ),
    );
}

Widget _garagePhotoPicker({required XFile? photo, required VoidCallback onPick, required VoidCallback? onRemove, required String title}) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
    const SizedBox(height: 8),
    if (photo != null) FutureBuilder<List<int>>(future: photo.readAsBytes(), builder: (context, snapshot) => ClipRRect(borderRadius: BorderRadius.circular(14), child: snapshot.hasData ? Image.memory(Uint8List.fromList(snapshot.data!), height: 170, width: double.infinity, fit: BoxFit.cover) : Container(height: 100, color: const Color(0xFF17283B), alignment: Alignment.center, child: const CircularProgressIndicator(color: Color(0xFFFF8500)))))
    else Container(height: 100, decoration: BoxDecoration(color: const Color(0xFF17283B), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFF314257))), alignment: Alignment.center, child: const Icon(Icons.add_a_photo_outlined, color: Color(0xFFFFA12B), size: 34)),
    const SizedBox(height: 8),
    Row(children: [Expanded(child: OutlinedButton.icon(onPressed: onPick, icon: const Icon(Icons.photo_library_outlined), label: Text(photo == null ? 'هەڵبژاردنی وێنە' : 'گۆڕینی وێنە'))), if (onRemove != null) ...[const SizedBox(width: 8), IconButton(onPressed: onRemove, tooltip: 'سڕینەوەی وێنە', icon: const Icon(Icons.delete_outline, color: Colors.redAccent))]]),
  ],
);

class AddCargoScreen extends StatefulWidget {
  const AddCargoScreen({super.key});

  @override
  State<AddCargoScreen> createState() => _AddCargoScreenState();
}

class _AddCargoScreenState extends State<AddCargoScreen> {
  final from = TextEditingController();
  final to = TextEditingController();
  final notes = TextEditingController();
  final phone = TextEditingController(text: FirebaseAuth.instance.currentUser?.phoneNumber ?? '');
  String vehicle = 'بارهەڵگری ١٠ تەن';
  bool showPhone = false;
  XFile? selectedPhoto;
  IraqPlace? fromPlace;
  IraqPlace? toPlace;
  bool saving = false;
  String? error;

  static const vehicles = [
    'پیکاپ', 'تریلەی تەخت', 'تریلەی بارە قورسەکان', 'تریلەی ساردکەرەوە',
    'تریلەی چادر', 'بارهەڵگری ١٨ تەن', 'بارهەڵگری ١٠ تەن',
    'بارهەڵگری ٦ تەن', 'بارهەڵگری ٢ تەن',
  ];

  Future<void> save() async {
    if ([from, to, phone].any((c) => c.text.trim().isEmpty)) {
      setState(() => error = 'شوێنی بار، شوێنی گەیشتن و ژمارەی تەلەفۆن پڕ بکەرەوە');
      return;
    }
    setState(() { saving = true; error = null; });
    try {
      final user = FirebaseAuth.instance.currentUser!;
      final profile = await FirebaseFirestore.instance.collection('users').doc(user.uid).get();
      final uploadedPhotoUrl = selectedPhoto == null ? '' : await uploadGarageImage(selectedPhoto!, folder: 'cargo');
      await FirebaseFirestore.instance.collection('cargo').add({
        'ownerId': user.uid,
        'ownerName': profile.data()?['name'] ?? '',
        'ownerPhotoUrl': profile.data()?['photoUrl'] ?? '',
        'phone': phone.text.trim(),
        'showPhone': showPhone,
        'from': fromPlace == null ? from.text.trim() : '${fromPlace!.governorate} - ${fromPlace!.city}',
        'to': toPlace == null ? to.text.trim() : '${toPlace!.governorate} - ${toPlace!.city}',
        if (fromPlace != null) 'fromLocation': {'governorate': fromPlace!.governorate, 'city': fromPlace!.city, 'latitude': fromPlace!.lat, 'longitude': fromPlace!.lng},
        if (toPlace != null) 'toLocation': {'governorate': toPlace!.governorate, 'city': toPlace!.city, 'latitude': toPlace!.lat, 'longitude': toPlace!.lng},
        'kind': vehicle,
        'vehicle': vehicle,
        'notes': notes.text.trim(),
        'photoUrl': uploadedPhotoUrl,
        'status': 'بەردەست',
        'createdAt': FieldValue.serverTimestamp(),
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseException catch (e) {
      if (mounted) setState(() => error = e.message ?? e.code);
    } catch (e) {
      if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _locationField({required String title, required TextEditingController controller, required IraqPlace? selected, required ValueChanged<IraqPlace> onSelect}) => InkWell(
    onTap: () async {
      final result = await Navigator.push<IraqPlace>(context, MaterialPageRoute(builder: (_) => CargoLocationPicker(initial: selected)));
      if (result != null) onSelect(result);
    },
    child: InputDecorator(
      decoration: InputDecoration(labelText: title, prefixIcon: const Icon(Icons.location_on_outlined), suffixIcon: const Icon(Icons.map_outlined)),
      child: Text(controller.text.isEmpty ? 'شار و شارۆچکە هەڵبژێرە' : controller.text, style: TextStyle(color: controller.text.isEmpty ? Colors.white54 : Colors.white)),
    ),
  );

  @override
  void dispose() {
    for (final c in [from, to, notes, phone]) { c.dispose(); }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('زیادکردنی بار')),
        body: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            _locationField(title: 'شوێنی بار (لە)', controller: from, selected: fromPlace, onSelect: (v) => setState(() { fromPlace = v; from.text = '${v.governorate} - ${v.city}'; })),
            const SizedBox(height: 12),
            _locationField(title: 'شوێنی گەیشتن (بۆ)', controller: to, selected: toPlace, onSelect: (v) => setState(() { toPlace = v; to.text = '${v.governorate} - ${v.city}'; })),
            _garagePhotoPicker(photo: selectedPhoto, onPick: () async { final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 82, maxWidth: 1800); if (picked != null && mounted) setState(() => selectedPhoto = picked); }, onRemove: selectedPhoto == null ? null : () => setState(() => selectedPhoto = null), title: 'وێنەی بار (ئارەزوومەندانە)'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: vehicle,
              decoration: const InputDecoration(labelText: 'جۆری بارهەڵگر', border: OutlineInputBorder()),
              items: vehicles.map((v) => DropdownMenuItem(
                value: v,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(_vehicleIcon(v), size: 22, color: const Color(0xFFFFA12B)),
                  const SizedBox(width: 10),
                  Flexible(child: Text(v)),
                ]),
              )).toList(),
              onChanged: (v) => setState(() => vehicle = v ?? vehicle),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'ژمارەی تەلەفۆن',
                hintText: '+9647XXXXXXXXX',
                prefixIcon: Icon(Icons.phone_outlined),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(controller: notes, maxLines: 3, decoration: const InputDecoration(labelText: 'تێبینی (ئارەزوومەندانە)', border: OutlineInputBorder())),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('ژمارەی مۆبایلم پیشان بدرێت', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
              value: showPhone,
              onChanged: (v) => setState(() => showPhone = v),
            ),
            if (error != null) Text(error!, style: const TextStyle(color: Colors.red)),
            const SizedBox(height: 12),
            FilledButton(onPressed: saving ? null : save, child: saving ? const CircularProgressIndicator() : const Text('تۆمارکردنی بار')),
          ],
        ),
      );
}


class GarageSellCategoryScreen extends StatelessWidget {
  const GarageSellCategoryScreen({super.key, required this.arabic});
  final bool arabic;

  static const categories = <Map<String, dynamic>>[
    {'key': 'agriculture', 'ku': 'ئامێری کشتوکاڵ', 'ar': 'المعدات الزراعية', 'icon': Icons.agriculture_rounded},
    {'key': 'construction', 'ku': 'ئامێری بیناسازی', 'ar': 'معدات البناء', 'icon': Icons.construction_rounded},
    {'key': 'trucks', 'ku': 'بارهەڵگر', 'ar': 'الشاحنات', 'icon': Icons.local_shipping_rounded},
    {'key': 'cars', 'ku': 'سەیارە', 'ar': 'السيارات', 'icon': Icons.directions_car_filled_rounded},
    {'key': 'spare_parts', 'ku': 'کەلوپەلی یەدەگ', 'ar': 'قطع الغيار', 'icon': Icons.build_circle_rounded},
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    appBar: AppBar(
      title: Text(arabic ? 'اختر القسم' : 'بەشەکە هەڵبژێرە'),
      backgroundColor: const Color(0xFF0B1B2D),
    ),
    body: ListView.separated(
      padding: const EdgeInsets.all(18),
      itemCount: categories.length,
      separatorBuilder: (_, __) => const SizedBox(height: 11),
      itemBuilder: (context, index) {
        final item = categories[index];
        final title = (arabic ? item['ar'] : item['ku']) as String;
        return Material(
          color: const Color(0xFF142338),
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => Navigator.push(context, MaterialPageRoute(
              builder: (_) => GarageEquipmentTypeScreen(
                arabic: arabic,
                categoryKey: item['key'] as String,
                categoryTitle: title,
              ),
            )),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 19),
              child: Row(
                children: [
                  const Icon(Icons.arrow_back_ios_new_rounded, color: Color(0xFFFF9828), size: 17),
                  const Spacer(),
                  Text(title, textAlign: TextAlign.right,
                    style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
                  const SizedBox(width: 14),
                  Container(
                    width: 46, height: 46,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF9828).withOpacity(.13),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(item['icon'] as IconData, color: const Color(0xFFFFA12B), size: 25),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

class GarageEquipmentTypeScreen extends StatelessWidget {
  const GarageEquipmentTypeScreen({
    super.key,
    required this.arabic,
    required this.categoryKey,
    required this.categoryTitle,
  });

  final bool arabic;
  final String categoryKey;
  final String categoryTitle;

  static const Map<String, List<List<String>>> equipmentOptions = {
    'agriculture': [
      ['تراکتۆر', 'جرار'],
      ['کەمباین', 'حصادة'],
      ['دروێنەر', 'آلة حصاد'],
      ['ئامێری چاندن', 'آلة زراعة'],
      ['ڕۆتافیتەر', 'عزّاقة دوارة'],
      ['ڕەشەکەر / ڕۆشاش', 'مرشّة زراعية'],
      ['تریلەی کشتوکاڵ', 'مقطورة زراعية'],
      ['ئامێری ئاودێری', 'معدات ري'],
    ],
    'construction': [
      ['حەفارە', 'حفارة'],
      ['شۆفڵ / لۆدەر', 'شفل / لودر'],
      ['بلدۆزەر', 'بلدوزر'],
      ['گریدەر', 'كريدر'],
      ['ڕۆڵەر', 'مدحلة'],
      ['کرێنی بەرزکردنەوە', 'رافعة'],
      ['لیفتراک', 'رافعة شوكية'],
      ['ئامێری کۆڵان', 'ماكينة شق الطرق'],
      ['پەمپی کۆنکرێت', 'مضخة خرسانة'],
      ['میکسر کۆنکرێت', 'خلاطة خرسانة'],
    ],
    'trucks': [
      ['بارهەڵگری ٢ تۆن', 'شاحنة ٢ طن'],
      ['بارهەڵگری ٦ تۆن', 'شاحنة ٦ طن'],
      ['بارهەڵگری ١٠ تۆن', 'شاحنة ١٠ طن'],
      ['بارهەڵگری ١٨ تۆن', 'شاحنة ١٨ طن'],
      ['ترێلەی تەخت', 'مقطورة مسطحة'],
      ['ترێلەی ساردکەرەوە', 'مقطورة مبردة'],
      ['ترێلەی چادر', 'مقطورة ستائرية'],
      ['پیکاپ', 'بيك أب'],
    ],
    'cars': [
      ['سەیارەی سواری', 'سيارة صالون'],
      ['SUV', 'سيارة دفع رباعي'],
      ['پیکاپ', 'بيك أب'],
      ['ڤان', 'فان'],
      ['مینی‌باس', 'ميني باص'],
      ['ماتۆڕ', 'دراجة نارية'],
    ],
    'spare_parts': [
      ['ماتۆڕ', 'محرك'],
      ['گیربۆکس', 'علبة تروس'],
      ['سیستەمی بریک', 'نظام الفرامل'],
      ['تایەر و ویل', 'إطارات وجنوط'],
      ['باتری', 'بطارية'],
      ['فلتەر', 'فلتر'],
      ['پارچەی کارەبایی', 'قطع كهربائية'],
      ['پارچەی جەستەی سەیارە', 'قطع هيكل السيارة'],
    ],
  };

  @override
  Widget build(BuildContext context) {
    final options = equipmentOptions[categoryKey] ?? const <List<String>>[];
    return Scaffold(
      backgroundColor: const Color(0xFF071321),
      appBar: AppBar(
        title: Text(arabic ? 'اختر النوع' : 'جۆری ئامێر هەڵبژێرە'),
        backgroundColor: const Color(0xFF0B1B2D),
      ),
      body: ListView.separated(
        padding: const EdgeInsets.all(18),
        itemCount: options.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final option = options[index];
          final name = option[arabic ? 1 : 0];
          return Material(
            color: const Color(0xFF142338),
            borderRadius: BorderRadius.circular(15),
            child: InkWell(
              borderRadius: BorderRadius.circular(15),
              onTap: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => AddHeavyEquipmentScreen(
                  categoryKey: categoryKey,
                  categoryTitle: categoryTitle,
                  equipmentType: name,
                  arabic: arabic,
                ),
              )),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
                child: Row(
                  children: [
                    const Icon(Icons.chevron_left_rounded, color: Color(0xFFFF9828), size: 25),
                    const Spacer(),
                    Flexible(
                      child: Text(name, textAlign: TextAlign.right,
                        style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
                    ),
                    const SizedBox(width: 13),
                    Container(
                      width: 42, height: 42,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF9828).withOpacity(.13),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.category_rounded, color: Color(0xFFFFA12B)),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class AddHeavyEquipmentScreen extends StatefulWidget {
  const AddHeavyEquipmentScreen({
    super.key,
    this.categoryKey = 'construction',
    this.categoryTitle = 'ئامێری بیناسازی',
    this.equipmentType = 'حەفارە',
    this.arabic = false,
  });
  final String categoryKey;
  final String categoryTitle;
  final String equipmentType;
  final bool arabic;

  @override
  State<AddHeavyEquipmentScreen> createState() => _AddHeavyEquipmentScreenState();
}

class _AddHeavyEquipmentScreenState extends State<AddHeavyEquipmentScreen> {
  final location = TextEditingController();
  final phone = TextEditingController(text: FirebaseAuth.instance.currentUser?.phoneNumber ?? '');
  final notes = TextEditingController();
  final manufacturer = TextEditingController();
  final model = TextEditingController();
  final year = TextEditingController();
  final price = TextEditingController();
  IraqPlace? selectedLocation;
  late String equipment = widget.equipmentType;
  String condition = 'نوێ';
  String currency = 'USD';
  String? selectedManufacturer;
  bool saving = false;

  List<String> get manufacturerOptions {
    switch (widget.categoryKey) {
      case 'construction':
        return ['Caterpillar (CAT)', 'Komatsu', 'JCB', 'Volvo', 'Hitachi', 'Hyundai', 'Liebherr', 'Doosan', 'SANY', 'XCMG', 'دیاریکراوی تر'];
      case 'agriculture':
        return ['John Deere', 'New Holland', 'Massey Ferguson', 'Case IH', 'Kubota', 'Claas', 'Deutz-Fahr', 'دیاریکراوی تر'];
      case 'trucks':
        return ['Mercedes-Benz', 'Volvo', 'MAN', 'Scania', 'DAF', 'Iveco', 'Isuzu', 'Hino', 'دیاریکراوی تر'];
      case 'cars':
        return ['Toyota', 'Hyundai', 'Kia', 'Nissan', 'Mitsubishi', 'BMW', 'Mercedes-Benz', 'Chevrolet', 'دیاریکراوی تر'];
      case 'spare_parts':
        return ['Toyota', 'Bosch', 'Denso', 'Mann', 'Mahle', 'NGK', 'دیاریکراوی تر'];
      default:
        return ['دیاریکراوی تر'];
    }
  }
  XFile? selectedPhoto;
  String? error;

  List<String> get equipmentTypes =>
      GarageEquipmentTypeScreen.equipmentOptions[widget.categoryKey]
          ?.map((option) => option[widget.arabic ? 1 : 0]).toList() ??
      <String>[widget.equipmentType];

  Future<void> save() async {
    if (selectedLocation == null || location.text.trim().isEmpty || phone.text.trim().isEmpty) {
      setState(() => error = 'تکایە شوێنی ئامێر لەسەر نەخشە دیاری بکە و ژمارەی تەلەفۆن پڕ بکەرەوە');
      return;
    }
    setState(() { saving = true; error = null; });
    try {
      final user = FirebaseAuth.instance.currentUser!;
      final profile = await FirebaseFirestore.instance.collection('users').doc(user.uid).get();
      final uploadedPhotoUrl = selectedPhoto == null ? '' : await uploadGarageImage(selectedPhoto!, folder: 'heavy-equipment');
      final postRef = FirebaseFirestore.instance.collection('heavy_equipment').doc();
      await postRef.set({
        'ownerId': user.uid,
        'ownerName': profile.data()?['name'] ?? '',
        'ownerPhotoUrl': profile.data()?['photoUrl'] ?? '',
        'category': widget.categoryKey,
        'categoryTitle': widget.categoryTitle,
        'equipment': equipment,
        'manufacturer': selectedManufacturer == 'دیاریکراوی تر' || selectedManufacturer == null ? manufacturer.text.trim() : selectedManufacturer,
        'model': model.text.trim(),
        'year': year.text.trim(),
        'price': price.text.trim(),
        'currency': currency,
        'condition': condition,
        'location': location.text.trim(),
        'locationData': {
          'governorate': selectedLocation!.governorate,
          'city': selectedLocation!.city,
          'latitude': selectedLocation!.lat,
          'longitude': selectedLocation!.lng,
        },
        'latitude': selectedLocation!.lat,
        'longitude': selectedLocation!.lng,
        'phone': phone.text.trim(),
        'notes': notes.text.trim(),
        'photoUrl': uploadedPhotoUrl,
        'status': 'بەردەست',
        'createdAt': FieldValue.serverTimestamp(),
      });
      // Confirm the document is readable before leaving the form.
      final savedPost = await postRef.get();
      if (!savedPost.exists) {
        throw Exception('پۆستەکە لە داتابەیسدا پشتڕاست نەکرایەوە؛ تکایە دووبارە هەوڵ بدەرەوە.');
      }
      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('ئامێرەکە بە سەرکەوتوویی تۆمارکرا و پاشەکەوت کرا.')),
        );
      }
    } on FirebaseException catch (e) {
      if (mounted) setState(() => error = e.message ?? e.code);
    } catch (e) {
      if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    location.dispose();
    phone.dispose();
    notes.dispose();
    manufacturer.dispose();
    model.dispose();
    year.dispose();
    price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    appBar: AppBar(title: Text(widget.arabic ? 'إضافة ${widget.categoryTitle}' : 'زیادکردنی ${widget.categoryTitle}')),
    body: ListView(padding: const EdgeInsets.fromLTRB(18, 12, 18, 28), children: [
      Text(
        widget.arabic ? 'تفاصيل الإعلان' : 'وردەکاریی ئیعلان',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white, fontSize: 23, fontWeight: FontWeight.w900),
      ),
      const SizedBox(height: 7),
      Text(
        widget.arabic ? 'أدخل معلومات المعدة لعرضها للبيع' : 'زانیارییەکانی ئامێرەکە بنووسە بۆ دانانی بۆ فرۆشتن',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white60, fontSize: 13),
      ),
      const SizedBox(height: 22),
      Row(
        children: [
          _listingStep(3, widget.arabic ? 'المراجعة' : 'پێداچوونەوە', false),
          Expanded(child: Container(height: 3, color: const Color(0xFF34485E))),
          _listingStep(2, widget.arabic ? 'الصور' : 'وێنەکان', false),
          Expanded(child: Container(height: 3, color: const Color(0xFFFF8A00))),
          _listingStep(1, widget.arabic ? 'المعلومات' : 'زانیاری گشتی', true),
        ],
      ),
      const SizedBox(height: 22),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF0D2033),
          border: Border.all(color: const Color(0xFF29445E), width: 1.3),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
      DropdownButtonFormField<String>(
        value: equipment,
        decoration: InputDecoration(labelText: widget.arabic ? 'نوع المعدة' : 'جۆری ئامێر', border: const OutlineInputBorder()),
        items: equipmentTypes.map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
        onChanged: (v) => setState(() => equipment = v ?? equipment),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: selectedManufacturer,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: widget.arabic ? 'اختر الماركة' : 'مارکە هەڵبژێرە',
          prefixIcon: const Icon(Icons.factory_outlined),
          border: const OutlineInputBorder(),
        ),
        items: manufacturerOptions.map((brand) => DropdownMenuItem<String>(
          value: brand,
          child: Text(brand, overflow: TextOverflow.ellipsis),
        )).toList(),
        onChanged: (value) => setState(() => selectedManufacturer = value),
      ),
      if (selectedManufacturer == 'دیاریکراوی تر') ...[
        const SizedBox(height: 10),
        TextField(
          controller: manufacturer,
          decoration: InputDecoration(
            labelText: widget.arabic ? 'اكتب الماركة' : 'ناوی مارکەکە بنووسە',
            prefixIcon: const Icon(Icons.edit_outlined),
            border: const OutlineInputBorder(),
          ),
        ),
      ],
      const SizedBox(height: 12),
      TextField(
        controller: model,
        decoration: InputDecoration(
          labelText: widget.arabic ? 'الموديل' : 'مۆدێل',
          prefixIcon: const Icon(Icons.category_outlined),
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: year.text.isEmpty ? null : year.text,
        decoration: InputDecoration(
          labelText: widget.arabic ? 'سنة الصنع' : 'ساڵی بەرهەمهێنان',
          prefixIcon: const Icon(Icons.calendar_month_outlined),
          border: const OutlineInputBorder(),
        ),
        items: List.generate(48, (index) => (2027 - index).toString())
            .map((value) => DropdownMenuItem(value: value, child: Text(value))).toList(),
        onChanged: (value) => setState(() => year.text = value ?? ''),
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: TextField(
              controller: price,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: widget.arabic ? 'السعر' : 'نرخ',
                prefixIcon: const Icon(Icons.payments_outlined),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: DropdownButtonFormField<String>(
              value: currency,
              decoration: InputDecoration(
                labelText: widget.arabic ? 'العملة' : 'دراو',
                border: const OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'USD', child: Text('USD')),
                DropdownMenuItem(value: 'IQD', child: Text('IQD')),
              ],
              onChanged: (value) => setState(() => currency = value ?? currency),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: condition,
        decoration: InputDecoration(
          labelText: widget.arabic ? 'حالة المعدة' : 'دۆخی ئامێرەکە',
          prefixIcon: const Icon(Icons.info_outline),
          border: const OutlineInputBorder(),
        ),
        items: [
          DropdownMenuItem(value: 'نوێ', child: Text(widget.arabic ? 'جديد' : 'نوێ')),
          DropdownMenuItem(value: 'کاریکردووە', child: Text(widget.arabic ? 'مستعمل' : 'کاریکردووە')),
        ],
        onChanged: (v) => setState(() => condition = v ?? condition),
      ),
      const SizedBox(height: 12),
      _garagePhotoPicker(photo: selectedPhoto, onPick: () async { final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 82, maxWidth: 1800); if (picked != null && mounted) setState(() => selectedPhoto = picked); }, onRemove: selectedPhoto == null ? null : () => setState(() => selectedPhoto = null), title: 'وێنەی ئامێر (ئارەزوومەندانە)'),
      const SizedBox(height: 12),
      InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () async {
          final place = await Navigator.push<IraqPlace>(
            context,
            MaterialPageRoute(builder: (_) => CargoLocationPicker(
              initial: selectedLocation,
              title: 'شوێنی ئامێر دیاری بکە',
            )),
          );
          if (place != null && mounted) {
            setState(() {
              selectedLocation = place;
              location.text = '${place.governorate} - ${place.city}';
            });
          }
        },
        child: InputDecorator(
          decoration: const InputDecoration(
            labelText: 'شوێنی ئامێر (شار و قەزا)',
            prefixIcon: Icon(Icons.location_on_outlined),
            suffixIcon: Icon(Icons.map_outlined),
            border: OutlineInputBorder(),
          ),
          child: Text(
            location.text.isEmpty ? 'بە GPS یان بە دەست شوێن هەڵبژێرە' : location.text,
            style: TextStyle(color: location.text.isEmpty ? Colors.white54 : Colors.white),
          ),
        ),
      ),
      const SizedBox(height: 12),
      TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'ژمارەی تەلەفۆن', prefixIcon: Icon(Icons.phone_outlined), border: OutlineInputBorder())),
      const SizedBox(height: 12),
      TextField(controller: notes, maxLines: 3, decoration: const InputDecoration(labelText: 'تێبینی (ئارەزوومەندانە)', border: OutlineInputBorder())),
      if (error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(error!, style: const TextStyle(color: Colors.red))),
      const SizedBox(height: 14),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFFFF8A00),
          foregroundColor: const Color(0xFF071321),
          minimumSize: const Size.fromHeight(54),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
        ),
        onPressed: saving ? null : save,
        child: saving
            ? const CircularProgressIndicator()
            : Text(widget.arabic ? 'نشر الإعلان' : 'تۆمارکردنی ئامێر'),
      ),
          ],
        ),
      ),
    ]),
  );

  Widget _listingStep(int number, String label, bool active) => Column(
    children: [
      Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? const Color(0xFFFF8A00) : const Color(0xFF43566A),
          shape: BoxShape.circle,
        ),
        child: Text('$number', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
      ),
      const SizedBox(height: 5),
      Text(label, style: TextStyle(
        color: active ? const Color(0xFFFFA126) : Colors.white60,
        fontSize: 11,
        fontWeight: active ? FontWeight.bold : FontWeight.normal,
      )),
    ],
  );
}

class CargoDirectoryScreen extends StatefulWidget {
  const CargoDirectoryScreen({super.key, required this.currentUser});
  final User currentUser;
  @override
  State<CargoDirectoryScreen> createState() => _CargoDirectoryScreenState();
}

class _CargoDirectoryScreenState extends State<CargoDirectoryScreen> {
  String search = '';

  Widget _directoryMeta(IconData icon, String value) => Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(icon, color: Colors.white54, size: 16),
    const SizedBox(width: 5),
    Text(value, style: const TextStyle(color: Colors.white70, fontSize: 12)),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    body: SafeArea(child: Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('بارە بەردەستەکان', textAlign: TextAlign.right,
            style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          TextField(
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white),
            onChanged: (v) => setState(() => search = v.trim().toLowerCase()),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, color: Color(0xFFFF8500)),
              hintText: 'گەڕان بە شوێن، جۆری بار یان بارهەڵگر...',
              hintStyle: const TextStyle(color: Colors.white54),
              filled: true, fillColor: const Color(0xFF142338),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF314257))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFFF8500))),
            ),
          ),
        ]),
      ),
      Expanded(child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance.collection('cargo')
          .where('status', isEqualTo: 'بەردەست')
          .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(
            child: Text('نەتوانرا بارە بەردەستەکان بخوێندرێنەوە.', style: TextStyle(color: Colors.white70)),
          );
          if (!snapshot.hasData) return const Center(
            child: CircularProgressIndicator(color: Color(0xFFFF8500)),
          );
          final docs = snapshot.data!.docs.where((doc) {
            final d = doc.data();
            final text = '${d['from'] ?? ''} ${d['to'] ?? ''} ${d['kind'] ?? ''} ${d['vehicle'] ?? ''} ${d['weight'] ?? ''} ${d['ownerName'] ?? ''}'.toLowerCase();
            return text.contains(search);
          }).toList();
          docs.sort((a, b) {
            final av = a.data()['createdAt'];
            final bv = b.data()['createdAt'];
            final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
            final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
            return bt.compareTo(at);
          });
          if (docs.isEmpty) return const Center(
            child: Text('هیچ باری بەردەست نییە.', style: TextStyle(color: Colors.white70)),
          );
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
            itemCount: docs.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final doc = docs[index];
              final d = doc.data();
              return Card(
                color: const Color(0xFF142338),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => Navigator.push(context, MaterialPageRoute(
                    builder: (_) => CargoDetailsScreen(user: widget.currentUser, cargoId: doc.id, cargo: d),
                  )),
                  child: Padding(
                    padding: const EdgeInsets.all(15),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        const Icon(Icons.inventory_2, color: Color(0xFFFF8500)),
                        const SizedBox(width: 9),
                        Expanded(child: Text((d['kind'] ?? 'بار').toString(),
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17))),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: const Color(0xFF087F55), borderRadius: BorderRadius.circular(8)),
                          child: const Text('بەردەست', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      Row(children: [
                        const Icon(Icons.trip_origin, color: Color(0xFFFFA12B), size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Text('${d['from'] ?? ''}  ←  ${d['to'] ?? ''}',
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600))),
                      ]),
                      const SizedBox(height: 10),
                      Wrap(spacing: 14, runSpacing: 7, children: [
                        _directoryMeta(Icons.scale_outlined, (d['weight'] ?? '').toString()),
                        _directoryMeta(Icons.local_shipping_outlined, (d['vehicle'] ?? '').toString()),
                      ]),
                      const SizedBox(height: 10),
                      Row(children: [
                        InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: (d['ownerId'] ?? '').toString().isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(
                            builder: (_) => PublicUserProfileScreen(userId: d['ownerId'].toString(), currentUser: widget.currentUser))),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            CircleAvatar(radius: 14, backgroundColor: const Color(0xFF263B55),
                              backgroundImage: garageProfileImage((d['ownerPhotoUrl'] ?? '').toString()),
                              child: (d['ownerPhotoUrl'] ?? '').toString().isEmpty ? const Icon(Icons.person, size: 16, color: Colors.white70) : null),
                            const SizedBox(width: 8),
                            Text((d['ownerName'] ?? 'خاوەن بار').toString(),
                              style: const TextStyle(color: Colors.white70)),
                          ]),
                        ),
                        const Spacer(),
                        const Icon(Icons.chevron_right, color: Color(0xFFFFA12B)),
                      ]),
                    ]),
                  ),
                ),
              );
            },
          );
        },
      )),
    ])),
  );
}

class DriverDirectoryScreen extends StatefulWidget {
  const DriverDirectoryScreen({super.key, required this.currentUser});
  final User currentUser;
  @override
  State<DriverDirectoryScreen> createState() => _DriverDirectoryScreenState();
}
class _DriverDirectoryScreenState extends State<DriverDirectoryScreen> {
  String search = '';
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    body: SafeArea(child: Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('بارهەڵگرە بەردەستەکان', textAlign: TextAlign.right,
            style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          TextField(
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white),
            onChanged: (v) => setState(() => search = v.trim().toLowerCase()),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, color: Color(0xFFFF8500)),
              hintText: 'گەڕان بە ناو، جۆری ئۆتۆمبێل یان مەبەست...',
              hintStyle: const TextStyle(color: Colors.white54),
              filled: true, fillColor: const Color(0xFF142338),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFF314257))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFFF8500))),
            ),
          ),
        ]),
      ),
      Expanded(child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance.collection('driver_locations').where('availableForCargo', isEqualTo: true).snapshots(),
        builder: (context, snap) {
          if (snap.hasError) return const Center(child: Text('نەتوانرا زانیاری بارهەڵگرەکان بخوێندرێتەوە.'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator(color: Color(0xFFFF8500)));
          final docs = snap.data!.docs.where((doc) {
            final d = doc.data();
            return '${d['name'] ?? ''} ${d['vehicle'] ?? ''} ${d['manufacturer'] ?? ''} ${d['model'] ?? ''} ${d['year'] ?? ''} ${d['destination'] ?? ''} ${d['phone'] ?? ''}'.toLowerCase().contains(search);
          }).toList();
          if (docs.isEmpty) return const Center(child: Text('هیچ بارهەڵگرێکی بەردەست نییە.', style: TextStyle(color: Colors.white70)));
          return ListView.separated(
            padding: const EdgeInsets.all(14), itemCount: docs.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, i) {
              final doc = docs[i]; final d = doc.data(); final photo = (d['photoUrl'] ?? '').toString();
              return Card(color: const Color(0xFF142338), child: ListTile(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DriverListingDetailsScreen(driverId: doc.id, driverData: d, currentUser: widget.currentUser))),
                leading: InkWell(
                  borderRadius: BorderRadius.circular(30),
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: doc.id, currentUser: widget.currentUser))),
                  child: CircleAvatar(backgroundColor: const Color(0xFF263B55), backgroundImage: garageProfileImage(photo), child: photo.isEmpty ? const Icon(Icons.person, color: Colors.white70) : null)),
                title: InkWell(
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: doc.id, currentUser: widget.currentUser))),
                  child: Text((d['name'] ?? 'شۆفێر').toString(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                subtitle: Text(
                  '${d['vehicle'] ?? 'جۆری ئۆتۆمبێل دیاری نەکراوە'}'
                  '${(d['manufacturer'] ?? '').toString().isEmpty ? '' : ' • ${d['manufacturer']}'}'
                  '${(d['model'] ?? '').toString().isEmpty ? '' : ' • ${d['model']}'}'
                  '${(d['year'] ?? '').toString().isEmpty ? '' : ' • ${d['year']}'}'
                  '\nمەبەست: ${d['destination'] ?? 'دیاری نەکراوە'}',
                  style: const TextStyle(color: Colors.white70),
                ),
                trailing: const Icon(Icons.chevron_right, color: Color(0xFFFFA12B)),
              ));
            },
          );
        },
      )),
    ])),
  );
}
class DriverListingDetailsScreen extends StatefulWidget {
  const DriverListingDetailsScreen({super.key, required this.driverId, required this.driverData, required this.currentUser});
  final String driverId;
  final Map<String, dynamic> driverData;
  final User currentUser;
  @override
  State<DriverListingDetailsScreen> createState() => _DriverListingDetailsScreenState();
}

class _DriverListingDetailsScreenState extends State<DriverListingDetailsScreen> {
  List<LatLng> routePoints = [];
  double? routeDistanceKm;
  double? routeDurationMinutes;
  bool routeLoading = true;
  String? routeError;

  LatLng get current => LatLng(
    (widget.driverData['latitude'] as num?)?.toDouble() ?? 35.56,
    (widget.driverData['longitude'] as num?)?.toDouble() ?? 45.43,
  );
  LatLng get destination => LatLng(
    (widget.driverData['destinationLatitude'] as num?)?.toDouble() ?? current.latitude,
    (widget.driverData['destinationLongitude'] as num?)?.toDouble() ?? current.longitude,
  );

  @override
  void initState() {
    super.initState();
    _loadRoute();
  }

  Future<void> _loadRoute() async {
    if (current.latitude == destination.latitude && current.longitude == destination.longitude) {
      if (mounted) setState(() { routeLoading = false; routeError = 'شوێنی مەبەست لە شوێنی ئێستا جیاواز نییە.'; });
      return;
    }
    try {
      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${current.longitude},${current.latitude};${destination.longitude},${destination.latitude}'
        '?overview=full&geometries=geojson&steps=false',
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 18));
      if (response.statusCode != 200) throw Exception('خزمەتگوزاری ڕێگا وەڵامی دروستی نەدا.');
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = data['routes'] as List<dynamic>? ?? [];
      if (routes.isEmpty) throw Exception('ڕێگای ئۆتۆمبێل بۆ ئەم دوو شوێنە نەدۆزرایەوە.');
      final route = routes.first as Map<String, dynamic>;
      final geometry = route['geometry'] as Map<String, dynamic>;
      final coordinates = geometry['coordinates'] as List<dynamic>;
      final points = coordinates.map((item) {
        final pair = item as List<dynamic>;
        return LatLng((pair[1] as num).toDouble(), (pair[0] as num).toDouble());
      }).toList();
      if (!mounted) return;
      setState(() {
        routePoints = points;
        routeDistanceKm = (route['distance'] as num).toDouble() / 1000;
        routeDurationMinutes = (route['duration'] as num).toDouble() / 60;
        routeLoading = false;
        routeError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        routeLoading = false;
        routeError = 'ڕێگای گەشت ئێستا بەردەست نییە؛ تکایە دواتر هەوڵ بدەرەوە.';
      });
    }
  }

  String _distanceLabel(double value) => value >= 100
      ? value.toStringAsFixed(0) + ' km'
      : value.toStringAsFixed(1) + ' km';

  Future<void> _showCargoProposalForm() async {
    final kind = TextEditingController();
    final description = TextEditingController();
    final pickup = TextEditingController();
    final destination = TextEditingController();
    IraqPlace? pickupPlace;
    bool sending = false;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: const Color(0xFF102238),
        builder: (sheetContext) => StatefulBuilder(builder: (sheetContext, refresh) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(sheetContext).viewInsets.bottom + 18),
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('پێشنیاری بار بۆ شۆفێر', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 14),
                TextField(controller: kind, style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'جۆری بار')),
                const SizedBox(height: 10),
                TextField(controller: description, minLines: 2, maxLines: 4, style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'وەسفی بار و تێبینییەکان')),
                const SizedBox(height: 10),
                TextField(controller: destination, style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'شوێنی گەیاندن / مەبەست')),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: sending ? null : () async {
                    final selected = await Navigator.push<IraqPlace>(sheetContext,
                      MaterialPageRoute(builder: (_) => CargoLocationPicker(initial: pickupPlace)));
                    if (selected != null) refresh(() {
                      pickupPlace = selected;
                      pickup.text = '${selected.governorate} - ${selected.city}';
                    });
                  },
                  icon: const Icon(Icons.map_outlined),
                  label: Text(pickupPlace == null ? 'شوێنی بار لەسەر نەخشە دیاری بکە' : 'شوێنی بار: ${pickup.text}'),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: sending ? null : () async {
                    if (kind.text.trim().isEmpty || description.text.trim().isEmpty || pickupPlace == null) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('جۆری بار، وەسف و شوێنی بار پڕ بکەرەوە.')));
                      return;
                    }
                    refresh(() => sending = true);
                    try {
                      final ownerSnap = await FirebaseFirestore.instance.collection('users').doc(widget.currentUser.uid).get();
                      final owner = ownerSnap.data() ?? <String, dynamic>{};
                      final offerRef = FirebaseFirestore.instance.collection('driver_offers').doc();
                      final offer = <String, dynamic>{
                        'offerId': offerRef.id,
                        'ownerId': widget.currentUser.uid,
                        'driverId': widget.driverId,
                        'ownerName': owner['name'] ?? 'خاوەن بار',
                        'ownerPhone': owner['phone'] ?? '',
                        'ownerPhotoUrl': owner['photoUrl'] ?? '',
                        'cargoKind': kind.text.trim(),
                        'description': description.text.trim(),
                        'pickupAddress': pickup.text,
                        'pickupLocation': {
                          'latitude': pickupPlace!.lat,
                          'longitude': pickupPlace!.lng,
                          'governorate': pickupPlace!.governorate,
                          'city': pickupPlace!.city,
                        },
                        'destination': destination.text.trim(),
                        'status': 'pending',
                        'createdAt': FieldValue.serverTimestamp(),
                      };
                      await offerRef.set(offer);
                      await FirebaseFirestore.instance.collection('users').doc(widget.driverId)
                        .collection('notifications').add({
                          'type': 'driver_offer',
                          'title': 'پێشنیاری باری نوێ',
                          'message': '${owner['name'] ?? 'خاوەن بار'} پێشنیاری باری ${kind.text.trim()}ی بۆ ناردوویت.',
                          'ownerName': owner['name'] ?? 'خاوەن بار',
                          'ownerPhotoUrl': owner['photoUrl'] ?? '',
                          'offerId': offerRef.id,
                          'driverId': widget.driverId,
                          'ownerId': widget.currentUser.uid,
                          'cargoKind': kind.text.trim(),
                          'description': description.text.trim(),
                          'pickupAddress': pickup.text,
                          'pickupLocation': offer['pickupLocation'],
                          'destination': destination.text.trim(),
                          'read': false,
                          'createdAt': FieldValue.serverTimestamp(),
                        });
                      if (sheetContext.mounted) Navigator.pop(sheetContext);
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('پێشنیاری بار بۆ شۆفێر نێردرا.')));
                    } on FirebaseException catch (e) {
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
                      refresh(() => sending = false);
                    } catch (e) {
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                      refresh(() => sending = false);
                    }
                  },
                  child: sending ? const CircularProgressIndicator() : const Text('ناردنی پێشنیار'),
                ),
              ],
            )),
          ),
        )),
      );
    } finally {
      kind.dispose();
      description.dispose();
      pickup.dispose();
      destination.dispose();
    }
  }

  String _durationLabel(double value) {
    final minutes = value.round();
    final hours = minutes ~/ 60;
    final remainder = minutes % 60;
    if (hours > 0) return '$hours کاتژمێر و $remainder خولەک';
    return '$remainder خولەک';
  }

  @override
  Widget build(BuildContext context) {
    final name = (widget.driverData['name'] ?? 'شۆفێر').toString();
    final vehicle = (widget.driverData['vehicle'] ?? 'جۆری ئۆتۆمبێل دیاری نەکراوە').toString();
    final phone = (widget.driverData['phone'] ?? '').toString();
    final from = (widget.driverData['currentCity'] ?? widget.driverData['currentGovernorate'] ?? 'شوێنی ئێستا').toString();
    final to = (widget.driverData['destination'] ?? 'مەبەست دیاری نەکراوە').toString();
    final photo = (widget.driverData['photoUrl'] ?? '').toString();
    final center = LatLng((current.latitude + destination.latitude) / 2, (current.longitude + destination.longitude) / 2);
    return Scaffold(
      backgroundColor: const Color(0xFF071321),
      appBar: AppBar(title: const Text('وردەکاری بارهەڵگر')),
      body: Column(children: [
        Expanded(flex: 5, child: Stack(children: [
          FlutterMap(
            options: MapOptions(initialCenter: center, initialZoom: 7),
            children: [
              garageMapTileLayer(),
              MarkerLayer(markers: [
                Marker(point: current, width: 48, height: 52, child: const Icon(Icons.location_pin, color: Colors.blue, size: 44)),
                Marker(point: destination, width: 48, height: 52, child: const Icon(Icons.location_pin, color: Color(0xFFFF8500), size: 44)),
              ]),
              const RichAttributionWidget(attributions: [TextSourceAttribution('© Mapbox'), TextSourceAttribution('© OpenStreetMap contributors')]),
            ],
          ),
          Positioned(left: 14, right: 14, top: 14, child: Card(
            color: const Color(0xE6101B2A),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  const Icon(Icons.my_location, color: Colors.blueAccent, size: 19),
                  const SizedBox(width: 8),
                  Expanded(child: Text('شوێنی ئێستا: $from', style: const TextStyle(color: Colors.white), overflow: TextOverflow.ellipsis)),
                ]),
                const Divider(color: Colors.white24, height: 12),
                Row(children: [
                  const Icon(Icons.location_on, color: Color(0xFFFF8500), size: 19),
                  const SizedBox(width: 8),
                  Expanded(child: Text('مەبەست: $to', style: const TextStyle(color: Colors.white), overflow: TextOverflow.ellipsis)),
                ]),
              ]),
            ),
          )),
          if (routeLoading || routeDistanceKm != null || routeError != null)
            Positioned(right: 14, bottom: 18, child: Container(
              constraints: const BoxConstraints(maxWidth: 245),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(color: const Color(0xFFFF8500), borderRadius: BorderRadius.circular(20)),
              child: routeLoading
                ? const Row(mainAxisSize: MainAxisSize.min, children: [
                    SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                    SizedBox(width: 9), Text('ڕێگا دەدۆزرێتەوە...', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  ])
                : routeDistanceKm != null
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(_distanceLabel(routeDistanceKm!), style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 3),
                      Text(_durationLabel(routeDurationMinutes!), style: const TextStyle(color: Colors.white, fontSize: 13)),
                    ])
                  : Text(routeError!, style: const TextStyle(color: Colors.white, fontSize: 12)),
            )),
        ])),
        Expanded(flex: 6, child: Container(
          width: double.infinity,
          decoration: const BoxDecoration(color: Color(0xFF080D15), borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
          child: ListView(padding: const EdgeInsets.fromLTRB(18, 12, 18, 20), children: [
            Center(child: Container(width: 48, height: 5, decoration: BoxDecoration(color: Colors.white30, borderRadius: BorderRadius.circular(8)))),
            const SizedBox(height: 14),
            InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => PublicUserProfileScreen(userId: widget.driverId, currentUser: widget.currentUser))),
              child: Row(children: [
                CircleAvatar(radius: 38, backgroundColor: const Color(0xFF263B55), backgroundImage: garageProfileImage(photo),
                  child: photo.isEmpty ? const Icon(Icons.person, color: Colors.white70, size: 38) : null),
                const SizedBox(width: 14),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 5),
                  Text(vehicle, style: const TextStyle(color: Colors.white70, fontSize: 15)),
                ])),
                const Icon(Icons.open_in_new, color: Color(0xFFFF8500), size: 22),
              ]),
            ),
            const SizedBox(height: 14),
            Card(color: const Color(0xFF172638), child: Column(children: [
              ListTile(leading: const Icon(Icons.my_location, color: Colors.blueAccent),
                title: const Text('شوێنی ئێستا', style: TextStyle(color: Colors.white70)),
                subtitle: Text(from, style: const TextStyle(color: Colors.white, fontSize: 16))),
              const Divider(height: 1, color: Colors.white12),
              ListTile(leading: const Icon(Icons.location_on, color: Color(0xFFFF8500)),
                title: const Text('مەبەست', style: TextStyle(color: Colors.white70)),
                subtitle: Text(to, style: const TextStyle(color: Colors.white, fontSize: 16))),
              if (phone.isNotEmpty) const Divider(height: 1, color: Colors.white12),
              if (phone.isNotEmpty) ListTile(leading: const Icon(Icons.phone, color: Color(0xFFFF8500)),
                title: const Text('ژمارەی تەلەفۆن', style: TextStyle(color: Colors.white70)),
                subtitle: Text(phone, style: const TextStyle(color: Colors.white, fontSize: 16))),
            ])),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: OutlinedButton.icon(
                onPressed: () async {
                  final ids = [widget.currentUser.uid, widget.driverId]..sort();
                  final chatId = ids.join('_');
                  await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                    'participants': ids, 'type': 'direct', 'updatedAt': FieldValue.serverTimestamp(),
                  }, SetOptions(merge: true));
                  if (!context.mounted) return;
                  Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                    user: widget.currentUser, chatId: chatId, title: 'چات لەگەڵ $name',
                  )));
                },
                icon: const Icon(Icons.chat_bubble_outline), label: const Text('چات'),
              )),
              const SizedBox(width: 10),
              Expanded(child: FilledButton.icon(
                onPressed: phone.isEmpty ? null : () async {
                  final uri = Uri.parse('tel:$phone');
                  if (await canLaunchUrl(uri)) await launchUrl(uri);
                },
                icon: const Icon(Icons.phone), label: const Text('پەیوەندی'),
              )),
            ]),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _showCargoProposalForm(),
                icon: const Icon(Icons.local_shipping_outlined),
                label: const Text('پێشنیاری بار'),
              ),
            ),
          ]),
        )),
      ]),
    );
  }
}

class CargoDetailsScreen extends StatelessWidget {
  const CargoDetailsScreen({super.key, required this.user, required this.cargoId, required this.cargo});
  final User user;
  final String cargoId;
  final Map<String, dynamic> cargo;

  Future<void> request(BuildContext context) async {
    try {
      final cargoRef = FirebaseFirestore.instance.collection('cargo').doc(cargoId);
      final cargoSnapshot = await cargoRef.get();
      if (!cargoSnapshot.exists || cargoSnapshot.data()?['status'] != 'بەردەست') {
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ئەم بارە ئیتر بەردەست نییە.')));
        return;
      }
      final driverProfile = await FirebaseFirestore.instance.collection('users').doc(user.uid).get();
      final driverName = driverProfile.data()?['name'] ?? 'شۆفێر';
      await FirebaseFirestore.instance.collection('cargo').doc(cargoId)
          .collection('requests').doc(user.uid).set({
        'cargoId': cargoId, 'driverId': user.uid, 'driverName': driverName,
        'driverPhotoUrl': driverProfile.data()?['photoUrl'] ?? '',
        'ownerId': cargo['ownerId'], 'cargoTitle': cargo['kind'] ?? 'بار',
        'cargoFrom': cargo['from'] ?? '', 'cargoTo': cargo['to'] ?? '',
        'fromLocation': cargo['fromLocation'], 'status': 'pending',
        'createdAt': FieldValue.serverTimestamp(),
      });
      await FirebaseFirestore.instance.collection('users')
          .doc((cargo['ownerId'] ?? '').toString()).collection('notifications').add({
        'type': 'cargo_request', 'title': 'داواکاریی نوێی بار',
        'message': '$driverName داوای باری ${cargo['kind'] ?? ''}ی کردووە.',
        'cargoId': cargoId, 'driverId': user.uid, 'read': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('داواکاری نێردرا؛ چاوەڕێی پەسەندکردنی خاوەن بار بکە.')),
        );
      }
    } on FirebaseException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
      }
    }
  }

  Future<void> _acceptRequest(BuildContext context, DocumentReference<Map<String, dynamic>> ref) async {
    try {
      final requestSnapshot = await ref.get();
      final requestData = requestSnapshot.data() ?? <String, dynamic>{};
      final cargoSnapshot = await ref.parent.parent!.get();
      final cargoData = cargoSnapshot.data() ?? <String, dynamic>{};
      await ref.update({
        'status': 'accepted', 'ownerReady': true,
        'acceptedAt': FieldValue.serverTimestamp(),
        'ownerCompleted': false, 'driverCompleted': false,
      });
      await FirebaseFirestore.instance.collection('users')
          .doc((requestData['driverId'] ?? '').toString()).collection('notifications').add({
        'type': 'cargo_accepted', 'title': 'داواکارییەکەت قبوڵ کرا',
        'message': 'خاوەن بار داواکارییەکەتی قبوڵ کرد. شوێنی بارەکە لە ئاگادارکردنەوەکەدا ببینە.',
        'cargoId': requestData['cargoId'] ?? cargoSnapshot.id,
        'ownerId': requestData['ownerId'] ?? cargoData['ownerId'],
        'driverId': (requestData['driverId'] ?? '').toString(),
        'cargoTitle': requestData['cargoTitle'] ?? cargoData['kind'] ?? 'بار',
        'cargoFrom': cargoData['from'] ?? requestData['cargoFrom'] ?? '',
        'cargoTo': cargoData['to'] ?? requestData['cargoTo'] ?? '',
        'fromLocation': cargoData['fromLocation'],
        'read': false, 'createdAt': FieldValue.serverTimestamp(),
      });
    } on FirebaseException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    }
  }

  Future<void> _confirmDelivery(BuildContext context, DocumentReference<Map<String, dynamic>> ref, {required bool isOwner}) async {
    try {
      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snap = await transaction.get(ref);
        final data = snap.data();
        if (data == null || data['status'] != 'accepted') return;
        final otherConfirmed = data[isOwner ? 'driverCompleted' : 'ownerCompleted'] == true;
        final updates = <String, dynamic>{
          isOwner ? 'ownerCompleted' : 'driverCompleted': true,
          isOwner ? 'ownerCompletedAt' : 'driverCompletedAt': FieldValue.serverTimestamp(),
        };
        if (otherConfirmed) {
          updates['status'] = 'completed';
          updates['completedAt'] = FieldValue.serverTimestamp();
        }
        transaction.update(ref, updates);
      });
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('پشتڕاستکردنەوەکەت تۆمار کرا.')),
      );
    } on FirebaseException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final details = <String, String>{
      'لە': cargo['from']?.toString() ?? '—',
      'بۆ': cargo['to']?.toString() ?? '—',
      'کێش': cargo['weight']?.toString() ?? '—',
      'بارهەڵگر': cargo['vehicle']?.toString() ?? '—',
      'تێبینی': cargo['notes']?.toString() ?? '—',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('وردەکاری بار')),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [          Text(cargo['kind']?.toString() ?? 'بار',
              style: const TextStyle(fontSize: 23, fontWeight: FontWeight.bold, color: Colors.white)),
          const SizedBox(height: 12),
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance.collection('users').doc((cargo['ownerId'] ?? '').toString()).snapshots(),
            builder: (context, ownerSnapshot) {
              final owner = ownerSnapshot.data?.data() ?? {};
              final photo = (owner['photoUrl'] ?? cargo['ownerPhotoUrl'] ?? '').toString();
              final name = (owner['name'] ?? cargo['ownerName'] ?? 'خاوەن بار').toString();
              return Card(
                color: const Color(0xFF172B40),
                child: ListTile(
                  onTap: (cargo['ownerId'] ?? '').toString().isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: cargo['ownerId'].toString(), currentUser: user))),
                  leading: CircleAvatar(
                    radius: 25,
                    backgroundColor: const Color(0xFF263B55),
                    backgroundImage: garageProfileImage(photo),
                    child: photo.isEmpty ? const Icon(Icons.person, color: Colors.white70) : null,
                  ),
                  title: Text(name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  subtitle: Text('بینینی پرۆفایلی خاوەن بار', style: TextStyle(color: Colors.white70)),
                  trailing: const Icon(Icons.arrow_forward_ios, color: Color(0xFFFFA12B), size: 17),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          ...details.entries.map((item) => Card(
            color: const Color(0xFF172B40),
            child: ListTile(
              title: Text(item.key, style: const TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.w600, fontSize: 14)),
              subtitle: Text(item.value, style: const TextStyle(color: Color(0xFFF3F6FA), fontSize: 17, fontWeight: FontWeight.w500)),
            ),
          )),
          if (cargo['ownerId'] != user.uid)
            StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('cargo').doc(cargoId)
                  .collection('requests').doc(user.uid).snapshots(),
              builder: (context, snapshot) {
                final data = snapshot.data?.data() ?? {};
                final status = data['status'];
                if (status == 'pending') {
                  return const Card(child: ListTile(
                    leading: Icon(Icons.hourglass_top, color: Colors.orange),
                    title: Text('داواکارییەکەت نێردراوە'),
                    subtitle: Text('چاوەڕێی وەڵامی خاوەن بار بکە.'),
                  ));
                }
                if (status == 'accepted' || status == 'completed') {
                  final done = data['driverCompleted'] == true;
                  return Card(child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      const Text('خاوەن بار داواکارییەکەی پەسەند کردووە', style: TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      const SizedBox(height: 8),
                      if (status == 'completed')
                        const Text('گواستنەوەکە تەواو بووە.', style: TextStyle(color: Colors.green))
                      else if (done)
                        const Text('پشتڕاستکردنەوەی تەواوبوونت تۆمار کرا؛ چاوەڕێی خاوەن بار بکە.')
                      else
                        FilledButton.icon(
                          onPressed: () => _confirmDelivery(context, FirebaseFirestore.instance.collection('cargo').doc(cargoId).collection('requests').doc(user.uid), isOwner: false),
                          icon: const Icon(Icons.task_alt),
                          label: const Text('پشتڕاستکردنەوەی تەواوبوونی گواستنەوە'),
                        ),
                    ]),
                  ));
                }
                if (status == 'rejected') {
                  return const Card(child: ListTile(
                    leading: Icon(Icons.cancel, color: Colors.red),
                    title: Text('داواکارییەکە ڕەتکرایەوە'),
                  ));
                }
                if (cargo['status'] == 'گواستراوەتەوە') {
                  return const Card(child: ListTile(
                    leading: Icon(Icons.check_circle, color: Colors.green),
                    title: Text('گواستراوەتەوە'),
                    subtitle: Text('ئەم بارە تەواو بووە و چیتر داواکاریی بۆ وەرناگیرێت.'),
                  ));
                }
                return FilledButton.icon(
                  onPressed: () => request(context),
                  icon: const Icon(Icons.send),
                  label: const Text('داواکردنی ئەم بارە'),
                );
              },
            ),
          if (cargo['ownerId'] == user.uid) ...[
            if (cargo['status'] == 'گواستراوەتەوە')
              const Card(child: ListTile(leading: Icon(Icons.check_circle, color: Colors.green), title: Text('گواستراوەتەوە'))),
            if (cargo['status'] == 'بەردەست')
              OutlinedButton.icon(
                onPressed: () async {
                  final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
                    title: const Text('گواستنەوەی بار'),
                    content: const Text('دڵنیایت ئەم بارە گواستراوەتەوە؟ دوای ئەمە هیچ شۆفێرێک ناتوانێت داوای بکات.'),
                    actions: [TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('نەخێر')), FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('بەڵێ'))],
                  ));
                  if (ok == true) await FirebaseFirestore.instance.collection('cargo').doc(cargoId).update({'status': 'گواستراوەتەوە', 'transferredAt': FieldValue.serverTimestamp()});
                },
                icon: const Icon(Icons.local_shipping),
                label: const Text('نیشانکردن وەک گواستراوەتەوە'),
              ),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
                  title: const Text('سڕینەوەی بار'),
                  content: const Text('دڵنیایت دەتەوێت ئەم بارە بسڕیتەوە؟'),
                  actions: [TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('پاشگەزبوونەوە')), FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('سڕینەوە'))],
                ));
                if (ok == true) {
                  await FirebaseFirestore.instance.collection('cargo').doc(cargoId).delete();
                  if (context.mounted) Navigator.pop(context);
                }
              },
              icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
              label: const Text('سڕینەوەی بار'),
            ),
          ],
          if (cargo['ownerId'] == user.uid && cargo['status'] != 'گواستراوەتەوە')
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('cargo').doc(cargoId)
                  .collection('requests').snapshots(),
              builder: (context, snapshot) {
                if (snapshot.hasError) return Text('هەڵە: ${snapshot.error}');
                if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
                if (snapshot.data!.docs.isEmpty) return const Text('هێشتا هیچ داواکارییەک نییە.');
                return Column(children: snapshot.data!.docs.map((d) {
                  final x = d.data();
                  final status = x['status']?.toString() ?? 'pending';
                  
                  return Card(child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        onTap: (x['driverId'] ?? d.id).toString().isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: (x['driverId'] ?? d.id).toString(), currentUser: user))),
                        leading: CircleAvatar(
                          backgroundColor: const Color(0xFF263B55),
                          backgroundImage: garageProfileImage((x['driverPhotoUrl'] ?? '').toString()),
                          child: (x['driverPhotoUrl'] ?? '').toString().isEmpty ? const Icon(Icons.person, color: Colors.white70) : null,
                        ),
                        title: Text('داواکاری لەلایەن ${x['driverName'] ?? 'شۆفێر'}'),
                        subtitle: Text('دۆخ: $status'),
                      ),
                      if (status == 'pending') Row(children: [
                        Expanded(child: TextButton.icon(
                          onPressed: () => d.reference.update({'status': 'rejected'}),
                          icon: const Icon(Icons.cancel, color: Colors.red),
                          label: const Text('ڕەتکردنەوە'),
                        )),
                        Expanded(child: FilledButton.icon(
                          onPressed: () => _acceptRequest(context, d.reference),
                          icon: const Icon(Icons.check_circle),
                          label: const Text('پەسەندکردن'),
                        )),
                      ]),
                      if (status == 'accepted' || status == 'completed') ...[
                        if (status == 'accepted' && x['arrivedAtPickup'] == true && x['loadedAt'] != true)
                          FilledButton.icon(
                            onPressed: () async {
                              final destination = cargo['toLocation'];
                              if (destination is! Map || destination['latitude'] is! num || destination['longitude'] is! num) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تکایە شوێنی گەیاندنی بار لە نەخشەدا دیاری بکە.')),
                                );
                                return;
                              }
                              try {
                                await d.reference.update({
                                  'loadedAt': true,
                                  'loadedAtTime': FieldValue.serverTimestamp(),
                                });
                                await FirebaseFirestore.instance.collection('users')
                                    .doc((x['driverId'] ?? d.id).toString())
                                    .collection('notifications').add({
                                  'type': 'cargo_loaded',
                                  'title': 'بارەکە بار کرا',
                                  'message': 'خاوەن بار پشتڕاستی کردەوە کە بارەکە بار کرا؛ شوێنی گەیاندن لە نەخشەدا ببینە.',
                                  'cargoId': cargoId,
                                  'ownerId': user.uid,
                                  'driverId': (x['driverId'] ?? d.id).toString(),
                                  'toLocation': cargo['toLocation'],
                                  'cargoTitle': cargo['kind'] ?? 'بار',
                                  'read': false,
                                  'createdAt': FieldValue.serverTimestamp(),
                                });
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('بارکراو تۆمار کرا و شوێنی گەیاندن بۆ شۆفێر نێردرا.')),
                                  );
                                }
                              } on FirebaseException catch (e) {
                                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(e.message ?? e.code)),
                                );
                              }
                            },
                            icon: const Icon(Icons.inventory_2_outlined),
                            label: const Text('بار کرا'),
                          ),
                        if (status == 'accepted' && x['loadedAt'] == true)
                          const Text('بارەکە بار کراوە؛ شوێنی گەیاندن بۆ شۆفێر نێردرا.', style: TextStyle(color: Colors.green)),
                        if (status == 'accepted')
                          FilledButton.icon(
                            onPressed: () async {
                              final ids = [user.uid, (x['driverId'] ?? d.id).toString()]..sort();
                              final chatId = ids.join('_');
                              await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                                'participants': ids, 'cargoId': cargoId,
                                'cargoFrom': cargo['from'] ?? '', 'cargoTo': cargo['to'] ?? '',
                                'cargoTitle': cargo['kind'] ?? 'بار',
                                'cargoOwnerId': cargo['ownerId'] ?? user.uid,
                                'cargoOwnerName': cargo['ownerName'] ?? '',
                                'cargoOwnerPhotoUrl': cargo['ownerPhotoUrl'] ?? '',
                                'updatedAt': FieldValue.serverTimestamp(),
                              }, SetOptions(merge: true));
                              if (!context.mounted) return;
                              Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                                user: user, chatId: chatId, title: 'چاتی باری ${cargo['kind'] ?? ''}')));
                            },
                            icon: const Icon(Icons.chat), label: const Text('چات لەگەڵ شۆفێر'),
                          ),
                        if (status == 'completed')
                          const Text('گواستنەوەکە تەواو بووە.', style: TextStyle(color: Colors.green))
                        else if (x['ownerCompleted'] == true)
                          const Text('پشتڕاستکردنەوەی تۆ تۆمار کرا؛ چاوەڕێی شۆفێر بکە.')
                        else
                          FilledButton.icon(
                            onPressed: () => _confirmDelivery(context, d.reference, isOwner: true),
                            icon: const Icon(Icons.task_alt),
                            label: const Text('پشتڕاستکردنەوەی تەواوبوونی گواستنەوە'),
                          ),
                      ],
                    ]),
                  ));
                }).toList());
              },
            ),
        ],
      ),
    );
  }
}

class PublicUserProfileScreen extends StatelessWidget {
  const PublicUserProfileScreen({super.key, required this.userId, required this.currentUser});
  final String userId;
  final User currentUser;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    appBar: AppBar(title: const Text('پرۆفایلی بەکارهێنەر')),
    body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('users').doc(userId).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('هەڵە: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        if (!snapshot.data!.exists) return const Center(child: Text('پرۆفایل نەدۆزرایەوە'));
        final data = snapshot.data!.data() ?? {};
        final photo = (data['photoUrl'] ?? '').toString();
        final name = (data['name'] ?? 'بەکارهێنەر').toString();
        final business = (data['businessName'] ?? '').toString().trim();
        final location = (data['profileLocation'] ?? '').toString().trim();
        final bio = (data['bio'] ?? '').toString().trim();
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
          padding: const EdgeInsets.all(22),
          children: [
            const SizedBox(height: 18),
            Center(child: CircleAvatar(
              radius: 52,
              backgroundColor: const Color(0xFF263B55),
              backgroundImage: garageProfileImage(photo),
              child: photo.isEmpty ? const Icon(Icons.person, size: 56, color: Colors.white70) : null,
            )),
            const SizedBox(height: 12),
            Center(child: Text(name, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold))),
            const SizedBox(height: 16),
            const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFFF8500),
                  foregroundColor: const Color(0xFF071321),
                  minimumSize: const Size.fromHeight(54),
                  textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                onPressed: () async {
                  if (currentUser.uid == userId) {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatListScreen(user: currentUser)));
                    return;
                  }
                  final ids = [currentUser.uid, userId]..sort();
                  final chatId = ids.join('_');
                  await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                    'participants': ids,
                    'type': 'direct',
                    'updatedAt': FieldValue.serverTimestamp(),
                  }, SetOptions(merge: true));
                  if (!context.mounted) return;
                  Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                    user: currentUser, chatId: chatId, title: 'نامە بۆ $name',
                  )));
                },
                icon: const Icon(Icons.mail_outline),
                label: const Text('نامە'),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFFFA12B),
                  side: const BorderSide(color: Color(0xFFFFA12B), width: 1.5),
                  minimumSize: const Size.fromHeight(54),
                  textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                onPressed: () {
                  final phone = (data['phone'] ?? (currentUser.uid == userId ? currentUser.phoneNumber : null) ?? '').toString().trim();
                  final canShowPhone = currentUser.uid == userId || data['showProfilePhone'] == true;
                  if (canShowPhone && phone.isNotEmpty) {
                    showDialog<void>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: const Text('ژمارەی مۆبایل'),
                        content: SelectableText(phone, style: const TextStyle(fontSize: 20)),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('داخستن')),
                        ],
                      ),
                    );
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('ژمارەی مۆبایل دانەنراوە یان خاوەن پرۆفایل ڕێگەی بە پیشاندانی نەداوە.')),
                    );
                  }
                },
                icon: const Icon(Icons.phone),
                label: const Text('تەلەفۆن'),
              ),
            ),
            const SizedBox(height: 22),
            StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('driver_locations').doc(userId).snapshots(),
              builder: (context, driverSnapshot) {
                final driver = driverSnapshot.data?.data();
                if (driver == null) return const SizedBox.shrink();
                final vehicle = (driver['vehicle'] ?? '').toString().trim();
                final current = [driver['currentGovernorate'], driver['currentCity']]
                    .where((v) => v != null && v.toString().trim().isNotEmpty).join(' - ');
                final destination = (driver['destination'] ?? '').toString().trim();
                if (vehicle.isEmpty && current.isEmpty && destination.isEmpty) return const SizedBox.shrink();
                return Card(color: const Color(0xFF172B40), child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Row(children: [
                      Icon(Icons.local_shipping, color: Color(0xFFFFA12B)),
                      SizedBox(width: 8),
                      Text('زانیاری بارهەڵگر', style: TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.bold, fontSize: 17)),
                    ]),
                    if (vehicle.isNotEmpty) ListTile(contentPadding: EdgeInsets.zero, title: const Text('جۆری ئۆتۆمبێل', style: TextStyle(color: Colors.white70)), subtitle: Text(vehicle, style: const TextStyle(color: Colors.white, fontSize: 16))),
                    if (current.isNotEmpty) ListTile(contentPadding: EdgeInsets.zero, title: const Text('شوێنی ئێستا', style: TextStyle(color: Colors.white70)), subtitle: Text(current, style: const TextStyle(color: Colors.white))),
                    if (destination.isNotEmpty) ListTile(contentPadding: EdgeInsets.zero, title: const Text('مەبەست', style: TextStyle(color: Colors.white70)), subtitle: Text(destination, style: const TextStyle(color: Colors.white))),
                  ]),
                ));
              },
            ),
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('cargo').where('ownerId', isEqualTo: userId).snapshots(),
              builder: (context, cargoSnapshot) {
                if (cargoSnapshot.hasError) return const SizedBox.shrink();
                if (!cargoSnapshot.hasData || cargoSnapshot.data!.docs.isEmpty) return const SizedBox.shrink();
                final posts = cargoSnapshot.data!.docs.toList()
                  ..sort((a, b) {
                    final av = a.data()['createdAt']; final bv = b.data()['createdAt'];
                    final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
                    final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
                    return bt.compareTo(at);
                  });
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6, top: 2),
                      child: Text('پۆستەکانی ' + (currentUser.uid == userId ? 'من' : 'ئەم بەکارهێنەرە'),
                        style: const TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.bold, fontSize: 16)),
                    ),
                    ...posts.asMap().entries.map((entry) {
                      final post = entry.value;
                      final cargo = post.data();
                      final from = (cargo['from'] ?? 'شوێنی بار').toString();
                      final to = (cargo['to'] ?? 'شوێنی گەیاندن').toString();
                      final vehicle = (cargo['vehicle'] ?? '').toString().trim();
                      final status = (cargo['status'] ?? '').toString().trim();
                      final weight = (cargo['weight'] ?? '').toString().trim();
                      final meta = [weight, vehicle, status].where((v) => v.isNotEmpty).join(' · ');
                      return Column(children: [
                        InkWell(
                          onTap: () => Navigator.push(context, MaterialPageRoute(
                            builder: (_) => CargoDetailsScreen(user: currentUser, cargoId: post.id, cargo: cargo))),
                          borderRadius: BorderRadius.circular(9),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
                            child: Row(children: [
                              const Icon(Icons.inventory_2_outlined, color: Color(0xFFFFA52F), size: 20),
                              const SizedBox(width: 9),
                              Expanded(child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text((cargo['kind'] ?? 'بار').toString(), maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                                  const SizedBox(height: 2),
                                  Text('$from ← $to', maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                  if (meta.isNotEmpty) Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white54, fontSize: 10)),
                                ],
                              )),
                              const SizedBox(width: 5),
                              const Icon(Icons.chevron_right, color: Color(0xFFFFA52F), size: 19),
                              if (currentUser.uid == userId)
                                IconButton(
                                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                  padding: EdgeInsets.zero,
                                  tooltip: 'سڕینەوەی پۆست',
                                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                                  onPressed: () async {
                                    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
                                      title: const Text('سڕینەوەی پۆست'),
                                      content: const Text('دڵنیایت دەتەوێت ئەم پۆستە بسڕیتەوە؟'),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('نەخێر')),
                                        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('بەڵێ، بیسڕەوە')),
                                      ],
                                    ));
                                    if (ok == true) {
                                      try {
                                        await FirebaseFirestore.instance.collection('cargo').doc(post.id).delete();
                                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(content: Text('پۆستەکە سڕایەوە.')));
                                      } on FirebaseException catch (e) {
                                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(content: Text('نەتوانرا پۆستەکە بسڕدرێتەوە: ' + (e.message ?? e.code))));
                                      }
                                    }
                                  },
                                ),
                            ]),
                          ),
                        ),
                        if (entry.key != posts.length - 1)
                          const Divider(height: 1, color: Color(0xFF263B55)),
                      ]);
                    }),
                  ]),
                );
              },
            ),
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('heavy_equipment')
                  .where('ownerId', isEqualTo: userId).snapshots(),
              builder: (context, equipmentSnapshot) {
                if (equipmentSnapshot.hasError || !equipmentSnapshot.hasData || equipmentSnapshot.data!.docs.isEmpty) {
                  return const SizedBox.shrink();
                }
                final posts = equipmentSnapshot.data!.docs.toList()
                  ..sort((a, b) {
                    final av = a.data()['createdAt']; final bv = b.data()['createdAt'];
                    final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
                    final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
                    return bt.compareTo(at);
                  });
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6, top: 2),
                      child: Text('پۆستەکانی ئامێرە قورسەکان',
                        style: const TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.bold, fontSize: 16)),
                    ),
                    ...posts.asMap().entries.map((entry) {
                      final post = entry.value;
                      final equipment = post.data();
                      final type = (equipment['equipment'] ?? 'ئامێری قورس').toString();
                      final place = (equipment['location'] ?? 'شوێن دیاری نەکراوە').toString();
                      final status = (equipment['status'] ?? '').toString();
                      final notes = (equipment['notes'] ?? '').toString().trim();
                      return Column(children: [
                        InkWell(
                          onTap: () => showDialog<void>(
                            context: context,
                            builder: (dialogContext) => AlertDialog(
                              title: Text(type),
                              content: Text('$place\\n$status${notes.isEmpty ? '' : '\\n$notes'}'),
                              actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('داخستن'))],
                            ),
                          ),
                          borderRadius: BorderRadius.circular(9),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
                            child: Row(children: [
                              const Icon(Icons.construction_outlined, color: Color(0xFFFFA52F), size: 22),
                              const SizedBox(width: 9),
                              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(type, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                                const SizedBox(height: 2),
                                Text(place, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white70, fontSize: 11)),
                                if (status.isNotEmpty) Text(status, style: const TextStyle(color: Colors.white54, fontSize: 10)),
                              ])),
                              const Icon(Icons.chevron_right, color: Color(0xFFFFA52F), size: 19),
                              if (currentUser.uid == userId)
                                IconButton(
                                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                  padding: EdgeInsets.zero,
                                  tooltip: 'سڕینەوەی پۆست',
                                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 18),
                                  onPressed: () async {
                                    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
                                      title: const Text('سڕینەوەی پۆست'),
                                      content: const Text('دڵنیایت دەتەوێت ئەم پۆستە بسڕیتەوە؟'),
                                      actions: [
                                        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('نەخێر')),
                                        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('بەڵێ، بیسڕەوە')),
                                      ],
                                    ));
                                    if (ok == true) {
                                      try {
                                        await FirebaseFirestore.instance.collection('heavy_equipment').doc(post.id).delete();
                                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                          const SnackBar(content: Text('پۆستی ئامێرەکە سڕایەوە.')));
                                      } on FirebaseException catch (e) {
                                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(content: Text('نەتوانرا پۆستەکە بسڕدرێتەوە: ' + (e.message ?? e.code))));
                                      }
                                    }
                                  },
                                ),
                            ]),
                          ),
                        ),
                        if (entry.key != posts.length - 1) const Divider(height: 1, color: Color(0xFF263B55)),
                      ]);
                    }),
                  ]),
                );
              },
            ),
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collectionGroup('requests')
                  .where('driverId', isEqualTo: userId).snapshots(),
              builder: (context, requestSnapshot) {
                if (requestSnapshot.hasError || !requestSnapshot.hasData || requestSnapshot.data!.docs.isEmpty) return const SizedBox.shrink();
                final requests = requestSnapshot.data!.docs.toList()
                  ..sort((a, b) {
                    final av = a.data()['createdAt']; final bv = b.data()['createdAt'];
                    final at = av is Timestamp ? av.millisecondsSinceEpoch : 0;
                    final bt = bv is Timestamp ? bv.millisecondsSinceEpoch : 0;
                    return bt.compareTo(at);
                  });
                return Card(color: const Color(0xFF172B40), child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text('داواکارییەکانی ' + (currentUser.uid == userId ? 'من' : 'ئەم بەکارهێنەرە'), style: const TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.bold, fontSize: 17)),
                    const SizedBox(height: 8),
                    ...requests.map((request) {
                      final item = request.data();
                      final cargoId = request.reference.parent.parent?.id ?? (item['cargoId'] ?? '').toString();
                      return Container(margin: const EdgeInsets.only(bottom: 8), decoration: BoxDecoration(color: const Color(0xFF20364D), borderRadius: BorderRadius.circular(12)),
                        child: ListTile(
                          leading: const CircleAvatar(backgroundColor: Color(0xFFFF8500), child: Icon(Icons.local_shipping_outlined, color: Colors.white)),
                          title: Text((item['cargoTitle'] ?? 'داواکاریی بار').toString(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                          subtitle: Text((item['cargoFrom'] ?? '').toString() + ' ← ' + (item['cargoTo'] ?? '').toString() + '\n' + 'دۆخ: ' + (item['status'] ?? 'pending').toString(), style: const TextStyle(color: Colors.white70)),
                          isThreeLine: true,
                          trailing: currentUser.uid == userId ? IconButton(tooltip: 'سڕینەوەی داواکاری', icon: const Icon(Icons.delete_outline, color: Colors.redAccent), onPressed: () async {
                            final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(title: const Text('سڕینەوەی داواکاری'), content: const Text('دڵنیایت دەتەوێت ئەم داواکارییە بسڕیتەوە؟'), actions: [TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('نەخێر')), FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('بەڵێ، بیسڕەوە'))]));
                            if (ok == true) { try { await request.reference.delete(); if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('داواکارییەکە سڕایەوە.'))); } on FirebaseException catch (e) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code))); } }
                          }) : null,
                          onTap: cargoId.isEmpty ? null : () async { final cargoDoc = await FirebaseFirestore.instance.collection('cargo').doc(cargoId).get(); if (!cargoDoc.exists || !context.mounted) return; Navigator.push(context, MaterialPageRoute(builder: (_) => CargoDetailsScreen(user: currentUser, cargoId: cargoId, cargo: cargoDoc.data() ?? {}))); },
                        ));
                    }),
                  ]),
                ));
              },
            ),
            Card(color: const Color(0xFF172B40), child: ListTile(
              leading: const Icon(Icons.business, color: Color(0xFFFFA12B)),
              title: const Text('کۆمپانیا / کارگە / عەلوە', style: TextStyle(color: Color(0xFFFFA12B))),
              subtitle: Text(business.isEmpty ? 'دیاری نەکراوە' : business, style: const TextStyle(color: Colors.white, fontSize: 16)),
            )),
            Card(color: const Color(0xFF172B40), child: ListTile(
              leading: const Icon(Icons.location_on, color: Color(0xFFFFA12B)),
              title: const Text('شوێن', style: TextStyle(color: Color(0xFFFFA12B))),
              subtitle: Text(location.isEmpty ? 'دیاری نەکراوە' : location, style: const TextStyle(color: Colors.white, fontSize: 16)),
            )),
            if (bio.isNotEmpty) Card(color: const Color(0xFF172B40), child: ListTile(
              leading: const Icon(Icons.info_outline, color: Color(0xFFFFA12B)),
              title: const Text('دەربارەی خۆی', style: TextStyle(color: Color(0xFFFFA12B))),
              subtitle: Text(bio, style: const TextStyle(color: Colors.white)),
            )),
          ],
        );
      },
    ),
  );
}

Future<void> openCargoChat(BuildContext context, User user, String cargoId, Map<String, dynamic> cargo) async {
  final ownerId = (cargo['ownerId'] ?? '').toString();
  if (ownerId.isEmpty || ownerId == user.uid) return;
  final ids = [user.uid, ownerId]..sort();
  final chatId = ids.join('_');
  final chatRef = FirebaseFirestore.instance.collection('chats').doc(chatId);
  await chatRef.set({
    'participants': ids,
    'cargoId': cargoId,
    'cargoFrom': cargo['from'] ?? '',
    'cargoTo': cargo['to'] ?? '',
    'cargoTitle': cargo['kind'] ?? 'بار',
    'cargoOwnerId': ownerId,
    'cargoOwnerName': cargo['ownerName'] ?? '',
    'cargoOwnerPhotoUrl': cargo['ownerPhotoUrl'] ?? '',
    'updatedAt': FieldValue.serverTimestamp(),
  }, SetOptions(merge: true));
  if (!context.mounted) return;
  Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(user: user, chatId: chatId, title: 'گفتوگۆی باری ${cargo['kind'] ?? ''}')));
}



class ChatListScreen extends StatelessWidget {
  const ChatListScreen({super.key, required this.user});
  final User user;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Container(
        height: 70,
        width: double.infinity,
        color: const Color(0xFF092D38),
        alignment: Alignment.center,
        child: const Text(
          'نامەکان',
          style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w600),
        ),
      ),
      Expanded(
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: FirebaseFirestore.instance.collection('chats').where('participants', arrayContains: user.uid).snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError) return Center(child: Text('هەڵەی چات: ${snapshot.error}'));
          if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
          final chats = snapshot.data!.docs.where((doc) {
            final hiddenFor = List<String>.from(doc.data()['hiddenFor'] ?? <String>[]);
            return !hiddenFor.contains(user.uid);
          }).toList();
          if (chats.isEmpty) return const Center(child: Text('هێشتا هیچ گفتوگۆیەکت نییە. لە لیستی بارەکان پەیوەندی بە خاوەن بار بکە.'));
          final sortedChats = [...chats]..sort((a, b) {
            final at = a.data()['updatedAt'];
            final bt = b.data()['updatedAt'];
            final am = at is Timestamp ? at.millisecondsSinceEpoch : 0;
            final bm = bt is Timestamp ? bt.millisecondsSinceEpoch : 0;
            return bm.compareTo(am);
          });
          final seenPeers = <String>{};
          final uniqueChats = sortedChats.where((chat) {
            final participants = List<String>.from(chat.data()['participants'] ?? <String>[]);
            final peer = participants.firstWhere((id) => id != user.uid, orElse: () => chat.id);
            return seenPeers.add(peer);
          }).toList();
          return ListView.builder(
            itemCount: uniqueChats.length,
            itemBuilder: (context, index) {
              final chat = uniqueChats[index];
              final data = chat.data();
              final participants = List<String>.from(data['participants'] ?? <String>[]);
              final peerId = participants.firstWhere((id) => id != user.uid, orElse: () => '');
              final unread = data['unreadCounts'] is Map ? ((data['unreadCounts'][user.uid] as num?)?.toInt() ?? 0) : 0;
              return FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                future: peerId.isEmpty ? null : FirebaseFirestore.instance.collection('users').doc(peerId).get(),
                builder: (context, peerSnapshot) {
                  final peer = peerSnapshot.data?.data() ?? <String, dynamic>{};
                  final peerName = (peer['name'] ?? peer['username'] ?? 'بەکارهێنەر').toString();
                  final peerPhoto = (peer['photoUrl'] ?? '').toString();
                  final cargoTitle = (data['cargoTitle'] ?? 'گفتوگۆی ڕاستەوخۆ').toString();
                  final route = (data['cargoFrom'] ?? '').toString().isEmpty && (data['cargoTo'] ?? '').toString().isEmpty
                      ? '' : '${data['cargoFrom'] ?? ''} ← ${data['cargoTo'] ?? ''}';
                  return Container(
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: unread > 0 ? const Color(0xFF263B55) : const Color(0xFF111F31),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: unread > 0 ? const Color(0xFFFF8500) : const Color(0xFF26364A), width: unread > 0 ? 1.5 : 1),
                    ),
                    child: ListTile(
                      leading: InkWell(
                        borderRadius: BorderRadius.circular(28),
                        onTap: peerId.isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: peerId, currentUser: user))),
                        child: CircleAvatar(
                          radius: 25,
                          backgroundColor: const Color(0xFF26364A),
                          backgroundImage: garageProfileImage(peerPhoto),
                          child: peerPhoto.isEmpty ? const Icon(Icons.person, color: Colors.white70) : null,
                        ),
                      ),
                      title: InkWell(
                        onTap: peerId.isEmpty ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: peerId, currentUser: user))),
                        child: Text(peerName, style: TextStyle(fontWeight: unread > 0 ? FontWeight.w900 : FontWeight.w600, color: Colors.white))),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('بار: $cargoTitle', style: const TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.bold)),
                          if (route.isNotEmpty) Text(route, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70)),
                          Text(data['lastMessage']?.toString() ?? 'کردنەوەی گفتوگۆ', maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: unread > 0 ? Colors.white : Colors.white60, fontWeight: unread > 0 ? FontWeight.bold : FontWeight.normal)),
                        ],
                      ),
                      isThreeLine: route.isNotEmpty,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (unread > 0) Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5), decoration: const BoxDecoration(color: Color(0xFFFF8500), shape: BoxShape.circle),
                            child: Text(unread > 99 ? '99+' : '$unread', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold))),
                          IconButton(
                            tooltip: 'سڕینەوەی چات لەلای من',
                            icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                            onPressed: () async {
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (dialogContext) => AlertDialog(
                                  title: const Text('سڕینەوەی چات'),
                                  content: Text('دڵنیایت دەتەوێت چاتی $peerName لە لیستی چاتەکانی خۆت بسڕیتەوە؟ لەلای کەسی بەرامبەر نامێنێتەوە و پەیامەکانیش بۆ ئەو کەسە دەمێننەوە.'),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('پاشگەزبوونەوە')),
                                    FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('سڕینەوە')),
                                  ],
                                ),
                              );
                              if (confirmed == true) {
                                await chat.reference.set({'hiddenFor': FieldValue.arrayUnion([user.uid])}, SetOptions(merge: true));
                              }
                            },
                          ),
                        ],
                      ),
                      onTap: () async {
                        await chat.reference.set({'unreadCounts': {user.uid: 0}}, SetOptions(merge: true));
                        if (!context.mounted) return;
                        Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(user: user, chatId: chat.id, title: 'چات لەگەڵ $peerName')));
                      },
                    ),
                  );
                },
              );
            },
          );
        },
      )),
    ],
  );
}



class CargoRouteScreen extends StatefulWidget {
  const CargoRouteScreen({super.key, required this.destination, required this.cargoName, required this.cargoId, required this.driverId, required this.ownerId, this.isDeliveryRoute = false, this.offerId});
  final LatLng destination;
  final String cargoName;
  final String cargoId;
  final String driverId;
  final String ownerId;
  final bool isDeliveryRoute;
  final String? offerId;

  @override
  State<CargoRouteScreen> createState() => _CargoRouteScreenState();
}

class _CargoRouteScreenState extends State<CargoRouteScreen> {
  LatLng? origin;
  List<LatLng> routePoints = [];
  List<String> routeSteps = [];
  double? distanceKm;
  double? durationMinutes;
  bool loading = true;
  bool arrivalSaving = false;
  String? error;
  final MapController mapController = MapController();
  StreamSubscription<Position>? _positionSubscription;
  Timer? _routeRefreshTimer;
  bool _routeRequestInProgress = false;

  Future<void> _startLiveTracking() async {
    if (_positionSubscription != null) return;
    const settings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 20,
    );
    _positionSubscription = Geolocator.getPositionStream(locationSettings: settings).listen(
      (position) {
        if (!mounted) return;
        final current = LatLng(position.latitude, position.longitude);
        setState(() => origin = current);
        mapController.move(current, mapController.camera.zoom < 10 ? 10 : mapController.camera.zoom);
        if (widget.offerId != null) {
          FirebaseFirestore.instance.collection('driver_locations').doc(widget.driverId).set({
            'userId': widget.driverId,
            'latitude': position.latitude,
            'longitude': position.longitude,
            'availableForCargo': false,
            'activeOfferId': widget.offerId,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true)).catchError((_) {});
        }
        // Recalculate the road route periodically as the driver moves.
        _routeRefreshTimer?.cancel();
        _routeRefreshTimer = Timer(const Duration(seconds: 8), () {
          if (mounted && !_routeRequestInProgress) _refreshRoute(currentPosition: position);
        });
      },
      onError: (_) {
        if (mounted) setState(() => error = 'نوێکردنەوەی شوێنی GPS سەرکەوتوو نەبوو.');
      },
    );
  }

  Future<void> _markArrived() async {
    if (arrivalSaving) return;
    setState(() => arrivalSaving = true);
    try {
      bool shouldNotifyOwner = false;
      if (widget.offerId != null) {
        final offerRef = FirebaseFirestore.instance.collection('driver_offers').doc(widget.offerId);
        final offerSnap = await offerRef.get();
        if (!offerSnap.exists) throw Exception('پێشنیاری بارەکە نەدۆزرایەوە.');
        final offerData = offerSnap.data() ?? <String, dynamic>{};
        shouldNotifyOwner = offerData['driverArrived'] != true;
        if (shouldNotifyOwner) {
          await offerRef.update({'driverArrived': true, 'driverArrivedAt': FieldValue.serverTimestamp(), 'status': 'arrived'});
        }
      } else {
        final requestRef = FirebaseFirestore.instance.collection('cargo').doc(widget.cargoId)
            .collection('requests').doc(widget.driverId);
        shouldNotifyOwner = await FirebaseFirestore.instance.runTransaction<bool>((transaction) async {
          final snapshot = await transaction.get(requestRef);
          final data = snapshot.data();
          if (data == null) throw Exception('داواکاریی بارەکە نەدۆزرایەوە.');
          final arrivalField = widget.isDeliveryRoute ? 'arrivedAtDestination' : 'arrivedAtPickup';
          if (data[arrivalField] == true) return false;
          transaction.update(requestRef, {
            arrivalField: true,
            (widget.isDeliveryRoute ? 'arrivedAtDestinationAt' : 'arrivedAtPickupAt'): FieldValue.serverTimestamp(),
          });
          return true;
        });
      }
      if (shouldNotifyOwner && widget.ownerId.isNotEmpty) {
        await FirebaseFirestore.instance.collection('users').doc(widget.ownerId)
            .collection('notifications').add({
          'type': widget.isDeliveryRoute ? 'driver_arrived_destination' : 'driver_arrived',
          'title': widget.isDeliveryRoute ? 'شۆفێر گەیشتە شوێنی گەیاندن' : 'شۆفێر گەیشتە شوێنی بار',
          'message': widget.isDeliveryRoute ? 'شۆفێر گەیشتە شوێنی گەیاندنی بارەکە.' : 'شۆفێر گەیشتە شوێنی بارەکە.',
          'cargoId': widget.cargoId,
          'driverId': widget.driverId,
          'ownerId': widget.ownerId,
          'read': false,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(widget.isDeliveryRoute ? 'گەیشتنت بە شوێنی گەیاندن تۆمار کرا.' : 'گەیشتنت تۆمار کرا؛ خاوەن بار ئاگادار کرایەوە.')),
      );
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => arrivalSaving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _refreshRoute();
  }

  Future<void> _refreshRoute({Position? currentPosition}) async {
    if (_routeRequestInProgress) return;
    _routeRequestInProgress = true;
    if (mounted) setState(() { loading = true; error = null; });
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw Exception('GPS ـی مۆبایل چالاک نییە؛ تکایە لە ڕێکخستنەکانی مۆبایل چالاکی بکە.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        throw Exception('مۆڵەتی GPS بە تەواوی ڕەتکرایەوە؛ لە ڕێکخستنەکانی ئەپ مۆڵەتی شوێن چالاک بکە.');
      }
      if (permission == LocationPermission.denied) {
        throw Exception('مۆڵەتی GPS پێویستە بۆ دیاریکردنی شوێنی شۆفێر.');
      }
      final position = currentPosition ?? await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 25),
        ),
      );
      await _startLiveTracking();
      final start = LatLng(position.latitude, position.longitude);
      final route = await _garageGetDrivingRoute(start, widget.destination);
      final coordinates = (route['geometry']['coordinates'] as List)
          .map((p) => LatLng((p[1] as num).toDouble(), (p[0] as num).toDouble())).toList();
      final steps = <String>[];
      for (final leg in (route['legs'] as List? ?? const [])) {
        for (final step in (leg['steps'] as List? ?? const [])) {
          final maneuver = step['maneuver'] as Map<String, dynamic>? ?? <String, dynamic>{};
          final type = (maneuver['type'] ?? '').toString();
          final modifier = (maneuver['modifier'] ?? '').toString();
          final road = (step['name'] ?? '').toString();
          final meters = (step['distance'] as num?)?.toDouble() ?? 0;
          String instruction;
          if (type == 'arrive') {
            instruction = 'گەیشتیتە مەبەست';
          } else if (type == 'depart') {
            instruction = 'لە شوێنی ئێستا بەڕێ بکەوە';
          } else if (modifier.contains('left')) {
            instruction = 'بە لای چەپدا بچۆ';
          } else if (modifier.contains('right')) {
            instruction = 'بە لای ڕاستدا بچۆ';
          } else if (modifier == 'uturn') {
            instruction = 'سوڕانەوەی تەواو بکە';
          } else if (modifier == 'straight' || type == 'continue') {
            instruction = 'بە ڕاستەوە بەردەوام بە';
          } else if (type == 'roundabout' || type == 'rotary') {
            instruction = 'بچۆ ناو بازنەییەکە';
          } else {
            instruction = 'بەردەوام بە لەسەر ڕێگا';
          }
          final distance = meters >= 1000
              ? '${(meters / 1000).toStringAsFixed(1)} کیلۆمەتر'
              : '${meters.round()} مەتر';
          steps.add('$instruction${road.isNotEmpty ? ' — $road' : ''} · $distance');
        }
      }
      if (!mounted) return;
      setState(() {
        origin = start;
        routePoints = coordinates;
        routeSteps = steps;
        distanceKm = (route['distance'] as num).toDouble() / 1000;
        durationMinutes = (route['duration'] as num).toDouble() / 60;
        loading = false;
      });
      if (coordinates.isNotEmpty) {
        mapController.move(start, 10);
      }
    } catch (e) {
      if (mounted) setState(() { loading = false; error = e.toString().replaceFirst('Exception: ', ''); });
    } finally {
      _routeRequestInProgress = false;
    }
  }

  @override
  void dispose() {
    _routeRefreshTimer?.cancel();
    _positionSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final center = origin ?? widget.destination;
    return Scaffold(
      appBar: AppBar(title: const Text('ڕێنمایی ڕێگا'), backgroundColor: const Color(0xFF102238)),
      body: Stack(children: [
        FlutterMap(
          mapController: mapController,
          options: MapOptions(initialCenter: center, initialZoom: 9),
          children: [
            garageMapTileLayer(),
            if (routePoints.isNotEmpty)
              PolylineLayer(polylines: [Polyline(points: routePoints, strokeWidth: 5, color: const Color(0xFFFF8500))]),            MarkerLayer(markers: [
              if (origin != null) Marker(point: origin!, width: 46, height: 50,
                child: const Icon(Icons.local_shipping, color: Color(0xFF20C997), size: 40)),
              Marker(point: widget.destination, width: 46, height: 50,
                child: const Icon(Icons.location_pin, color: Color(0xFFFF8500), size: 44)),
            ]),
            const RichAttributionWidget(attributions: [TextSourceAttribution('© Mapbox'), TextSourceAttribution('© OpenStreetMap contributors')]),
          ],
        ),
        Positioned(left: 14, right: 14, bottom: 14,
          child: Card(color: const Color(0xFF102238), child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 330),
            child: SingleChildScrollView(padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('ڕێگا بۆ ${widget.cargoName}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
              if (loading) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Center(child: CircularProgressIndicator())),
              if (error != null) Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(error!, style: const TextStyle(color: Colors.orangeAccent))),
              if (!loading && error == null && distanceKm != null)
                Padding(padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                    Column(children: [const Icon(Icons.route, color: Color(0xFFFFA52F)),
                      Text('${distanceKm!.toStringAsFixed(1)} کیلۆمەتر')]),
                    Column(children: [const Icon(Icons.schedule, color: Color(0xFFFFA52F)),
                      Text('${durationMinutes!.round()} خولەک')]),
                  ])),
              if (!loading && error == null && routeSteps.isNotEmpty) ...[
                const Divider(color: Colors.white24),
                const Text('هەنگاوەکانی ڕێگا', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 5),
                ...routeSteps.map((step) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Icon(Icons.turn_right, color: Color(0xFFFFA52F), size: 18),
                    const SizedBox(width: 7),
                    Expanded(child: Text(step, style: const TextStyle(fontSize: 12, color: Colors.white))),
                  ]),
                )),
              ],
              FilledButton.icon(onPressed: loading ? null : _refreshRoute,
                icon: const Icon(Icons.my_location), label: const Text('نوێکردنەوەی شوێن و ڕێگا')),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: arrivalSaving ? null : _markArrived,
                icon: arrivalSaving
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.check_circle_outline),
                label: Text(arrivalSaving ? 'تۆمارکردن...' : (widget.isDeliveryRoute ? 'گەیشتم بە شوێنی گەیاندن' : 'گەیشتم بە شوێنی بار')),
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF16865B)),
              ),
              const Text('هێڵی نارنجی ڕێگای پێشنیارکراوە. GPS و ئینتەرنێت چالاک بکە.',
                textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, fontSize: 11)),
            ]),
          )))),
      ]),
    );
  }
}

class OfferTrackingMapScreen extends StatelessWidget {
  const OfferTrackingMapScreen({super.key, required this.offerId, required this.driverId, required this.destination, required this.cargoName});
  final String offerId;
  final String driverId;
  final LatLng destination;
  final String cargoName;

  Future<List<LatLng>> _roadRoute(LatLng start) async {
    final route = await _garageGetDrivingRoute(start, destination);
    final coords = (route['geometry']['coordinates'] as List);
    return coords.map((p) => LatLng((p[1] as num).toDouble(), (p[0] as num).toDouble())).toList();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('شوێنی شۆفێر — $cargoName')),
    body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('driver_locations').doc(driverId).snapshots(),
      builder: (context, snapshot) {
        final d = snapshot.data?.data();
        final lat = (d?['latitude'] as num?)?.toDouble();
        final lng = (d?['longitude'] as num?)?.toDouble();
        if (lat == null || lng == null) {
          return const Center(child: Text('چاوەڕێی ناردنی شوێنی شۆفێر بە GPS...'));
        }
        final driverPoint = LatLng(lat, lng);
        return FutureBuilder<List<LatLng>>(
          future: _roadRoute(driverPoint),
          builder: (context, routeSnapshot) => Stack(children: [
            FlutterMap(
              options: MapOptions(initialCenter: driverPoint, initialZoom: 14, minZoom: 4, maxZoom: 19),
              children: [
                garageMapTileLayer(),
                if (routeSnapshot.hasData && routeSnapshot.data!.isNotEmpty)
                  PolylineLayer(polylines: [Polyline(points: routeSnapshot.data!, strokeWidth: 6, color: const Color(0xFFFF8500))]),
                MarkerLayer(markers: [
                  Marker(point: driverPoint, width: 54, height: 58, child: const Icon(Icons.local_shipping, color: Color(0xFF20C997), size: 42)),
                  Marker(point: destination, width: 50, height: 54, child: const Icon(Icons.location_pin, color: Color(0xFFFF8500), size: 46)),
                ]),
                const RichAttributionWidget(attributions: [TextSourceAttribution('© Mapbox'), TextSourceAttribution('© OpenStreetMap contributors')]),
              ],
            ),
            if (routeSnapshot.connectionState == ConnectionState.waiting)
              const Positioned(top: 12, left: 12, child: Card(child: Padding(padding: EdgeInsets.all(8), child: Text('ڕێڕەو بار دەکرێت...')))),
            Positioned(left: 12, right: 12, bottom: 12,
              child: Card(color: const Color(0xFF102238), child: Padding(padding: const EdgeInsets.all(12),
                child: Text('شوێنی شۆفێر بە نوێبوونەوەی GPS پیشان دەدرێت. هێڵی نارنجی ڕێگای بۆ شوێنی بارەکەیە.',
                  style: const TextStyle(color: Colors.white), textAlign: TextAlign.center)))),
          ]),
        );
      },
    ),
  );
}

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key, required this.user, required this.arabic});
  final User user;
  final bool arabic;
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  final message = TextEditingController();
  bool sending = false;

  Future<void> sendReport() async {
    final value = message.text.trim();
    if (value.length < 5 || sending) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(widget.arabic
        ? 'يرجى كتابة رسالة لا تقل عن ٥ أحرف.' : 'تکایە نامەیەک بنووسە کە لانیکەم ٥ پیت بێت.')));
      return;
    }
    setState(() => sending = true);
    try {
      final profile = await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).get();
      final data = profile.data() ?? <String, dynamic>{};
      await FirebaseFirestore.instance.collection('reports').add({
        'userId': widget.user.uid,
        'userName': (data['name'] ?? data['username'] ?? widget.user.displayName ?? 'بەکارهێنەر').toString(),
        'userPhone': (data['phone'] ?? widget.user.phoneNumber ?? '').toString(),
        'userRole': (data['role'] ?? '').toString(),
        'message': value,
        'status': 'new',
        'createdAt': FieldValue.serverTimestamp(),
      });
      message.clear();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(widget.arabic
        ? 'تم إرسال رسالتك إلى إدارة GARAGE بنجاح.' : 'نامەکەت بە سەرکەوتوویی بۆ بەڕێوەبەرایەتی GARAGE نێردرا.')));
    } on FirebaseException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  void dispose() { message.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.arabic ? 'مراسلة الإدارة' : 'نامە بۆ ئەدمین')),
    body: ListView(padding: const EdgeInsets.all(18), children: [
      const SizedBox(height: 18),
      Icon(Icons.markunread_rounded, size: 64, color: Color(0xFFFF8500)),
      const SizedBox(height: 14),
      Text(widget.arabic ? 'أرسل تقريراً أو رسالة مباشرة إلى إدارة GARAGE.' : 'ڕاپۆرت یان نامەکەت ڕاستەوخۆ بۆ بەڕێوەبەرایەتی GARAGE بنێرە.',
        textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      const SizedBox(height: 22),
      TextField(controller: message, minLines: 5, maxLines: 9, maxLength: 2000,
        textAlign: widget.arabic ? TextAlign.right : TextAlign.right,
        decoration: InputDecoration(
          hintText: widget.arabic ? 'اكتب رسالتك أو تفاصيل المشكلة هنا...' : 'نامەکەت یان وردەکاری کێشەکە لێرە بنووسە...',
          alignLabelWithHint: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        )),
      const SizedBox(height: 12),
      FilledButton.icon(onPressed: sending ? null : sendReport,
        icon: sending ? const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2,color:Colors.white)) : const Icon(Icons.send_rounded),
        label: Text(sending ? (widget.arabic ? 'جارٍ الإرسال...' : 'لە ناردندایە...') : (widget.arabic ? 'إرسال إلى الإدارة' : 'ناردن بۆ ئەدمین'))),
    ]),
  );
}

class NotificationsScreen extends StatelessWidget {
  const NotificationsScreen({super.key, required this.user});
  final User user;

  Future<void> _open(BuildContext context, QueryDocumentSnapshot<Map<String, dynamic>> doc) async {
    final data = doc.data();
    await doc.reference.update({'read': true});
    if (data['type'] == 'driver_offer_response' || data['type'] == 'driver_offer_accepted') {
      final offerId = (data['offerId'] ?? '').toString();
      if (offerId.isEmpty || !context.mounted) return;
      final snap = await FirebaseFirestore.instance.collection('driver_offers').doc(offerId).get();
      if (!snap.exists || !context.mounted) return;
      final offer = snap.data() ?? <String, dynamic>{};
      final driverId = (offer['driverId'] ?? data['driverId'] ?? '').toString();
      final ownerId = (offer['ownerId'] ?? data['ownerId'] ?? '').toString();
      final ids = [driverId, ownerId]..sort();
      final chatId = ids.join('_');
      final isDriver = user.uid == driverId;
      showModalBottomSheet<void>(context: context, backgroundColor: const Color(0xFF102238),
        builder: (sheetContext) => SafeArea(child: Padding(padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('پێشنیاری باری ${offer['cargoKind'] ?? 'بار'}', style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            Text((data['message'] ?? 'پێشنیاری بار قبوڵ کراوە.').toString(), style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 14),
            FilledButton.icon(
              icon: const Icon(Icons.chat_bubble_outline),
              label: const Text('چات'),
              onPressed: () {
                Navigator.pop(sheetContext);
                Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                  user: user, chatId: chatId,
                  title: 'چات لەگەڵ ${isDriver ? (offer['ownerName'] ?? 'خاوەن بار') : (data['driverName'] ?? 'شۆفێر')}')));
              }),
            const SizedBox(height: 8),
            FilledButton.icon(
              icon: const Icon(Icons.map_outlined),
              label: const Text('نەخشە و ڕێڕەوی GPS'),
              onPressed: () {
                final pickup = offer['pickupLocation'];
                if (pickup is! Map || pickup['latitude'] is! num || pickup['longitude'] is! num) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('شوێنی بار لە نەخشەدا دیاری نەکراوە.')));
                  return;
                }
                Navigator.pop(sheetContext);
                final destination = LatLng((pickup['latitude'] as num).toDouble(), (pickup['longitude'] as num).toDouble());
                if (isDriver) {
                  Navigator.push(context, MaterialPageRoute(builder: (_) => CargoRouteScreen(
                    destination: destination, cargoName: (offer['cargoKind'] ?? 'بار').toString(),
                    cargoId: offerId, driverId: driverId, ownerId: ownerId, offerId: offerId)));
                } else {
                  Navigator.push(context, MaterialPageRoute(builder: (_) => OfferTrackingMapScreen(
                    offerId: offerId, driverId: driverId, destination: destination,
                    cargoName: (offer['cargoKind'] ?? 'بار').toString())));
                }
              }),
          ]),
        )));
      return;
    }
    if (data['type'] == 'driver_offer') {
      final offerId = (data['offerId'] ?? '').toString();
      if (offerId.isEmpty || !context.mounted) return;
      final offerSnap = await FirebaseFirestore.instance.collection('driver_offers').doc(offerId).get();
      if (!offerSnap.exists || !context.mounted) return;
      final offer = offerSnap.data() ?? <String, dynamic>{};
      showModalBottomSheet<void>(context: context, isScrollControlled: true,
        backgroundColor: const Color(0xFF102238),
        builder: (sheetContext) => SafeArea(child: Padding(padding: const EdgeInsets.all(18),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('پێشنیاری باری نوێ', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
            ListTile(title: const Text('خاوەن بار', style: TextStyle(color: Colors.white70)),
              subtitle: Text((offer['ownerName'] ?? '—').toString(), style: const TextStyle(color: Colors.white))),
            ListTile(title: const Text('جۆری بار', style: TextStyle(color: Colors.white70)),
              subtitle: Text((offer['cargoKind'] ?? '—').toString(), style: const TextStyle(color: Colors.white))),
            ListTile(title: const Text('وەسفی بار', style: TextStyle(color: Colors.white70)),
              subtitle: Text((offer['description'] ?? '—').toString(), style: const TextStyle(color: Colors.white))),
            ListTile(title: const Text('شوێنی بار', style: TextStyle(color: Colors.white70)),
              subtitle: Text((offer['pickupAddress'] ?? '—').toString(), style: const TextStyle(color: Colors.white))),
            ListTile(title: const Text('مەبەست', style: TextStyle(color: Colors.white70)),
              subtitle: Text((offer['destination'] ?? '—').toString(), style: const TextStyle(color: Colors.white))),
            Text('دۆخ: ${offer['status'] ?? 'pending'}', style: const TextStyle(color: Colors.white70)),
            if (offer['status'] == 'accepted') ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('چات لەگەڵ خاوەن بار'),
                onPressed: () {
                  final ownerId = (offer['ownerId'] ?? '').toString();
                  final ids = [user.uid, ownerId]..sort();
                  final chatId = ids.join('_');
                  Navigator.pop(sheetContext);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomScreen(
                    user: user, chatId: chatId,
                    title: 'چات لەگەڵ ${offer['ownerName'] ?? 'خاوەن بار'}',
                  )));
                },
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                icon: const Icon(Icons.map_outlined),
                label: const Text('کردنەوەی نەخشە و GPS'),
                onPressed: () {
                  final pickup = offer['pickupLocation'];
                  if (pickup is! Map || pickup['latitude'] is! num || pickup['longitude'] is! num) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('شوێنی بار لە نەخشەدا دیاری نەکراوە.')));
                    return;
                  }
                  final ownerId = (offer['ownerId'] ?? '').toString();
                  final destination = LatLng((pickup['latitude'] as num).toDouble(), (pickup['longitude'] as num).toDouble());
                  Navigator.pop(sheetContext);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => CargoRouteScreen(
                    destination: destination,
                    cargoName: (offer['cargoKind'] ?? 'بار').toString(),
                    cargoId: offerId,
                    driverId: user.uid,
                    ownerId: ownerId,
                    offerId: offerId,
                  )));
                },
              ),
            ],
            if (offer['status'] == 'pending') ...[
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: OutlinedButton(
                  onPressed: () async {
                    await FirebaseFirestore.instance.collection('driver_offers').doc(offerId).update({
                      'status': 'rejected', 'respondedAt': FieldValue.serverTimestamp(),
                    });
                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                  }, child: const Text('ڕەتکردنەوە'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(
                  onPressed: () async {
                    final ownerId = (offer['ownerId'] ?? '').toString();
                    final pickup = offer['pickupLocation'];
                    if (pickup is! Map || pickup['latitude'] is! num || pickup['longitude'] is! num) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('شوێنی بار لە نەخشەدا دیاری نەکراوە.')));
                      return;
                    }
                    await FirebaseFirestore.instance.collection('driver_offers').doc(offerId).update({
                      'status': 'accepted', 'respondedAt': FieldValue.serverTimestamp(),
                    });
                    final ids = [user.uid, ownerId]..sort();
                    final chatId = ids.join('_');
                    final driverProfileSnap = await FirebaseFirestore.instance.collection('users').doc(user.uid).get();
                    final driverProfile = driverProfileSnap.data() ?? <String, dynamic>{};
                    await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                      'participants': ids, 'type': 'direct', 'offerId': offerId,
                      'cargoTitle': offer['cargoKind'] ?? 'بار', 'cargoFrom': offer['pickupAddress'] ?? '',
                      'cargoTo': offer['destination'] ?? '', 'cargoOwnerId': ownerId,
                      'cargoOwnerName': offer['ownerName'] ?? '', 'cargoOwnerPhotoUrl': offer['ownerPhotoUrl'] ?? '',
                      'driverName': driverProfile['name'] ?? 'شۆفێر', 'driverPhotoUrl': driverProfile['photoUrl'] ?? '',
                      'updatedAt': FieldValue.serverTimestamp(),
                    }, SetOptions(merge: true));
                    final notice = {
                      'type': 'driver_offer_response', 'title': 'شۆفێر پێشنیاری بارەکەی قبوڵ کرد',
                      'message': '${driverProfile['name'] ?? 'شۆفێر'} پێشنیاری بارەکەت قبوڵ کرد. چات یان نەخشە هەڵبژێرە.',
                      'offerId': offerId, 'driverId': user.uid, 'ownerId': ownerId,
                      'driverName': driverProfile['name'] ?? 'شۆفێر', 'driverPhotoUrl': driverProfile['photoUrl'] ?? '',
                      'senderName': driverProfile['name'] ?? 'شۆفێر', 'senderPhotoUrl': driverProfile['photoUrl'] ?? '',
                      'read': false, 'createdAt': FieldValue.serverTimestamp(),
                    };
                    await FirebaseFirestore.instance.collection('users').doc(ownerId).collection('notifications').add(notice);
                    await FirebaseFirestore.instance.collection('users').doc(user.uid).collection('notifications').add({
                      ...notice,
                      'type': 'driver_offer_accepted',
                      'title': 'پێشنیاری بارەکەت قبوڵ کرا',
                      'message': 'پێشنیاری بارەکەت قبوڵ کرا. بۆ چات یان بینینی نەخشە کلیک بکە.',
                      'ownerId': ownerId, 'driverId': user.uid,
                      'senderName': offer['ownerName'] ?? 'خاوەن بار',
                      'senderPhotoUrl': offer['ownerPhotoUrl'] ?? '',
                      'read': false, 'createdAt': FieldValue.serverTimestamp(),
                    });
                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                    if (context.mounted) {
                      final destination = LatLng(
                        (pickup['latitude'] as num).toDouble(),
                        (pickup['longitude'] as num).toDouble(),
                      );
                      Navigator.push(context, MaterialPageRoute(builder: (_) => CargoRouteScreen(
                        destination: destination,
                        cargoName: (offer['cargoKind'] ?? 'بار').toString(),
                        cargoId: offerId,
                        driverId: user.uid,
                        ownerId: ownerId,
                        offerId: offerId,
                      )));
                    }
                   }, child: const Text('قبوڵکردن'))),
              ]),
            ],
          ]),
        )));
      return;
    }
    final cargoId = (data['cargoId'] ?? '').toString();
    if (cargoId.isEmpty || !context.mounted) return;
    final cargoSnap = await FirebaseFirestore.instance.collection('cargo').doc(cargoId).get();
    if (!cargoSnap.exists || !context.mounted) return;
    final cargo = cargoSnap.data() ?? <String, dynamic>{};
    if (data['type'] == 'cargo_request') {
      final driverId = (data['driverId'] ?? '').toString();
      if (driverId.isEmpty) return;
      final requestRef = FirebaseFirestore.instance.collection('cargo').doc(cargoId)
          .collection('requests').doc(driverId);
      final requestSnap = await requestRef.get();
      if (!requestSnap.exists || !context.mounted) return;
      final request = requestSnap.data() ?? <String, dynamic>{};
      final driverProfileSnap = await FirebaseFirestore.instance.collection('users').doc(driverId).get();
      final driverProfile = driverProfileSnap.data() ?? <String, dynamic>{};
      if (!context.mounted) return;
      showModalBottomSheet<void>(
        context: context, backgroundColor: const Color(0xFF102238),
        builder: (sheetContext) => SafeArea(child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('داواکاریی نوێی بار', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                backgroundImage: garageProfileImage((request['driverPhotoUrl'] ?? driverProfile['photoUrl'] ?? '').toString()),
                child: ((request['driverPhotoUrl'] ?? driverProfile['photoUrl'] ?? '').toString().isEmpty)
                    ? const Icon(Icons.person) : null,
              ),
              title: Text((request['driverName'] ?? driverProfile['name'] ?? 'شۆفێر').toString()),
              subtitle: Text('باری: ${cargo['kind'] ?? data['cargoTitle'] ?? 'بار'}\nلە: ${cargo['from'] ?? data['cargoFrom'] ?? '—'}\nبۆ: ${cargo['to'] ?? data['cargoTo'] ?? '—'}'),
            ),
            if (request['status'] == 'pending') Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: () async {
                  await requestRef.update({'status': 'rejected'});
                  await FirebaseFirestore.instance.collection('users').doc(driverId).collection('notifications').add({
                    'type': 'cargo_rejected', 'title': 'داواکارییەکەت ڕەتکرایەوە',
                    'message': 'خاوەن بار داواکارییەکەتی قبوڵ نەکرد.',
                    'cargoId': cargoId, 'driverId': driverId, 'ownerId': user.uid, 'read': false, 'createdAt': FieldValue.serverTimestamp(),
                  });
                  if (sheetContext.mounted) Navigator.pop(sheetContext);
                },
                child: const Text('ڕەتکردنەوە'),
              )),
              const SizedBox(width: 10),
              Expanded(child: FilledButton(
                onPressed: () async {
                  Navigator.pop(sheetContext);
                  await CargoDetailsScreen(user: user, cargoId: cargoId, cargo: cargo)._acceptRequest(context, requestRef);
                },
                child: const Text('پەسەندکردن'),
              )),
            ]) else
              Text('دۆخی داواکاری: ${request['status'] ?? 'نادیار'}'),
          ]),
        )),
      );
      return;
    }
    if (data['type'] == 'cargo_loaded') {
      final location = cargo['toLocation'] ?? data['toLocation'];
      if (location is Map && location['latitude'] is num && location['longitude'] is num) {
        Navigator.push(context, MaterialPageRoute(builder: (_) => CargoRouteScreen(
          destination: LatLng(
            (location['latitude'] as num).toDouble(),
            (location['longitude'] as num).toDouble(),
          ),
          cargoName: (cargo['kind'] ?? data['cargoTitle'] ?? 'بار').toString(),
          cargoId: cargoId,
          driverId: user.uid,
          ownerId: (cargo['ownerId'] ?? data['ownerId'] ?? '').toString(),
          isDeliveryRoute: true,
        )));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('شوێنی گەیاندنی بار لە نەخشەدا دیاری نەکراوە.')),
        );
      }
      return;
    }
    if (data['type'] == 'cargo_accepted') {
      final ownerId = (data['ownerId'] ?? cargo['ownerId'] ?? '').toString();
      final ids = [user.uid, ownerId]..sort();
      final chatId = ids.join('_');
      await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
        'participants': ids, 'cargoId': cargoId,
        'cargoFrom': cargo['from'] ?? data['cargoFrom'] ?? '',
        'cargoTo': cargo['to'] ?? data['cargoTo'] ?? '',
        'cargoTitle': cargo['kind'] ?? data['cargoTitle'] ?? 'بار',
        'cargoOwnerId': ownerId,
        'cargoOwnerName': cargo['ownerName'] ?? '',
        'cargoOwnerPhotoUrl': cargo['ownerPhotoUrl'] ?? '',
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (!context.mounted) return;
      final location = cargo['fromLocation'] ?? data['fromLocation'];
      if (location is Map && location['latitude'] is num && location['longitude'] is num) {
        Navigator.push(context, MaterialPageRoute(builder: (_) => CargoRouteScreen(
          destination: LatLng(
            (location['latitude'] as num).toDouble(),
            (location['longitude'] as num).toDouble(),
          ),
          cargoName: (cargo['kind'] ?? data['cargoTitle'] ?? 'بار').toString(),
          cargoId: cargoId,
          driverId: user.uid,
          ownerId: (cargo['ownerId'] ?? ownerId).toString(),
        )));
      } else {
        Navigator.push(context, MaterialPageRoute(builder: (_) => CargoDetailsScreen(
          user: user, cargoId: cargoId, cargo: cargo,
        )));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('شوێنی بار دیاری نەکراوە؛ تکایە لە خاوەن بار داوای دیاریکردنی بکە.')),
        );
      }
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (_) => CargoDetailsScreen(
        user: user, cargoId: cargoId, cargo: cargo)));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF071321),
    appBar: AppBar(title: const Text('ئاگادارکردنەوەکان')),
    body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('users').doc(user.uid)
        .collection('notifications').orderBy('createdAt', descending: true).snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('هەڵە: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final items = snapshot.data!.docs;
        if (items.isEmpty) return const Center(child: Text('هێشتا هیچ ئاگادارکردنەوەیەکت نییە.'));
        return ListView.builder(itemCount: items.length, itemBuilder: (context, index) {
          final doc = items[index]; final data = doc.data(); final unread = data['read'] != true;
          return Card(margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            color: unread ? const Color(0xFF263B55) : const Color(0xFF111F31),
            child: ListTile(
              leading: InkWell(
                borderRadius: BorderRadius.circular(28),
                onTap: () {
                  final profileId = (data['senderId'] ?? data['driverId'] ?? data['ownerId'] ?? '').toString();
                  if (profileId.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('پرۆفایلی نێرەر بەردەست نییە.')));
                    return;
                  }
                  Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: profileId, currentUser: user)));
                },
                child: CircleAvatar(
                  radius: 24,
                  backgroundColor: const Color(0xFFFF8500),
                  backgroundImage: garageProfileImage((data['ownerPhotoUrl'] ?? data['senderPhotoUrl'] ?? data['driverPhotoUrl'] ?? '').toString()),
                  child: ((data['ownerPhotoUrl'] ?? data['senderPhotoUrl'] ?? data['driverPhotoUrl'] ?? '').toString().isEmpty)
                    ? const Icon(Icons.person, color: Colors.white) : null,
                ),
              ),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if ((data['ownerName'] ?? data['senderName'] ?? data['driverName'] ?? '').toString().trim().isNotEmpty)
                    InkWell(
                      onTap: () {
                        final profileId = (data['senderId'] ?? data['driverId'] ?? data['ownerId'] ?? '').toString();
                        if (profileId.isNotEmpty) Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: profileId, currentUser: user)));
                      },
                      child: Text((data['ownerName'] ?? data['senderName'] ?? data['driverName']).toString(),
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFFFB15C), fontSize: 15, fontWeight: FontWeight.w900))),
                  Text((data['title'] ?? 'ئاگادارکردنەوە').toString(),
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: unread ? FontWeight.w900 : FontWeight.w600)),
                ],
              ),
              subtitle: Text((data['message'] ?? '').toString(),
                style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 13, height: 1.45)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(context, doc),
            ));
        });
      },
    ),
  );
}

class ChatRoomScreen extends StatefulWidget {
  const ChatRoomScreen({super.key, required this.user, required this.chatId, required this.title});
  final User user;
  final String chatId;
  final String title;

  @override
  State<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends State<ChatRoomScreen> {
  final message = TextEditingController();
  bool sending = false;
  final AudioRecorder recorder = AudioRecorder();
  final AudioPlayer audioPlayer = AudioPlayer();
  bool recording = false;
  bool uploadingVoice = false;
  String? playingVoiceId;
  DateTime? recordingStartedAt;

  Future<void> send() async {
    final value = message.text.trim();
    if (value.isEmpty || sending) return;
    setState(() => sending = true);
    try {
      final chat = FirebaseFirestore.instance.collection('chats').doc(widget.chatId);
      final chatSnapshot = await chat.get();
      final participants = List<String>.from(chatSnapshot.data()?['participants'] ?? <String>[]);
      final unread = Map<String, dynamic>.from(chatSnapshot.data()?['unreadCounts'] ?? <String, dynamic>{});
      for (final id in participants) { if (id != widget.user.uid) unread[id] = ((unread[id] as num?)?.toInt() ?? 0) + 1; }
      final chatData = chatSnapshot.data() ?? <String, dynamic>{};
      await chat.collection('messages').add({
        'senderId': widget.user.uid,
        'text': value,
        'cargoId': chatData['cargoId'],
        'cargoTitle': chatData['cargoTitle'],
        'cargoFrom': chatData['cargoFrom'],
        'cargoTo': chatData['cargoTo'],
        'createdAt': FieldValue.serverTimestamp(),
      });
      await chat.set({'lastMessage': value,'lastSenderId':widget.user.uid,'unreadCounts':unread,'hiddenFor': FieldValue.arrayRemove(participants),'updatedAt': FieldValue.serverTimestamp()}, SetOptions(merge: true));
      message.clear();
    } on FirebaseException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  void dispose() { message.dispose(); recorder.dispose(); audioPlayer.dispose(); super.dispose(); }

  Future<void> toggleVoiceRecording() async {
    if (recording) {
      await stopVoiceRecordingAndSend();
      return;
    }
    try {
      if (!await recorder.hasPermission()) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ڕێگەپێدانی مایکرۆفۆن پێویستە.')));
        return;
      }
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: 'garage_voice_${DateTime.now().millisecondsSinceEpoch}.m4a');
      if (mounted) setState(() { recording = true; recordingStartedAt = DateTime.now(); });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('دەستپێکردنی تۆمارکردن سەرکەوتوو نەبوو: $e')));
    }
  }

  Future<void> stopVoiceRecordingAndSend() async {
    if (!recording || uploadingVoice) return;
    setState(() { recording = false; uploadingVoice = true; });
    try {
      final path = await recorder.stop();
      if (path == null || path.isEmpty) throw Exception('فایلی دەنگ دروست نەبوو.');
      final audioFile = XFile(path, name: 'garage_voice_${DateTime.now().millisecondsSinceEpoch}.m4a', mimeType: 'audio/mp4');
      final duration = recordingStartedAt == null ? 0 : DateTime.now().difference(recordingStartedAt!).inSeconds;
      if (duration < 1) throw Exception('دەنگنامەکە زۆر کورتە.');
      final url = await uploadGarageImage(audioFile, folder: 'chat-audio');
      final chat = FirebaseFirestore.instance.collection('chats').doc(widget.chatId);
      final snap = await chat.get();
      final data = snap.data() ?? <String, dynamic>{};
      final participants = List<String>.from(data['participants'] ?? <String>[]);
      final unread = Map<String, dynamic>.from(data['unreadCounts'] ?? <String, dynamic>{});
      for (final id in participants) {
        if (id != widget.user.uid) unread[id] = ((unread[id] as num?)?.toInt() ?? 0) + 1;
      }
      await chat.collection('messages').add({
        'senderId': widget.user.uid,
        'type': 'voice',
        'audioUrl': url,
        'duration': duration,
        'text': '',
        'cargoId': data['cargoId'],
        'cargoTitle': data['cargoTitle'],
        'cargoFrom': data['cargoFrom'],
        'cargoTo': data['cargoTo'],
        'createdAt': FieldValue.serverTimestamp(),
      });
      await chat.set({
        'lastMessage': '🎤 دەنگنامە',
        'lastSenderId': widget.user.uid,
        'unreadCounts': unread,
        'hiddenFor': FieldValue.arrayRemove(participants),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('ناردنی دەنگنامە سەرکەوتوو نەبوو: $e')));
    } finally {
      if (mounted) setState(() { uploadingVoice = false; recordingStartedAt = null; });
    }
  }

  Future<void> playVoice(String id, String url) async {
    try {
      if (playingVoiceId == id) {
        await audioPlayer.stop();
        if (mounted) setState(() => playingVoiceId = null);
      } else {
        await audioPlayer.stop();
        if (mounted) setState(() => playingVoiceId = id);
        await audioPlayer.play(UrlSource(url));
        audioPlayer.onPlayerComplete.listen((_) {
          if (mounted) setState(() => playingVoiceId = null);
        });
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('پەخشکردنی دەنگنامە سەرکەوتوو نەبوو: $e')));
    }
  }



  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance.collection('chats').doc(widget.chatId).snapshots(),
            builder: (context, chatSnapshot) {
              final participants = List<String>.from(chatSnapshot.data?.data()?['participants'] ?? <String>[]);
              final peerId = participants.firstWhere((id) => id != widget.user.uid, orElse: () => '');
              if (peerId.isEmpty) {
                return Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis);
              }
              return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                stream: FirebaseFirestore.instance.collection('users').doc(peerId).snapshots(),
                builder: (context, profileSnapshot) {
                  final profile = profileSnapshot.data?.data() ?? <String, dynamic>{};
                  final peerName = (profile['name'] ?? profile['username'] ?? widget.title).toString();
                  final photo = (profile['photoUrl'] ?? '').toString();
                  return Row(
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(24),
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PublicUserProfileScreen(userId: peerId, currentUser: widget.user))),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          CircleAvatar(
                            radius: 19,
                            backgroundColor: const Color(0xFF263B55),
                            backgroundImage: garageProfileImage(photo),
                            child: photo.isEmpty ? const Icon(Icons.person, color: Colors.white70, size: 21) : null,
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(peerName, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                          ),
                        ]),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
        body: Column(
          children: [
            Expanded(
              child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: FirebaseFirestore.instance.collection('chats').doc(widget.chatId).collection('messages').orderBy('createdAt').snapshots(),
                builder: (context, snapshot) {
                  if (snapshot.hasError) return Center(child: Text('هەڵە: ${snapshot.error}'));
                  if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
                  final messages = snapshot.data!.docs;
                  if (messages.isEmpty) return const Center(child: Text('یەکەم پەیام بنێرە'));
                  return ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final data = messages[index].data();
                      final mine = data['senderId'] == widget.user.uid;
                      return Align(
                        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.all(12),
                          constraints: const BoxConstraints(maxWidth: 300),
                          decoration: BoxDecoration(
                            color: mine ? const Color(0xFF123B5A) : const Color(0xFFFF8500),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if ((data['cargoTitle'] ?? '').toString().isNotEmpty) ...[
                                Text('بار: ' + data['cargoTitle'].toString(), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w900)),
                                if ((data['cargoFrom'] ?? '').toString().isNotEmpty || (data['cargoTo'] ?? '').toString().isNotEmpty)
                                  Padding(padding: const EdgeInsets.only(top: 3, bottom: 6), child: Text(data['cargoFrom'].toString() + ' ← ' + data['cargoTo'].toString(), style: const TextStyle(color: Colors.white70, fontSize: 11))),
                              ],
                              if (data['type'] == 'voice' && (data['audioUrl'] ?? '').toString().isNotEmpty)
                                Row(mainAxisSize: MainAxisSize.min, children: [
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => playVoice(messages[index].id, data['audioUrl'].toString()),
                                    icon: Icon(playingVoiceId == messages[index].id ? Icons.stop_circle_rounded : Icons.play_circle_fill_rounded, color: Colors.white, size: 34),
                                  ),
                                  Text('دەنگنامە  •  ${data['duration'] ?? 0} چرکە', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                                ])
                              else
                                Text(data['text'] ?? '', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    if (recording || uploadingVoice)
                      Expanded(child: Text(uploadingVoice ? 'دەنگنامەکە دەنێردرێت...' : 'تۆمارکردنی دەنگنامە... بۆ وەستاندن دووبارە کلیک بکە', style: const TextStyle(color: Color(0xFFFFA12B), fontWeight: FontWeight.w700)))
                    else
                      Expanded(child: TextField(controller: message, minLines: 1, maxLines: 4, decoration: const InputDecoration(hintText: 'پەیامەکەت بنووسە...', border: OutlineInputBorder()))),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: recording ? 'وەستاندن و ناردن' : 'تۆمارکردنی دەنگنامە',
                      onPressed: uploadingVoice ? null : toggleVoiceRecording,
                      icon: Icon(recording ? Icons.stop_circle_rounded : Icons.mic_rounded, color: recording ? Colors.redAccent : const Color(0xFFFF9828), size: 29),
                    ),
                    IconButton(onPressed: sending || recording || uploadingVoice ? null : send, icon: const Icon(Icons.send, color: Color(0xFF087F8C))),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
}

class DriverRegistrationScreen extends StatefulWidget {
  const DriverRegistrationScreen({super.key, required this.user});
  final User user;
  @override
  State<DriverRegistrationScreen> createState() => _DriverRegistrationScreenState();
}
class _DriverRegistrationScreenState extends State<DriverRegistrationScreen> {
  IraqPlace? currentPlace;
  IraqPlace? destinationPlace;
  final phone = TextEditingController();
  final model = TextEditingController();
  final otherBrand = TextEditingController();
  XFile? selectedPhoto;
  String vehicle = 'بارهەڵگری ١٨ تەن';
  String brand = 'Volvo';
  String year = '2020';
  bool saving = false;
  String? error;

  static const truckBrands = [
    'Volvo', 'Renault', 'DAF', 'Mercedes-Benz', 'Scania',
    'MAN', 'Iveco', 'Isuzu', 'Hino', 'جۆری تر',
  ];

  Future<void> _pickDriverPhoto() async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 78,
        maxWidth: 1200,
        maxHeight: 1200,
      );
      if (picked != null && mounted) setState(() => selectedPhoto = picked);
    } catch (e) {
      if (mounted) setState(() => error = 'نەتوانرا وێنە هەڵبژێردرێت: $e');
    }
  }
  static const vehicles = [
    'پیکاپ', 'تریلەی تەخت', 'تریلەی بارە قورسەکان', 'تریلەی ساردکەرەوە',
    'تریلەی چادر', 'بارهەڵگری ١٨ تەن', 'بارهەڵگری ١٠ تەن',
    'بارهەڵگری ٦ تەن', 'بارهەڵگری ٢ تەن',
  ];
  @override
  void initState() { super.initState(); _loadPhone(); }
  Future<void> _loadPhone() async {
    try {
      final profile = await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).get();
      if (mounted) phone.text = (profile.data()?['phone'] ?? widget.user.phoneNumber ?? '').toString();
    } catch (_) {}
  }
  Future<void> _pickLocation({required bool current}) async {
    final picked = await Navigator.push<IraqPlace>(context, MaterialPageRoute(
      builder: (_) => CargoLocationPicker(
        initial: current ? currentPlace : destinationPlace,
        title: current ? 'شوێنی ئێستا' : 'شوێنی مەبەست',
      ),
    ));
    if (picked == null || !mounted) return;
    setState(() {
      if (current) { currentPlace = picked; } else { destinationPlace = picked; }
      error = null;
    });
  }
  Future<void> _save() async {
    if (currentPlace == null || destinationPlace == null || phone.text.trim().isEmpty) {
      setState(() => error = 'شوێنی ئێستا، شوێنی مەبەست و ژمارەی تەلەفۆن دیاری بکە.');
      return;
    }
    setState(() { saving = true; error = null; });
    try {
      final profileSnap = await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).get();
      final profile = profileSnap.data() ?? <String, dynamic>{};
      final driverPhotoUrl = selectedPhoto == null
          ? (profile['photoUrl'] ?? '').toString()
          : await uploadGarageImage(selectedPhoto!, folder: 'drivers');
      final locationData = <String, dynamic>{
        'userId': widget.user.uid, 'name': profile['name'] ?? 'شۆفێر',
        'photoUrl': driverPhotoUrl,
        'latitude': currentPlace!.lat, 'longitude': currentPlace!.lng,
        'currentGovernorate': currentPlace!.governorate, 'currentCity': currentPlace!.city,
        'destination': destinationPlace!.governorate + ' - ' + destinationPlace!.city,
        'destinationLatitude': destinationPlace!.lat, 'destinationLongitude': destinationPlace!.lng,
        'destinationGovernorate': destinationPlace!.governorate, 'destinationCity': destinationPlace!.city,
        'phone': phone.text.trim(), 'vehicle': vehicle,
        'manufacturer': brand == 'جۆری تر' ? otherBrand.text.trim() : brand,
        'model': model.text.trim(), 'year': year,
        'useGps': false, 'availableForCargo': true,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).set({
        'phone': phone.text.trim(), 'role': 'driver', 'photoUrl': driverPhotoUrl,
        'vehicle': vehicle,
        'manufacturer': brand == 'جۆری تر' ? otherBrand.text.trim() : brand,
        'model': model.text.trim(), 'year': year,
      }, SetOptions(merge: true));
      await FirebaseFirestore.instance.collection('driver_locations').doc(widget.user.uid)
        .set(locationData, SetOptions(merge: true));
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(
        builder: (_) => DriverSetupScreen(user: widget.user),
      ));
    } on FirebaseException catch (e) {
      if (mounted) setState(() => error = e.message ?? e.code);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
  Widget _locationTile({required String title, required String hint, required IraqPlace? place, required VoidCallback onTap, required IconData icon}) {
    return Card(color: const Color(0xFF111F31), child: ListTile(
      onTap: saving ? null : onTap,
      leading: Icon(icon, color: const Color(0xFFFFA12B), size: 28),
      title: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
      subtitle: Text(place == null ? hint : place.governorate + ' - ' + place.city, style: const TextStyle(color: Colors.white70)),
      trailing: const Icon(Icons.map_outlined, color: Color(0xFFFFA12B)),
    ));
  }
  @override
  void dispose() {
    phone.dispose();
    model.dispose();
    otherBrand.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('تۆمارکردنی شۆفێر')),
    body: ListView(padding: const EdgeInsets.all(16), children: [
      const Text('زانیاری شۆفێر', style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold, color: Colors.white)),
      const SizedBox(height: 12),
      InkWell(
        onTap: saving ? null : _pickDriverPhoto,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF142338),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFF314257)),
          ),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 82,
                height: 82,
                child: selectedPhoto == null
                    ? const ColoredBox(
                        color: Color(0xFF20344C),
                        child: Icon(Icons.local_shipping_rounded, color: Color(0xFFFFA12B), size: 38),
                      )
                    : FutureBuilder<Uint8List>(
                        future: selectedPhoto!.readAsBytes(),
                        builder: (context, snapshot) => snapshot.hasData
                            ? Image.memory(snapshot.data!, fit: BoxFit.cover)
                            : const Center(child: CircularProgressIndicator()),
                      ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('وێنەی بارهەڵگر', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              const SizedBox(height: 5),
              Text(selectedPhoto == null ? 'وێنە لە گەلەری هەڵبژێرە' : 'وێنە هەڵبژێردرا؛ بۆ گۆڕین کلیک بکە',
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ])),
            const Icon(Icons.photo_library_outlined, color: Color(0xFFFFA12B)),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      const SizedBox(height: 6),
      const Text('شوێنی ئێستا و شوێنی مەبەست دیاری بکە، پاشان زانیارییەکانی شۆفێر تەواو بکە.', style: TextStyle(color: Colors.white70)),
      const SizedBox(height: 14),
      _locationTile(title: 'شوێنی ئێستا', hint: 'GPS یان دیاریکردنی دەستی لە نەخشە',
        place: currentPlace, icon: Icons.my_location, onTap: () => _pickLocation(current: true)),
      _locationTile(title: 'شوێنی مەبەست', hint: 'شوێنی گەیشتن لە نەخشە دیاری بکە',
        place: destinationPlace, icon: Icons.flag_outlined, onTap: () => _pickLocation(current: false)),
      const SizedBox(height: 12),
      TextField(controller: phone, keyboardType: TextInputType.phone, style: const TextStyle(color: Colors.white),
        decoration: const InputDecoration(labelText: 'ژمارەی تەلەفۆن', prefixIcon: Icon(Icons.phone_outlined))),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: vehicle, isExpanded: true, dropdownColor: const Color(0xFF17283B),
        decoration: const InputDecoration(labelText: 'جۆری بارهەڵگر', prefixIcon: Icon(Icons.local_shipping_outlined)),
        items: vehicles.map((v) => DropdownMenuItem(value: v, child: Text(v, style: const TextStyle(color: Colors.white)))).toList(),
        onChanged: saving ? null : (v) => setState(() => vehicle = v ?? vehicle),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: brand, isExpanded: true, dropdownColor: const Color(0xFF17283B),
        decoration: const InputDecoration(labelText: 'کۆمپانیای بارهەڵگر', prefixIcon: Icon(Icons.business_outlined)),
        items: truckBrands.map((v) => DropdownMenuItem(value: v, child: Text(v, style: const TextStyle(color: Colors.white)))).toList(),
        onChanged: saving ? null : (v) => setState(() => brand = v ?? brand),
      ),
      if (brand == 'جۆری تر') ...[
        const SizedBox(height: 12),
        TextField(controller: otherBrand, style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(labelText: 'ناوی کۆمپانیا', prefixIcon: Icon(Icons.edit_outlined))),
      ],
      const SizedBox(height: 12),
      TextField(controller: model, style: const TextStyle(color: Colors.white),
        decoration: const InputDecoration(labelText: 'مۆدێلی بارهەڵگر', hintText: 'نموونە: FH, Actros, XF ...', prefixIcon: Icon(Icons.local_shipping_outlined))),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        value: year, isExpanded: true, dropdownColor: const Color(0xFF17283B),
        decoration: const InputDecoration(labelText: 'ساڵی دروستکردن', prefixIcon: Icon(Icons.calendar_month_outlined)),
        items: List.generate(48, (i) => (2027 - i).toString())
            .map((v) => DropdownMenuItem(value: v, child: Text(v, style: const TextStyle(color: Colors.white)))).toList(),
        onChanged: saving ? null : (v) => setState(() => year = v ?? year),
      ),
      if (error != null) Padding(padding: const EdgeInsets.only(top: 12),
        child: Text(error!, style: const TextStyle(color: Colors.redAccent))),
      const SizedBox(height: 18),
      FilledButton.icon(onPressed: saving ? null : _save,
        icon: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check_circle_outline),
        label: Text(saving ? 'تۆمار دەکرێت...' : 'تۆمارکردن و چوونە سەر نەخشە')),
    ]),
  );
}

class DriverSetupScreen extends StatelessWidget {
  const DriverSetupScreen({super.key, required this.user});
  final User user;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('زانیاری شۆفێر')),
    body: SafeArea(child: LocationInfoScreen(user: user)),
  );
}

class LocationInfoScreen extends StatefulWidget {
  const LocationInfoScreen({super.key, required this.user});
  final User user;
  @override
  State<LocationInfoScreen> createState() => _LocationInfoScreenState();
}
class _LocationInfoScreenState extends State<LocationInfoScreen> {
  final mapController = MapController();
  LatLng? currentPosition;
  bool loading = false;
  bool availableForCargo = false;
  String selectedMapCategory = 'all';
  String? error;
  StreamSubscription<Position>? _driverLocationSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreDriverSession());
  }

  Future<void> _restoreDriverSession() async {
    try {
      final saved = await FirebaseFirestore.instance
          .collection('driver_locations').doc(widget.user.uid).get();
      if (!mounted) return;
      final data = saved.data();
      if (saved.exists && data != null &&
          data['availableForCargo'] == true &&
          data['latitude'] is num && data['longitude'] is num) {
        final point = LatLng(
          (data['latitude'] as num).toDouble(),
          (data['longitude'] as num).toDouble(),
        );
        setState(() {
          currentPosition = point;
          availableForCargo = true;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) mapController.move(point, 13);
        });
        if (data['useGps'] == true) {
          await _startDriverLocationTracking(data);
        }
        return;
      }
      if (mounted) await shareLocation();
    } catch (e) {
      if (mounted) setState(() => error = 'زانیاری شۆفێر نەخوێندرایەوە: $e');
    }
  }

  @override
  void dispose() {
    _driverLocationSubscription?.cancel();
    super.dispose();
  }

  Future<void> _startDriverLocationTracking(Map<String, dynamic> locationData) async {
    await _driverLocationSubscription?.cancel();
    if (locationData['useGps'] != true) return;
    const settings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 15,
    );
    _driverLocationSubscription = Geolocator.getPositionStream(locationSettings: settings).listen(
      (position) async {
        if (!mounted || !availableForCargo) return;
        final point = LatLng(position.latitude, position.longitude);
        setState(() => currentPosition = point);
        try {
          await FirebaseFirestore.instance.collection('driver_locations').doc(widget.user.uid).set({
            ...locationData,
            'userId': widget.user.uid,
            'latitude': position.latitude,
            'longitude': position.longitude,
            'availableForCargo': true,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        } catch (e) {
          debugPrint('GARAGE driver GPS update failed: $e');
        }
      },
      onError: (e) {
        if (mounted) setState(() => error = 'نوێکردنەوەی GPS ـی شۆفێر سەرکەوتوو نەبوو: $e');
      },
    );
  }

  Future<void> setCargoAvailability(bool value) async {
    if (!value) {
      await _driverLocationSubscription?.cancel();
      _driverLocationSubscription = null;
      setState(() { availableForCargo = false; error = null; });
      try {
        await FirebaseFirestore.instance.collection('driver_locations').doc(widget.user.uid).delete();
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لە ئێستاوە لە نەخشەدا وەک شۆفێری بەردەست نیشان نادرێیت.')),
        );
      } catch (e) {
        if (mounted) setState(() { availableForCargo = true; error = e.toString(); });
      }
      return;
    }
    await shareLocation();
  }

  Future<Map<String, dynamic>?> _askDriverDetails() async {
    IraqPlace? currentPlace;
    IraqPlace? destinationPlace;
    bool useGpsLocation = false;
    final phone = TextEditingController();
    String vehicle = 'بارهەڵگری ١٨ تۆن';
    try {
      final profile = await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).get();
      phone.text = (profile.data()?['phone'] ?? '').toString();
      if (!mounted) return null;

      // Open the map picker directly; GPS remains available inside the picker.
      // This removes the extra GPS/manual-choice popup when entering the map.
      currentPlace = await Navigator.push<IraqPlace>(context,
        MaterialPageRoute(builder: (_) => const CargoLocationPicker(title: 'شوێنی ئێستات دیاری بکە')));
      if (currentPlace == null || !mounted) return null;

      destinationPlace = await Navigator.push<IraqPlace>(context,
        MaterialPageRoute(builder: (_) => const CargoLocationPicker(title: 'بۆ کوێ دەچیت؟')));
      if (destinationPlace == null || !mounted) return null;

      return await showDialog<Map<String, dynamic>>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(builder: (context, refresh) => AlertDialog(
          backgroundColor: const Color(0xFF102238),
          title: const Text('زانیاری شۆفێر', style: TextStyle(color: Colors.white)),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.my_location, color: Color(0xFFFFA12B)),
              title: const Text('شوێنی ئێستا', style: TextStyle(color: Colors.white)),
              subtitle: Text('${currentPlace!.governorate} - ${currentPlace!.city}', style: const TextStyle(color: Colors.white70)),
              trailing: IconButton(icon: const Icon(Icons.edit_location_alt, color: Color(0xFFFFA12B)),
                onPressed: () async {
                  final picked = await Navigator.push<IraqPlace>(context,
                    MaterialPageRoute(builder: (_) => CargoLocationPicker(initial: currentPlace, title: 'گۆڕینی شوێنی ئێستا')));
                  if (picked != null) refresh(() => currentPlace = picked);
                }),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.flag, color: Color(0xFFFFA12B)),
              title: const Text('شوێنی مەبەست', style: TextStyle(color: Colors.white)),
              subtitle: Text('${destinationPlace!.governorate} - ${destinationPlace!.city}', style: const TextStyle(color: Colors.white70)),
              trailing: IconButton(icon: const Icon(Icons.edit_location_alt, color: Color(0xFFFFA12B)),
                onPressed: () async {
                  final picked = await Navigator.push<IraqPlace>(context,
                    MaterialPageRoute(builder: (_) => CargoLocationPicker(initial: destinationPlace, title: 'گۆڕینی شوێنی مەبەست')));
                  if (picked != null) refresh(() => destinationPlace = picked);
                }),
            ),
            const SizedBox(height: 8),
            TextField(controller: phone, keyboardType: TextInputType.phone, style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(labelText: 'ژمارەی تەلەفۆن')),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: vehicle,
              isExpanded: true,
              dropdownColor: const Color(0xFF17283B),
              decoration: const InputDecoration(labelText: 'جۆری ئۆتۆمبێل'),
              items: const [
                'Pickup', 'ترێلەی تەخت', 'ترێلەی بارە قورسەکان', 'ترێلەی ساردکەرەوە',
                'ترێلەی چادر', 'بارهەڵگری ١٨ تۆن', 'بارهەڵگری ١٠ تۆن',
                'بارهەڵگری ٦ تۆن', 'بارهەڵگری ٢ تۆن'
              ].map((v) => DropdownMenuItem(value: v, child: Text(v, style: const TextStyle(color: Colors.white)))).toList(),
              onChanged: (v) => refresh(() => vehicle = v ?? vehicle),
            ),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('پاشگەزبوونەوە')),
            FilledButton(onPressed: () {
              if (phone.text.trim().isEmpty) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ژمارەی تەلەفۆن پڕ بکەرەوە.')));
                return;
              }
              Navigator.pop(dialogContext, {
                'currentLatitude': currentPlace!.lat,
                'currentLongitude': currentPlace!.lng,
                'currentGovernorate': currentPlace!.governorate,
                'currentCity': currentPlace!.city,
                'destination': '${destinationPlace!.governorate} - ${destinationPlace!.city}',
                'destinationLatitude': destinationPlace!.lat,
                'destinationLongitude': destinationPlace!.lng,
                'destinationGovernorate': destinationPlace!.governorate,
                'destinationCity': destinationPlace!.city,
                'phone': phone.text.trim(),
                'vehicle': vehicle,
                'useGps': useGpsLocation,
              });
            }, child: const Text('تۆمارکردن')),
          ],
        )),
      );
    } finally {
      phone.dispose();
    }
  }

  Future<void> shareLocation() async {
    setState(() { loading = true; error = null; });
    try {
      final details = await _askDriverDetails();
      if (details == null) return;
      final lat = (details['currentLatitude'] as num).toDouble();
      final lng = (details['currentLongitude'] as num).toDouble();
      final driverProfile = await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).get();
      final driverProfileData = driverProfile.data() ?? <String, dynamic>{};
      final locationData = <String, dynamic>{
        'userId': widget.user.uid,
        'name': driverProfileData['name'] ?? 'شۆفێر',
        'photoUrl': driverProfileData['photoUrl'] ?? '',
        'latitude': lat,
        'longitude': lng,
        'currentGovernorate': details['currentGovernorate'],
        'currentCity': details['currentCity'],
        'destination': details['destination'],
        'destinationLatitude': details['destinationLatitude'],
        'destinationLongitude': details['destinationLongitude'],
        'destinationGovernorate': details['destinationGovernorate'],
        'destinationCity': details['destinationCity'],
        'phone': details['phone'],
        'vehicle': details['vehicle'],
        'useGps': details['useGps'] == true,
        'availableForCargo': true,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      await FirebaseFirestore.instance.collection('driver_locations').doc(widget.user.uid)
        .set(locationData, SetOptions(merge: true));
      if (!mounted) return;
      setState(() {
        currentPosition = LatLng(lat, lng);
        availableForCargo = true;
      });
      mapController.move(LatLng(lat, lng), 15);
      if (details['useGps'] == true) {
        await _startDriverLocationTracking(locationData);
      } else {
        await _driverLocationSubscription?.cancel();
        _driverLocationSubscription = null;
      }
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('شوێنی ئێستا و مەبەستت تۆمار کران.')));
    } catch (e) {
      if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _showDriverOfferForm(String driverId, Map<String, dynamic> driverData) async {
    final description = TextEditingController();
    final kind = TextEditingController();
    final pickup = TextEditingController();
    final destination = TextEditingController();
    IraqPlace? pickupPlace;
    bool sending = false;
    try {
      await showModalBottomSheet<void>(
        context: context, isScrollControlled: true, backgroundColor: const Color(0xFF102238),
        builder: (sheetContext) => StatefulBuilder(builder: (sheetContext, refresh) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(sheetContext).viewInsets.bottom + 18),
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('پێشنیاری بار بۆ شۆفێر', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 14),
                TextField(controller: kind, style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'جۆری بار')),
                const SizedBox(height: 10),
                TextField(controller: description, minLines: 2, maxLines: 4, style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'وەسفی بار و تێبینییەکان')),
                const SizedBox(height: 10),
                TextField(controller: destination, style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'شوێنی گەیاندن / مەبەست')),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: sending ? null : () async {
                    final selected = await Navigator.push<IraqPlace>(sheetContext,
                      MaterialPageRoute(builder: (_) => CargoLocationPicker(initial: pickupPlace)));
                    if (selected != null) refresh(() { pickupPlace = selected; pickup.text = '${selected.governorate} - ${selected.city}'; });
                  },
                  icon: const Icon(Icons.map_outlined),
                  label: Text(pickupPlace == null ? 'شوێنی بار لەسەر نەخشە دیاری بکە' : 'شوێنی بار: ${pickup.text}'),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: sending ? null : () async {
                    if (kind.text.trim().isEmpty || description.text.trim().isEmpty || pickupPlace == null) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('جۆری بار، وەسف و شوێنی بار پڕ بکەرەوە.')));
                      return;
                    }
                    refresh(() => sending = true);
                    try {
                      final ownerSnap = await FirebaseFirestore.instance.collection('users').doc(widget.user.uid).get();
                      final owner = ownerSnap.data() ?? <String, dynamic>{};
                      final offerRef = FirebaseFirestore.instance.collection('driver_offers').doc();
                      final offer = <String, dynamic>{
                        'offerId': offerRef.id, 'ownerId': widget.user.uid, 'driverId': driverId,
                        'ownerName': owner['name'] ?? 'خاوەن بار', 'ownerPhone': owner['phone'] ?? '',
                         'ownerPhotoUrl': owner['photoUrl'] ?? '',
                        'cargoKind': kind.text.trim(), 'description': description.text.trim(),
                        'pickupAddress': pickup.text, 'pickupLocation': {
                          'latitude': pickupPlace!.lat, 'longitude': pickupPlace!.lng,
                          'governorate': pickupPlace!.governorate, 'city': pickupPlace!.city,
                        },
                        'destination': destination.text.trim(), 'status': 'pending',
                        'createdAt': FieldValue.serverTimestamp(),
                      };
                      await offerRef.set(offer);
                      await FirebaseFirestore.instance.collection('users').doc(driverId)
                        .collection('notifications').add({
                          'type': 'driver_offer', 'title': 'پێشنیاری باری نوێ',
                          'message': '${owner['name'] ?? 'خاوەن بار'} پێشنیاری باری ${kind.text.trim()}ی بۆ ناردوویت.',
                          'ownerName': owner['name'] ?? 'خاوەن بار', 'ownerPhotoUrl': owner['photoUrl'] ?? '',
                           'offerId': offerRef.id, 'driverId': driverId, 'ownerId': widget.user.uid,
                          'cargoKind': kind.text.trim(), 'description': description.text.trim(),
                          'pickupAddress': pickup.text, 'pickupLocation': offer['pickupLocation'],
                          'destination': destination.text.trim(), 'read': false,
                          'createdAt': FieldValue.serverTimestamp(),
                        });
                      if (sheetContext.mounted) Navigator.pop(sheetContext);
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('پێشنیاری بار بۆ شۆفێر نێردرا.')));
                    } on FirebaseException catch (e) {
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
                      refresh(() => sending = false);
                    } catch (e) {
                      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
                      refresh(() => sending = false);
                    }
                  },
                  child: sending ? const CircularProgressIndicator() : const Text('ناردنی پێشنیار'),
                ),
              ],
            )),
          ),
        )),
      );
    } finally {
      description.dispose(); kind.dispose(); pickup.dispose(); destination.dispose();
    }
  }

  Future<void> _showCargoMapDetails(QueryDocumentSnapshot<Map<String, dynamic>> doc) async {
    final data = doc.data();
    final ownerId = (data['ownerId'] ?? '').toString();
    final ownerName = (data['ownerName'] ?? 'خاوەنی بار').toString();
    final ownerPhotoUrl = (data['ownerPhotoUrl'] ?? '').toString();
    final phone = (data['phone'] ?? '').toString().trim();
    final title = (data['kind'] ?? data['vehicle'] ?? 'بار').toString();
    final photoUrl = (data['photoUrl'] ?? '').toString().trim();
    final from = (data['from'] ?? '').toString();
    final to = (data['to'] ?? '').toString();
    final weight = (data['weight'] ?? '').toString().trim();
    final notes = (data['notes'] ?? '').toString().trim();

    Widget detail(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
        const SizedBox(height: 2),
        Text(value.isEmpty ? '—' : value,
          style: const TextStyle(color: Colors.white, fontSize: 16)),
      ]),
    );

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF102238),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16,
            MediaQuery.of(sheetContext).viewInsets.bottom + 12),
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (photoUrl.isNotEmpty) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: Image.network(photoUrl, width: double.infinity, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        height: 150, color: const Color(0xFF20344C),
                        alignment: Alignment.center,
                        child: const Icon(Icons.image_not_supported_outlined, color: Colors.white54, size: 40))),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: ownerId.isEmpty ? null : () {
                  Navigator.pop(sheetContext);
                  Navigator.push(context, MaterialPageRoute(builder: (_) =>
                    PublicUserProfileScreen(userId: ownerId, currentUser: widget.user)));
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Row(children: [
                    CircleAvatar(radius: 22, backgroundColor: const Color(0xFF263B55),
                      backgroundImage: garageProfileImage(ownerPhotoUrl),
                      child: ownerPhotoUrl.isEmpty ? const Icon(Icons.person, color: Colors.white70) : null),
                    const SizedBox(width: 10),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('خاوەن بار', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      Text(ownerName, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
                      const Text('کلیک بکە بۆ بینینی پرۆفایل',
                        style: TextStyle(color: Color(0xFFFFA12B), fontSize: 11)),
                    ])),
                    const Icon(Icons.open_in_new, color: Color(0xFFFFA12B), size: 18),
                  ]),
                ),
              ),
              const Divider(color: Colors.white24, height: 12),
              detail('شوێنی بار', from),
              detail('شوێنی گەیشتن', to),
              if (weight.isNotEmpty) detail('کێش', weight),
              if (notes.isNotEmpty) detail('تێبینی', notes),
              const SizedBox(height: 8),
              Row(
                textDirection: TextDirection.ltr,
                mainAxisAlignment: MainAxisAlignment.start,
                children: [
                  Tooltip(message: 'چات', child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48), padding: const EdgeInsets.all(11),
                      foregroundColor: const Color(0xFFFFA12B),
                      side: const BorderSide(color: Color(0xFFFFA12B))),
                    onPressed: ownerId.isEmpty || ownerId == widget.user.uid ? null : () async {
                      final ids = [widget.user.uid, ownerId]..sort();
                      final chatId = ids.join('_');
                      await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                        'participants': ids, 'type': 'direct', 'cargoId': doc.id,
                        'cargoTitle': title, 'ownerId': ownerId, 'ownerName': ownerName,
                        'updatedAt': FieldValue.serverTimestamp(),
                      }, SetOptions(merge: true));
                      if (!sheetContext.mounted) return;
                      Navigator.pop(sheetContext);
                      Navigator.push(context, MaterialPageRoute(builder: (_) =>
                        ChatRoomScreen(user: widget.user, chatId: chatId, title: 'چات لەگەڵ $ownerName')));
                    },
                    child: const Icon(Icons.message_outlined, size: 22),
                  )),
                  const SizedBox(width: 8),
                  Tooltip(message: 'تەلەفۆن', child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48), padding: const EdgeInsets.all(11),
                      foregroundColor: const Color(0xFFFFA12B),
                      side: const BorderSide(color: Color(0xFFFFA12B))),
                    onPressed: phone.isEmpty ? null : () async {
                      final uri = Uri(scheme: 'tel', path: phone);
                      if (await canLaunchUrl(uri)) {
                        await launchUrl(uri);
                      } else if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('نەتوانرا ئەپی تەلەفۆن بکرێتەوە.')));
                      }
                    },
                    child: const Icon(Icons.phone_outlined, size: 22),
                  )),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFFF8500),
                        foregroundColor: Colors.white,
                        minimumSize: const Size(double.infinity, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 16)),
                      onPressed: ownerId.isEmpty || ownerId == widget.user.uid ? null : () async {
                        Navigator.pop(sheetContext);
                        await CargoDetailsScreen(user: widget.user, cargoId: doc.id, cargo: data).request(context);
                      },
                      child: const Text('داواکردن', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ],
          )),
        ),
      ),
    );
  }

  void _showCargoGroup(List<QueryDocumentSnapshot<Map<String, dynamic>>> cargos) {
    showModalBottomSheet<void>(context: context, backgroundColor: const Color(0xFF102238), isScrollControlled: true,
      builder: (sheetContext) => SafeArea(child: Padding(padding: const EdgeInsets.all(18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('بارە بەردەستەکان (' + cargos.length.toString() + ')',
            style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Flexible(child: ListView.separated(shrinkWrap: true, itemCount: cargos.length,
            separatorBuilder: (_, __) => const Divider(color: Colors.white24),
            itemBuilder: (_, index) {
              final doc = cargos[index];
              final cargo = doc.data();
              return ListTile(contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(backgroundColor: Color(0xFFFF8500), child: Icon(Icons.inventory_2, color: Colors.white)),
                title: Text(cargo['kind']?.toString() ?? 'بار', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                subtitle: Text((cargo['from'] ?? 'شوێنی بار').toString() + ' ← ' + (cargo['to'] ?? 'شوێنی گەیشتن').toString() + '\\n' + (cargo['vehicle'] ?? '').toString() + ' · ' + (cargo['weight'] ?? '').toString(),
                  style: const TextStyle(color: Colors.white70)), isThreeLine: true,
                trailing: const Icon(Icons.arrow_forward_ios, color: Color(0xFFFFA12B), size: 16),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _showCargoMapDetails(doc);
                },
              );
            })),
        ]))));
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
    child: Column(children: [
    Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('شوێنی شۆفێران و بارە بەردەستەکان لەسەر نەخشە', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      const Text('ژمارەی سەر نیشانەی نارنجی، کۆی بارە بەردەستەکانی ئەو ناوچەیە پیشان دەدات.'),
    ])),
    SizedBox(
      height: MediaQuery.of(context).size.height * 1.18,
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('cargo').snapshots(),
      builder: (context, cargoSnapshot) {
        final grouped = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
        final positions = <String, LatLng>{};
        for (final doc in cargoSnapshot.data?.docs ?? []) {
          final data = doc.data();
          if (data['status'] != null && data['status'].toString() != 'بەردەست') continue;
          final location = data['fromLocation'];
          if (location is! Map) continue;
          final lat = (location['latitude'] as num?)?.toDouble();
          final lng = (location['longitude'] as num?)?.toDouble();
          if (lat == null || lng == null) continue;
          // Group nearby cargos into wider map cells so markers do not overlap.
          final key = lat.toStringAsFixed(2) + ':' + lng.toStringAsFixed(2);
          grouped.putIfAbsent(key, () => []).add(doc);
          positions.putIfAbsent(key, () => LatLng(lat, lng));
        }
        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance.collection('driver_locations')
            .where('availableForCargo', isEqualTo: true).snapshots(),
          builder: (context, driverSnapshot) {
            final driverMarkers = <Marker>[];
            for (final doc in driverSnapshot.data?.docs ?? []) {
              final d = doc.data();
              final lat = (d['latitude'] as num?)?.toDouble();
              final lng = (d['longitude'] as num?)?.toDouble();
              if (lat == null || lng == null) continue;
              driverMarkers.add(Marker(point: LatLng(lat, lng), width: 30, height: 34,
                child: GestureDetector(
                  onTap: () => showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: const Color(0xFF102238),
                    builder: (sheetContext) => SafeArea(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(18, 18, 18, 4),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            Text((d['vehicle'] ?? 'بارهەڵگر').toString(),
                              style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                            if ((d['photoUrl'] ?? '').toString().trim().isNotEmpty) ...[
                              const SizedBox(height: 12),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: Image.network(d['photoUrl'].toString(), height: 210,
                                  width: double.infinity, fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => const SizedBox(height: 120,
                                    child: Center(child: Icon(Icons.broken_image_outlined, color: Colors.white54, size: 38))),
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                Navigator.pop(sheetContext);
                                Navigator.push(context, MaterialPageRoute(builder: (_) =>
                                  PublicUserProfileScreen(userId: doc.id, currentUser: widget.user)));
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Row(children: [
                                  CircleAvatar(radius: 22, backgroundColor: const Color(0xFF263B55),
                                    backgroundImage: garageProfileImage((d['photoUrl'] ?? '').toString()),
                                    child: (d['photoUrl'] ?? '').toString().isEmpty
                                      ? const Icon(Icons.person, color: Colors.white70) : null),
                                  const SizedBox(width: 10),
                                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    const Text('شۆفێر / خاوەنی بارهەڵگر',
                                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                                    Text((d['name'] ?? 'شۆفێر').toString(),
                                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                                    const Text('کلیک بکە بۆ بینینی پرۆفایل',
                                      style: TextStyle(color: Color(0xFFFFA12B), fontSize: 11)),
                                  ])),
                                  const Icon(Icons.open_in_new, color: Color(0xFFFFA12B), size: 18),
                                ]),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text('شوێنی ئێستا: ${d['currentCity'] ?? d['currentLocation'] ?? '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}'}',
                              style: const TextStyle(color: Colors.white70)),
                            const SizedBox(height: 7),
                            Text('مەبەست: ${d['destination'] ?? 'دیاری نەکراوە'}',
                              style: const TextStyle(color: Colors.white70)),
                            if ((d['phone'] ?? '').toString().trim().isNotEmpty) ...[
                              const SizedBox(height: 7),
                              Text('تەلەفۆن: ${d['phone']}', style: const TextStyle(color: Colors.white70)),
                            ],
                          ]),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 2, 18, 12),
                          child: Row(children: [
                            SizedBox(
                              width: 52, height: 52,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  shape: const CircleBorder(),
                                  side: const BorderSide(color: Color(0xFFFFA12B), width: 1.5),
                                  foregroundColor: const Color(0xFFFFA12B),
                                ),
                                onPressed: doc.id == widget.user.uid ? null : () async {
                                  final ids = [widget.user.uid, doc.id]..sort();
                                  final chatId = ids.join('_');
                                  final driverName = (d['name'] ?? 'شۆفێر').toString();
                                  await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                                    'participants': ids, 'type': 'direct',
                                    'driverId': doc.id, 'driverName': driverName,
                                    'updatedAt': FieldValue.serverTimestamp(),
                                  }, SetOptions(merge: true));
                                  if (!sheetContext.mounted) return;
                                  Navigator.pop(sheetContext);
                                  Navigator.push(context, MaterialPageRoute(builder: (_) =>
                                    ChatRoomScreen(user: widget.user, chatId: chatId, title: 'چات لەگەڵ $driverName')));
                                },
                                child: const Icon(Icons.chat_bubble_outline, size: 23),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SizedBox(
                              width: 52, height: 52,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  shape: const CircleBorder(),
                                  side: const BorderSide(color: Color(0xFFFFA12B), width: 1.5),
                                  foregroundColor: const Color(0xFFFFA12B),
                                ),
                                onPressed: (d['phone'] ?? '').toString().trim().isEmpty ? null : () async {
                                  final phone = d['phone'].toString().replaceAll(RegExp(r'[^0-9+]'), '');
                                  await launchUrl(Uri(scheme: 'tel', path: phone));
                                },
                                child: const Icon(Icons.phone, size: 22),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(child: SizedBox(
                              height: 52,
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFFFF8500),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                                ),
                                onPressed: doc.id == widget.user.uid ? null : () {
                                  Navigator.pop(sheetContext);
                                  _showDriverOfferForm(doc.id, d);
                                },
                                icon: const Icon(Icons.send_rounded),
                                label: const Text('پێشنیاری بار', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            )),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      const Icon(Icons.location_on_rounded, color: Color(0xFF2196F3), size: 38),
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Icon(Icons.local_shipping_rounded, color: Colors.white, size: 17),
                      ),
                    ],
                  ),
                )));
            }
            final cargoMarkers = grouped.entries.map((entry) => Marker(
              point: positions[entry.key]!, width: 38, height: 42,
              child: GestureDetector(
                onTap: () { if (entry.value.length == 1) { _showCargoMapDetails(entry.value.first); } else { _showCargoGroup(entry.value); } },
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    const Icon(Icons.location_on_rounded, color: Color(0xFFFF8500), size: 38),
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Icon(Icons.inventory_2_rounded, color: Colors.white, size: 16),
                    ),
                    Positioned(
                      top: 0,
                      right: -3,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFF8500),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 1.3),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          entry.value.length.toString(),
                          style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w900),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )).toList();
            return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance.collection('heavy_equipment')
                  .where('status', isEqualTo: 'بەردەست').snapshots(),
              builder: (context, equipmentSnapshot) {
                final equipmentMarkers = <Marker>[];
                for (final post in equipmentSnapshot.data?.docs ?? []) {
                  final data = post.data();
                  final location = data['locationData'];
                  final latValue = location is Map ? location['latitude'] : data['latitude'];
                  final lngValue = location is Map ? location['longitude'] : data['longitude'];
                  if (latValue is! num || lngValue is! num) continue;
                  equipmentMarkers.add(Marker(
                    point: LatLng(latValue.toDouble(), lngValue.toDouble()), width: 48, height: 52,
                    child: GestureDetector(
                      onTap: () => showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        backgroundColor: const Color(0xFF102238),
                        builder: (sheetContext) => SafeArea(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                              SingleChildScrollView(
                                  padding: const EdgeInsets.fromLTRB(18, 18, 18, 4),
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                    Text((data['equipment'] ?? 'ئامێری قورس').toString(),
                                      style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                                    if ((data['photoUrl'] ?? '').toString().trim().isNotEmpty) ...[
                                      const SizedBox(height: 12),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(14),
                                        child: Image.network(
                                          data['photoUrl'].toString(),
                                          height: 210,
                                          width: double.infinity,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => const SizedBox(
                                            height: 120,
                                            child: Center(child: Icon(Icons.broken_image_outlined, color: Colors.white54, size: 38)),
                                          ),
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 10),
                                    Text('شوێن: ${data['location'] ?? 'دیاری نەکراوە'}', style: const TextStyle(color: Colors.white70)),
                                    const SizedBox(height: 8),
                                    InkWell(
                                      borderRadius: BorderRadius.circular(12),
                                      onTap: (data['ownerId'] ?? '').toString().isEmpty ? null : () {
                                        Navigator.pop(sheetContext);
                                        Navigator.push(context, MaterialPageRoute(builder: (_) =>
                                          PublicUserProfileScreen(userId: data['ownerId'].toString(), currentUser: widget.user)));
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        child: Row(children: [
                                          CircleAvatar(
                                            radius: 21,
                                            backgroundColor: const Color(0xFF263B55),
                                            backgroundImage: garageProfileImage((data['ownerPhotoUrl'] ?? '').toString()),
                                            child: (data['ownerPhotoUrl'] ?? '').toString().isEmpty
                                              ? const Icon(Icons.person, color: Colors.white70) : null,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                            const Text('خاوەن ئامێر', style: TextStyle(color: Colors.white70, fontSize: 12)),
                                            Text((data['ownerName'] ?? 'خاوەنی ئامێر').toString(),
                                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                                            const Text('کلیک بکە بۆ بینینی پرۆفایل',
                                              style: TextStyle(color: Color(0xFFFFA12B), fontSize: 11)),
                                          ])),
                                          const Icon(Icons.open_in_new, color: Color(0xFFFFA12B), size: 18),
                                        ]),
                                      ),
                                    ),
                                    if ((data['phone'] ?? '').toString().trim().isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Text('تەلەفۆن: ${data['phone']}', style: const TextStyle(color: Colors.white70)),
                                    ],
                                  ]),
                                ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(18, 2, 18, 8),
                                child: Row(children: [
                                  Expanded(child: OutlinedButton.icon(
                                    onPressed: (data['ownerId'] ?? '').toString().isEmpty ||
                                      data['ownerId'].toString() == widget.user.uid ? null : () async {
                                      final ownerId = data['ownerId'].toString();
                                      final ids = [widget.user.uid, ownerId]..sort();
                                      final chatId = ids.join('_');
                                      final equipmentName = (data['equipment'] ?? 'ئامێری قورس').toString();
                                      final ownerName = (data['ownerName'] ?? 'خاوەنی ئامێر').toString();
                                      await FirebaseFirestore.instance.collection('chats').doc(chatId).set({
                                        'participants': ids, 'type': 'direct',
                                        'heavyEquipmentId': post.id, 'equipmentTitle': equipmentName,
                                        'cargoTitle': equipmentName, 'ownerId': ownerId,
                                        'ownerName': ownerName, 'updatedAt': FieldValue.serverTimestamp(),
                                      }, SetOptions(merge: true));
                                      if (!sheetContext.mounted) return;
                                      Navigator.pop(sheetContext);
                                      Navigator.push(context, MaterialPageRoute(builder: (_) =>
                                        ChatRoomScreen(user: widget.user, chatId: chatId, title: 'چات لەگەڵ $ownerName')));
                                    },
                                    icon: const Icon(Icons.chat_bubble_outline),
                                    label: const Text('چات'),
                                  )),
                                  const SizedBox(width: 10),
                                  Expanded(child: FilledButton.icon(
                                    onPressed: (data['phone'] ?? '').toString().trim().isEmpty ? null : () async {
                                      final phone = (data['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9+]'), '');
                                      final uri = Uri(scheme: 'tel', path: phone);
                                      await launchUrl(uri);
                                    },
                                    icon: const Icon(Icons.phone),
                                    label: const Text('تەلەفۆن'),
                                  )),
                                ]),
                              ),
                            ]),
                        ),
                      ),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          const Icon(Icons.location_on_rounded, color: Color(0xFFFFC107), size: 48),
                          const Padding(
                            padding: EdgeInsets.only(bottom: 9),
                            child: Icon(Icons.front_loader, color: Colors.white, size: 21),
                          ),
                        ],
                      ),
                    ),
                  ));
                }
                final allMarkers = selectedMapCategory == 'cargo'
                    ? cargoMarkers
                    : selectedMapCategory == 'drivers'
                        ? driverMarkers
                        : selectedMapCategory == 'equipment'
                            ? equipmentMarkers
                            : [...driverMarkers, ...cargoMarkers, ...equipmentMarkers];
                final center = currentPosition != null ? currentPosition!
                  : allMarkers.isNotEmpty ? allMarkers.first.point : const LatLng(35.56, 45.43);
                return Stack(children: [
              FlutterMap(mapController: mapController, options: MapOptions(initialCenter: center, initialZoom: 7),
                children: [
                  garageMapTileLayer(),
                  MarkerLayer(markers: allMarkers),
                  const RichAttributionWidget(attributions: [TextSourceAttribution('© Mapbox'), TextSourceAttribution('© OpenStreetMap contributors')]),
                ]),
              Positioned(top: 12, right: 12, child: Material(
                color: const Color(0xFF102238),
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => showModalBottomSheet<void>(
                    context: context,
                    backgroundColor: const Color(0xFF102238),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
                    builder: (menuContext) => SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 18, 18, 22),
                        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          const Text('هەموو بەردەستەکان',
                            textAlign: TextAlign.right,
                            style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 12),
                          ListTile(
                            leading: const CircleAvatar(backgroundColor: Color(0xFFFFA12B), child: Icon(Icons.inventory_2, color: Colors.white)),
                            title: const Text('بارەکان', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            trailing: Icon(selectedMapCategory == 'cargo' ? Icons.check_circle : Icons.chevron_right, color: const Color(0xFFFFA12B)),
                            onTap: () {
                              setState(() => selectedMapCategory = 'cargo');
                              Navigator.pop(menuContext);
                            },
                          ),
                          ListTile(
                            leading: const CircleAvatar(backgroundColor: Color(0xFF2196F3), child: Icon(Icons.local_shipping, color: Colors.white)),
                            title: const Text('بارهەڵگرەکان / شۆفێران', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            trailing: Icon(selectedMapCategory == 'drivers' ? Icons.check_circle : Icons.chevron_right, color: const Color(0xFFFFA12B)),
                            onTap: () {
                              setState(() => selectedMapCategory = 'drivers');
                              Navigator.pop(menuContext);
                            },
                          ),
                          ListTile(
                            leading: const CircleAvatar(backgroundColor: Color(0xFFFFC107), child: Icon(Icons.front_loader, color: Colors.white)),
                            title: const Text('ئامێرە قورسەکان', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            trailing: Icon(selectedMapCategory == 'equipment' ? Icons.check_circle : Icons.chevron_right, color: const Color(0xFFFFA12B)),
                            onTap: () {
                              setState(() => selectedMapCategory = 'equipment');
                              Navigator.pop(menuContext);
                            },
                          ),
                          ListTile(
                            leading: const CircleAvatar(backgroundColor: Color(0xFF607D8B), child: Icon(Icons.map, color: Colors.white)),
                            title: const Text('هەموویان نیشان بدە', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                            trailing: Icon(selectedMapCategory == 'all' ? Icons.check_circle : Icons.chevron_right, color: const Color(0xFFFFA12B)),
                            onTap: () {
                              setState(() => selectedMapCategory = 'all');
                              Navigator.pop(menuContext);
                            },
                          ),
                        ]),
                      ),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.list_alt, color: Color(0xFFFFA12B), size: 18),
                      const SizedBox(width: 7),
                      Text('هەموو بەردەستەکان: ' + grouped.values.fold<int>(0, (sum, group) => sum + group.length).toString(),
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    ]),
                  ),
                ),
              )),
              if (cargoSnapshot.hasError) const Positioned(bottom: 12, left: 12, right: 12,
                child: Text('نەتوانرا بارەکان لە نەخشە بخوێندرێنەوە.', style: TextStyle(color: Colors.red))),
            ]);
              },
            );
          });
      },
    )),
    ],
  ));
}