import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_service.dart';
import '../screens/auth/app_lock_setup_screen.dart';

/// PIN try ka natija (AppLockService.attemptPin se).
class PinAttemptResult {
  final bool success;
  final bool locked; // true => PIN entry lockout mein hai
  final int attemptsLeft; // galat hone par kitni tries bachi
  final int remainingMs; // locked ho to kitna time baaki
  const PinAttemptResult._(
    this.success,
    this.locked,
    this.attemptsLeft,
    this.remainingMs,
  );
  const PinAttemptResult.ok() : this._(true, false, 0, 0);
  const PinAttemptResult.wrong(int left) : this._(false, false, left, 0);
  const PinAttemptResult.lockedOut(int ms) : this._(false, true, 0, ms);
}

/// ============================================================================
/// AppLockService — Device-level App Lock (Face/Fingerprint ya PIN)
/// ============================================================================
///
/// Ye login/register session se ALAG hai — ye ek extra local security layer
/// hai jo HAR user (Owner, Manager, Company Farmer, Personal Farmer) ke
/// liye lagu hoti hai:
///   - App pehli baar khulti hai (cold start, already logged-in)
///   - App minimize karke wapas khola jaye (resume)
///
/// PIN aur biometric preference sirf isi DEVICE par store hoti hai
/// (SharedPreferences), Firebase/server ko iska pata nahi hota — isliye
/// zero cost hai, koi network call nahi lagti.
class AppLockService {
  AppLockService._();
  static final AppLockService instance = AppLockService._();

  static const _kPinHash = 'app_lock_pin_hash';
  static const _kBiometricEnabled = 'app_lock_biometric_enabled';
  static const _kSetupDone = 'app_lock_setup_done';
  static const _kGraceSeconds = 'app_lock_grace_seconds';

  // 🔒 Galat PIN lockout — counter aur lock-time dono SharedPreferences mein
  // hain, isliye app band/khol karne par bhi lockout bana rehta hai.
  static const _kFailCount = 'app_lock_fail_count';
  static const _kLockedUntilMs = 'app_lock_locked_until_ms';
  static const _kLockStartedMs = 'app_lock_lock_started_ms';

  /// Itni galat PIN tries ke baad PIN entry lock ho jaati hai.
  static const int maxPinAttempts = 5;

  /// Lockout kitni der ka hai — 24 ghante.
  static const Duration pinLockoutDuration = Duration(hours: 24);

  /// Default grace period — app itni der (seconds) tak background mein rahe
  /// to wapas aane par PIN NAHI maangta. 5 minute.
  static const int defaultGraceSeconds = 300;

  /// User ke liye available options (seconds). 0 = turant lock.
  static const List<int> graceOptions = [0, 30, 60, 300];

  static String graceLabel(int seconds) {
    switch (seconds) {
      case 0:
        return 'Turant';
      case 30:
        return '30 second';
      case 60:
        return '1 minute';
      case 300:
        return '5 minute';
      default:
        return '$seconds second';
    }
  }

  final LocalAuthentication _localAuth = LocalAuthentication();

  /// Jab true ho, poore app ke upar lock-screen overlay dikhta hai
  /// (main.dart mein wire kiya hua).
  final ValueNotifier<bool> isLocked = ValueNotifier<bool>(false);

  /// Last biometric attempt ka human-readable error — AppLockScreen ye
  /// dikha sakti hai taaki silent failure na ho.
  String? lastBiometricError;

  bool _wasBackgrounded = false;

  // ✅ NAYA — app background mein kab gaya (millis). Resume par isse dekhte
  // hain ki kitni der door raha; grace period ke andar ho to PIN nahi maangte.
  int? _pausedAtMs;

  // ✅ CRITICAL FIX: Jab Android ka system biometric dialog khulta hai
  // (Face/Fingerprint prompt), wo Flutter app ko technically "pause"
  // karta hai aur result aane par "resume" karta hai — bilkul waise hi
  // jaise user ne app minimize kiya ho. Pehle iske wajah se
  // onAppResumed() dobara isLocked=true set kar deta tha, jisse
  // AppLockScreen dobara build hoti thi aur biometric prompt phir se
  // automatically trigger ho jaata tha — ek infinite loop. Ye flag
  // authentication ke dauraan pause/resume events ko ignore karta hai.
  bool _isAuthenticating = false;

  // ── PIN hashing (SHA-256, koi plaintext store nahi hota) ────────────────
  String _hashPin(String pin) => sha256.convert(utf8.encode(pin)).toString();

