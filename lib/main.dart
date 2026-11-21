import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:flutter/foundation.dart'; // ✅ For debugPrint

import 'screens/welcome_screen.dart';
import 'screens/home/home_screen.dart';
import 'screens/dashboards/farmer_dashboard.dart';
import 'screens/auth/app_lock_screen.dart';
import 'screens/update/update_gate.dart'; // ✅ NAYA — self-update popup / block screen
import 'services/company_store.dart';
import 'services/firebase_bootstrap.dart';
import 'services/session_service.dart';
import 'services/app_lock_service.dart';
import 'widgets/subscription_gate.dart'; // ✅ NEW — SubscriptionGate import
import 'package:firebase_auth/firebase_auth.dart'; // ✅ NAYA — anonymous auth ke liye

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FirebaseBootstrap.init();
  await _ensureAnonymousAuth(); // ✅ NAYA — Firestore rules pass karne ke liye
  runApp(const TrackoApp());
}

/// ✅ Anonymous Firebase Auth session banata hai (agar already nahi hai),
/// taaki Firestore Security Rules ka `request.auth != null` check pass ho
/// jaye. Ye humara real login system (phone+PIN/password) replace nahi
/// karta — sirf Firestore access allow karne ke liye ek background session
/// hai. FirebaseBootstrap.isReady false (local mode) to skip karo.
Future<void> _ensureAnonymousAuth() async {
  if (!FirebaseBootstrap.isReady) return;
  try {
    if (FirebaseAuth.instance.currentUser == null) {
      await FirebaseAuth.instance.signInAnonymously();
    }
  } catch (e) {
    debugPrint('[main] Anonymous auth failed: $e');
  }
}

class AppColors {
  static const defaultPrimary = Color(0xFF1A237E);
  static const poultryColor = Color(0xFF1B5E20);
  static const dairyColor = Color(0xFF0D47A1);
  static const textileColor = Color(0xFF4A148C);
}

class TrackoApp extends StatefulWidget {
  const TrackoApp({super.key});

  @override
  State<TrackoApp> createState() => _TrackoAppState();
}

