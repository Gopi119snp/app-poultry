import 'package:shared_preferences/shared_preferences.dart';

/// Galat-password login ka natija (LoginAttemptGuard.recordFailure se).
class LoginAttemptState {
  final bool locked; // true => is phone number ka login lock ho gaya
  final int attemptsLeft; // galat hone par kitni tries bachi
  final int remainingMs; // locked ho to kitna time baaki
  const LoginAttemptState({
    required this.locked,
    required this.attemptsLeft,
    required this.remainingMs,
  });
}

/// ============================================================================
/// LoginAttemptGuard — galat password par "N baar bacha hai" + 24 ghante lock
/// ============================================================================
/// Har phone number ke liye is DEVICE par galat password tries ginta hai.
/// 5 galat tries ke baad us number se login 24 ghante ke liye band. Sahi
/// login par counter reset. Counter aur lock SharedPreferences mein hain, to
/// app band/khol karne par bhi bane rehte hain.
///
/// ⚠️ Ye device-level suraksha hai (app ki screen se guess karne walon ko
/// rokti hai). Firebase Auth ka apna server-side throttling alag se chalta
/// rehta hai.
class LoginAttemptGuard {
  LoginAttemptGuard._();

  static const int maxAttempts = 5;
  static const Duration lockDuration = Duration(hours: 24);

  static const _prefix = 'login_guard_';
  static String _kFails(String p) => '${_prefix}fails_$p';
  static String _kUntil(String p) => '${_prefix}until_$p';
  static String _kStarted(String p) => '${_prefix}started_$p';

  static Future<void> _clear(SharedPreferences prefs, String phone) async {
    await prefs.remove(_kFails(phone));
    await prefs.remove(_kUntil(phone));
    await prefs.remove(_kStarted(phone));
  }

  /// Lock mein hai to kitne millisecond baaki (0 = lock nahi). Meaad poori
  /// ho chuki ho to state saaf karke 0 deta hai.
  static Future<int> remainingLockMs(String phone) async {
    final prefs = await SharedPreferences.getInstance();
    final until = prefs.getInt(_kUntil(phone));
    if (until == null) return 0;
    final started = prefs.getInt(_kStarted(phone)) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Clock peeche karke lock nahi tod sakte.
    final effectiveNow = now < started ? started : now;
    final remaining = until - effectiveNow;
    if (remaining <= 0) {
      await _clear(prefs, phone);
      return 0;
    }
    return remaining;
  }

  /// Ek galat try note karo. 5vi galat try par 24 ghante ka lock lagta hai.
  static Future<LoginAttemptState> recordFailure(String phone) async {
    final prefs = await SharedPreferences.getInstance();
    final count = (prefs.getInt(_kFails(phone)) ?? 0) + 1;
    if (count >= maxAttempts) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final ms = lockDuration.inMilliseconds;
      await prefs.setInt(_kStarted(phone), now);
      await prefs.setInt(_kUntil(phone), now + ms);
      await prefs.remove(_kFails(phone));
      return LoginAttemptState(locked: true, attemptsLeft: 0, remainingMs: ms);
    }
    await prefs.setInt(_kFails(phone), count);
    return LoginAttemptState(
      locked: false,
      attemptsLeft: maxAttempts - count,
      remainingMs: 0,
    );
  }

  /// Sahi login hone par is number ka counter saaf.
  static Future<void> reset(String phone) async {
    final prefs = await SharedPreferences.getInstance();
    await _clear(prefs, phone);
  }

  /// Password reset (Forgot Password) safal hone par is device ke SAARE login
  /// locks saaf — taaki naya password banane ke baad turant login ho sake.
  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    for (final k in prefs.getKeys().toList()) {
      if (k.startsWith(_prefix)) await prefs.remove(k);
    }
  }

  static String formatRemaining(int ms) {
    final totalMinutes = (ms / 60000).ceil();
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h > 0 && m > 0) return '$h ghante $m minute';
    if (h > 0) return '$h ghante';
    return '$m minute';
  }

  static String lockedMessage(int remainingMs) =>
      'Bahut zyada galat password daale gaye. Suraksha ke liye is number se '
      'login 24 ghante ke liye band hai (baaki: ${formatRemaining(remainingMs)}).\n'
      'Forgot Password se naya password banao, phir turant login kar sakte ho.';

  static String wrongMessage(int attemptsLeft) {
    final base = 'Phone ya password galat hai — $attemptsLeft baar bacha hai.';
    if (attemptsLeft > 2) return base;
    final times = attemptsLeft == 1 ? 'ek baar' : '$attemptsLeft baar';
    return '$base\n'
        'Agar aap $times aur galat password daalte ho to 24 ghante ke liye '
        'lock lag jayega. Ya to Forgot Password se naya password banao, nahi '
        'to lock lagega.';
  }
}