  // ── Setup status ─────────────────────────────────────────────────────────
  Future<bool> isSetupDone() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kSetupDone) ?? false;
  }

  /// PIN set karta hai (4 digit) aur setup ko "done" mark karta hai.
  Future<void> setupPin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPinHash, _hashPin(pin));
    await prefs.setBool(_kSetupDone, true);
  }

  Future<bool> verifyPin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    final storedHash = prefs.getString(_kPinHash);
    if (storedHash == null) return false;
    return storedHash == _hashPin(pin);
  }

  /// "PIN bhool gaye?" flow ke liye — purana PIN, biometric preference aur
  /// setup flag hata deta hai, taaki dobara login ke baad app naya App Lock
  /// PIN set karwaye (routeAfterAuth() setupDone=false dekhkar Setup Screen
  /// dikhata hai). Galat-PIN lockout bhi saaf ho jaata hai (naya PIN, nayi
  /// shuruaat).
  Future<void> resetPin() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kPinHash);
    await prefs.remove(_kBiometricEnabled);
    await prefs.remove(_kSetupDone);
    await _clearLockoutState(prefs);
  }

  // ── Galat-PIN lockout ───────────────────────────────────────────────────

  Future<void> _clearLockoutState(SharedPreferences prefs) async {
    await prefs.remove(_kFailCount);
    await prefs.remove(_kLockedUntilMs);
    await prefs.remove(_kLockStartedMs);
  }

  /// PIN lockout mein hai to kitne millisecond baaki hain (0 = lock nahi).
  /// Lock ki meaad poori ho chuki ho to state saaf karke 0 deta hai (phir se
  /// 5 nayi tries milti hain).
  Future<int> lockoutRemainingMs() async {
    final prefs = await SharedPreferences.getInstance();
    final until = prefs.getInt(_kLockedUntilMs);
    if (until == null) return 0;
    final started = prefs.getInt(_kLockStartedMs) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Agar device ki clock lock shuru hone ke samay se bhi PEECHE kar di gayi
    // to ise "abhi shuru hua" maanna — clock peeche karke lock tod nahi sakte.
    final effectiveNow = now < started ? started : now;
    final remaining = until - effectiveNow;
    if (remaining <= 0) {
      await _clearLockoutState(prefs);
      return 0;
    }
    return remaining;
  }

  /// Abhi kitni tries bachi hain (5 = koi galat try nahi hui). Lock ho to 0.
  Future<int> attemptsLeft() async {
    if (await lockoutRemainingMs() > 0) return 0;
    final prefs = await SharedPreferences.getInstance();
    final used = prefs.getInt(_kFailCount) ?? 0;
    final left = maxPinAttempts - used;
    return left < 0 ? 0 : left;
  }

  /// PIN check karta hai aur galat tries ginta hai. 5 galat tries ke baad
  /// 24 ghante ke liye PIN entry lock. Lock ke dauran PIN check hi nahi hota
  /// (sahi PIN daalne par bhi nahi).
  Future<PinAttemptResult> attemptPin(String pin) async {
    final remaining = await lockoutRemainingMs();
    if (remaining > 0) return PinAttemptResult.lockedOut(remaining);

    final ok = await verifyPin(pin);
    final prefs = await SharedPreferences.getInstance();
    if (ok) {
      await _clearLockoutState(prefs);
      return const PinAttemptResult.ok();
    }

    final count = (prefs.getInt(_kFailCount) ?? 0) + 1;
    if (count >= maxPinAttempts) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final ms = pinLockoutDuration.inMilliseconds;
      await prefs.setInt(_kLockStartedMs, now);
      await prefs.setInt(_kLockedUntilMs, now + ms);
      await prefs.remove(_kFailCount);
      return PinAttemptResult.lockedOut(ms);
    }
    await prefs.setInt(_kFailCount, count);
    return PinAttemptResult.wrong(maxPinAttempts - count);
  }

  // ── Grace period (kitni der baad lock lage) ─────────────────────────────
  Future<int> getGraceSeconds() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kGraceSeconds) ?? defaultGraceSeconds;
  }

  Future<void> setGraceSeconds(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kGraceSeconds, seconds);
  }

  // ── Biometric preference ────────────────────────────────────────────────
  Future<void> setBiometricEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBiometricEnabled, enabled);
  }

  Future<bool> isBiometricEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kBiometricEnabled) ?? false;
  }

  /// Kya is device mein Face/Fingerprint hardware available hai?
  Future<bool> isBiometricAvailable() async {
    try {
      final supported = await _localAuth.isDeviceSupported();
      final canCheck = await _localAuth.canCheckBiometrics;
      debugPrint(
        '[AppLockService] isDeviceSupported=$supported canCheckBiometrics=$canCheck',
      );
      return supported && canCheck;
    } catch (e, st) {
      debugPrint('[AppLockService] biometric availability check failed: $e');
      debugPrint('$st');
      return false;
    }
  }

  /// Device mein kaunse biometric types enrolled hain — debugging ke liye.
  Future<List<BiometricType>> getAvailableBiometrics() async {
    try {
      final types = await _localAuth.getAvailableBiometrics();
      debugPrint('[AppLockService] available biometrics: $types');
      return types;
    } catch (e) {
      debugPrint('[AppLockService] getAvailableBiometrics failed: $e');
      return [];
    }
  }

  /// Face/Fingerprint prompt dikhata hai. `true` = unlock success.
  ///
  /// ✅ FIX: `_isAuthenticating` flag set karte hain taaki system
  /// biometric dialog ki wajah se aane wale pause/resume lifecycle
  /// events ko app khud "user minimize kiya" na samjhe aur dobara
  /// lock/prompt loop mein na jaaye.
  Future<bool> authenticateWithBiometrics() async {
    lastBiometricError = null;
    _isAuthenticating = true;
    try {
      final result = await _localAuth.authenticate(
        localizedReason: 'App unlock karne ke liye verify karein',
        options: AuthenticationOptions(
          // Windows 'biometricOnly' support nahi karta (exception deta hai)
          biometricOnly:
              !kIsWeb && defaultTargetPlatform != TargetPlatform.windows,
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );
      debugPrint('[AppLockService] authenticate() result = $result');
      if (!result) {
        lastBiometricError = 'Authentication cancel ya fail hua';
      }
      return result;
    } catch (e, st) {
      debugPrint('[AppLockService] biometric auth EXCEPTION: $e');
      debugPrint('$st');
      lastBiometricError = e.toString();
      return false;
    } finally {
      // System biometric dialog band hone ke turant baad bhi Android
      // ka resume event thodi der se fire ho sakta hai — isliye chhoti
      // delay ke baad hi flag clear karte hain, taaki wo late resume
      // event bhi safely ignore ho jaaye.
      Future.delayed(const Duration(milliseconds: 600), () {
        _isAuthenticating = false;
      });
    }
  }

  // ── App lifecycle wiring (main.dart se call hota hai) ───────────────────

  /// App background/minimize mein gaya.
  void onAppPaused() {
    if (_isAuthenticating) {
      // Biometric prompt ki wajah se aaya pause hai — ignore karo.
      debugPrint(
        '[AppLockService] onAppPaused ignored (biometric prompt active)',
      );
      return;
    }
    _wasBackgrounded = true;
    // Pehla pause hi count hota hai (desktop par inactive/hidden/paused
    // events lagataar aa sakte hain).
    _pausedAtMs ??= DateTime.now().millisecondsSinceEpoch;
  }

  /// App resume hua (minimize se wapas aaya). Agar user logged-in hai aur
  /// PIN setup done hai, to lock-screen dikhado.
  Future<void> onAppResumed() async {
    if (_isAuthenticating) {
      // Biometric prompt ki wajah se aaya resume hai — ignore karo,
      // warna yahi dobara isLocked=true set kar dega aur infinite
      // biometric-prompt loop ban jaayega.
      debugPrint(
        '[AppLockService] onAppResumed ignored (biometric prompt active)',
      );
      return;
    }
    if (!_wasBackgrounded) return;
    _wasBackgrounded = false;
    final pausedAt = _pausedAtMs;
    _pausedAtMs = null;

    final loggedIn = await SessionService.isLoggedIn;
    if (!loggedIn) return;

    final setupDone = await isSetupDone();
    if (!setupDone) return; // Setup abhi hua hi nahi (edge case)

    // ✅ NAYA — grace period: agar app thodi der hi background mein tha to
    // PIN nahi maangte. Cold start (app band karke dobara kholna) par ye
    // check nahi chalta — wahan lockIfNeeded() hamesha lock karta hai.
    final grace = await getGraceSeconds();
    if (grace > 0 && pausedAt != null) {
      final elapsedMs = DateTime.now().millisecondsSinceEpoch - pausedAt;
      // elapsedMs < 0 matlab device ki clock peeche ki gayi — security ke
      // liye lock kar do (grace nahi milta).
      if (elapsedMs >= 0 && elapsedMs < grace * 1000) {
        debugPrint(
          '[AppLockService] resume within grace (${elapsedMs}ms < ${grace}s) — no lock',
        );
        return;
      }
    }

    isLocked.value = true;
  }

  /// Cold-start ke turant baad (SplashScreen se) explicitly lock karne ke
  /// liye — taaki app khulte hi lock-screen dikhe agar setup already ho
  /// chuka hai.
  Future<void> lockIfNeeded() async {
    final setupDone = await isSetupDone();
    if (setupDone) {
      isLocked.value = true;
    }
  }

  void unlock() {
    debugPrint('[AppLockService] unlock() called — isLocked -> false');
    isLocked.value = false;
    // Sahi PIN / biometric se unlock hua — galat-PIN counter aur lockout
    // dono saaf (biometric ka matlab asli device-owner hai).
    SharedPreferences.getInstance().then(_clearLockoutState);
  }

  /// Login/Register success ke baad ye call karo — agar PIN setup nahi
  /// hua hai to mandatory Setup Screen dikhayega, warna seedha
  /// [nextScreen] par le jayega.
  Future<void> routeAfterAuth(Widget nextScreen) async {
    final setupDone = await isSetupDone();
    if (setupDone) {
      Get.offAll(() => nextScreen);
    } else {
      Get.offAll(() => AppLockSetupScreen(nextScreen: nextScreen));
    }
  }
}