/// ✅ App Lock ke liye WidgetsBindingObserver — app minimize (paused) aur
/// wapas khulne (resumed) par AppLockService ko batata hai, taaki zaroorat
/// padne par lock-screen automatically overlay ho jaye.
class _TrackoAppState extends State<TrackoApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      AppLockService.instance.onAppPaused();
    } else if (state == AppLifecycleState.resumed) {
      AppLockService.instance.onAppResumed();
    }
  }

  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      title: 'Tracko',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: AppColors.defaultPrimary),
        useMaterial3: true,
      ),
      home: const SplashScreen(),
      // ✅ App Lock Overlay — jab bhi AppLockService.isLocked true ho, ye
      // poori app ke upar ek full-screen lock-screen dikha deta hai. Isse
      // koi bhi screen (jahan bhi user ho) turant lock ho jaati hai.
      // ✅ NAYA — UpdateGate sabse bahar: naya version aane par popup (soft)
      // ya poori screen (hard) dikhata hai. Andar wahi App Lock overlay.
      builder: (context, child) {
        return UpdateGate(
          child: Stack(
            children: [
              child ?? const SizedBox.shrink(),
              ValueListenableBuilder<bool>(
                valueListenable: AppLockService.instance.isLocked,
                builder: (context, locked, _) {
                  if (!locked) return const SizedBox.shrink();
                  return const AppLockScreen();
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 2), _checkLoginStatus);
  }

  Future<void> _checkLoginStatus() async {
    final isLoggedIn = await SessionService.isLoggedIn;
    final ownerName = await SessionService.ownerName ?? '';
    final companyName = await SessionService.companyName ?? '';
    final companyId = await SessionService.companyId;
    final role = await SessionService.currentRole ?? 'owner'; // ← Role check

    // ✅ NEW — cold-start (app dobara khulna, session already saved) par
    // bhi login jaisa hi behaviour chahiye. Isliye "kaun abhi login hai"
    // wali identity values (apna naam + apna phone) yahan, activateCompany()
    // se PEHLE, capture kar lete hain.
    final currentName = await SessionService.currentName ?? '';
    final loggedInPhone = await SessionService.phone ?? '';
    final loggedInIndustry = await SessionService.industry ?? 'poultry';

    if (isLoggedIn && companyId != null) {
      await CompanyStore.instance.activateCompany(companyId);

      // ✅ FIX — activateCompany() ke andar hydrateFromCloud() company ka
      // profile document (companies/{companyId}) seedha SharedPreferences
      // mein likh deta hai — us document mein Owner ka APNA 'ownerName',
      // 'companyName', 'phone', 'industry', 'authEmail' hota hai, aur wo
      // seedha SessionService ki hi keys ('ownerName', 'phone', waghera)
      // par overwrite ho jaata hai. Owner ke liye ye harmless hai (values
      // match karti hain), lekin Company Farmer (jiska apna alag phone
      // number hai) ke liye ye uski 'phone' key ko Owner ke phone se
      // silently badal deta hai — jisse FarmerDashboard ka phone-based
      // lookup fail ho jaata hai (batch gayab, naam Owner ka dikhta hai).
      // Fresh login (_finalizeSession) mein ye turant restore ho jaata
      // hai, lekin cold-start mein pehle koi restore step nahi tha — ab
      // yahan Company Farmer ke liye wahi restore karte hain.
      // (company_store.dart mein _writeProfileToPrefs() se ab 'phone'
      // permanently exclude bhi kar diya gaya hai — ye restore isliye
      // bhi rakha hai taaki cold-start behaviour login jaisa hi rahe.)
      if (role.trim() == 'Company Farmer' && loggedInPhone.isNotEmpty) {
        await SessionService.saveLoginSession(
          companyId: companyId,
          role: role,
          displayName: currentName,
          ownerName: ownerName,
          companyName: companyName,
          phone: loggedInPhone,
          industry: loggedInIndustry,
        );
      }
    }

    if (!mounted) return;

    if (isLoggedIn && ownerName.isNotEmpty) {
      // ✅ Already logged-in hai — cold start pe bhi App Lock lagegi
      // (agar setup ho chuka hai). Setup nahi hua ho (purana user, naya
      // update aaya hai) to lockIfNeeded() kuch nahi karega, seedha
      // dashboard khulega — agli baar login/register pe setup mandatory
      // ho jayega.
      await AppLockService.instance.lockIfNeeded();

      // ✅ FIX — Owner, Office Manager, Field Manager — sab ab HomeScreen
      // use karenge, jaha permission-based system se access control hota
      // hai. Sirf Company Farmer ka alag dashboard/login-flow hai, isliye
      // wahi separate rakha hai.
      //
      // 🛑 NAYA — Company Farmer bhi ab SubscriptionGate se wrap hota hai.
      // Pehle sirf default case (Owner/Manager) wrap hota tha — matlab
      // agar company ka subscription expire ho jaaye, Company Farmer ko
      // phir bhi FarmerDashboard ka poora access milta rehta tha. Ab
      // subscription expire hone par Company Farmer bhi wahi neutral
      // "Account Access Limited" screen dekhega, jaise Owner/Manager
      // dekhte hain.
      switch (role.trim()) {
        case 'Company Farmer':
          Get.off(
            () => SubscriptionGate(
              child: FarmerDashboard(
                // ✅ FIX — pehle yahan 'ownerName' (Company Owner ka asli
                // naam) diya jaata tha, jo FarmerDashboard mein Farmer ke
                // naam ki jagah galti se dikh jaata tha jab uska apna
                // phone-match fail hota tha. Ab farmer ka apna currentName
                // (jo login ke waqt save hua tha) diya ja raha hai — fresh
                // login (_submitFarmerPin) mein bhi yahi (result.displayName)
                // diya jaata hai, isliye behaviour consistent hai.
                ownerName: currentName,
                companyName: companyName,
              ),
            ),
          );
          break;
        default:
          // ✅ NEW — SubscriptionGate se wrap kiya, taaki trial/expired
          // company cold-start pe bhi lock screen dekhe, seedha
          // HomeScreen access na ho jaye.
          Get.off(
            () => SubscriptionGate(
              child: HomeScreen(ownerName: ownerName, companyName: companyName),
            ),
          );
      }
    } else {
      Get.off(() => const WelcomeScreen());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.defaultPrimary,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 110,
              height: 110,
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.12),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(
                  color: Colors.white.withOpacity(0.25),
                  width: 1.5,
                ),
              ),
              child: const Center(
                child: Icon(
                  Icons.track_changes_rounded,
                  size: 60,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 28),
            const Text(
              'Tracko',
              style: TextStyle(
                fontSize: 38,
                fontWeight: FontWeight.w800,
                color: Colors.white,
                letterSpacing: -1,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              FirebaseBootstrap.isReady
                  ? 'CLOUD SYNC ON'
                  : 'LOCAL MODE — Firebase configure karo',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Colors.white.withOpacity(0.85),
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 60),
            SizedBox(
              width: 180,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  backgroundColor: Colors.white.withOpacity(0.15),
                  valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                  minHeight: 3,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
