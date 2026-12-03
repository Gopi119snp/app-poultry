import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../services/app_lock_service.dart';
import '../../services/session_service.dart';
import '../welcome_screen.dart';

/// Jab bhi AppLockService.isLocked == true hota hai, ye poori screen
/// ke upar overlay ki tarah dikhti hai (main.dart mein wire kiya hua) —
/// jab tak Face/Fingerprint ya sahi PIN na diya jaye, neeche ka app
/// dikhega hi nahi.
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({super.key});

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen> {
  static const primaryGreen = Color(0xFF1B5E20);

  String _pin = '';
  String? _error;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  bool _isCheckingBiometric = true;
  bool _showForgotConfirm = false; // inline confirm card (dialog nahi)

  // 🔒 Galat PIN lockout — _lockRemainingMs > 0 matlab PIN entry band hai.
  int _lockRemainingMs = 0;
  int _attemptsLeft = AppLockService.maxPinAttempts; // 5 = koi galat try nahi
  Timer? _lockTimer;
  bool get _isLockedOut => _lockRemainingMs > 0;

  @override
  void initState() {
    super.initState();
    // Keyboard se PIN lene ke liye focus lo (laptop/desktop).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
    _init();
    _refreshLockout();
  }

  Future<void> _refreshLockout() async {
    final ms = await AppLockService.instance.lockoutRemainingMs();
    final left = await AppLockService.instance.attemptsLeft();
    if (!mounted) return;
    // Pehle ki galat tries (app band-khol ke bhi) yaad rehti hain.
    setState(() => _attemptsLeft = ms > 0 ? 0 : left);
    _applyLockout(ms);
  }

  void _applyLockout(int ms) {
    _lockTimer?.cancel();
    setState(() {
      _lockRemainingMs = ms;
      if (ms > 0) {
        _pin = '';
        _error = null;
      }
    });
    if (ms > 0) {
      // Har 30 second mein baaki time dobara nikalte hain — lock khatam hote
      // hi PIN pad apne aap wapas aa jaata hai.
      _lockTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
        final left = await AppLockService.instance.lockoutRemainingMs();
        if (!mounted) return;
        if (left <= 0) {
          _lockTimer?.cancel();
        }
        setState(() => _lockRemainingMs = left);
      });
    }
  }

  String _formatRemaining(int ms) {
    final totalMinutes = (ms / 60000).ceil();
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h > 0 && m > 0) return '$h ghante $m minute';
    if (h > 0) return '$h ghante';
    return '$m minute';
  }

  Future<void> _init() async {
    final available = await AppLockService.instance.isBiometricAvailable();
    final enabled = await AppLockService.instance.isBiometricEnabled();
    if (!mounted) return;
    setState(() {
      _biometricAvailable = available;
      _biometricEnabled = enabled;
      _isCheckingBiometric = false;
    });
    // Screen khulte hi automatically biometric prompt trigger karo
    if (available && enabled) {
      _tryBiometric();
    }
  }

  Future<void> _tryBiometric() async {
    final ok = await AppLockService.instance.authenticateWithBiometrics();
    if (ok) {
      AppLockService.instance.unlock();
    }
  }

  void _onDigit(String digit) {
    _focusNode.requestFocus();
    if (_isLockedOut) return;
    if (_pin.length >= 4) return;
    setState(() {
      _pin += digit;
      _error = null;
    });
    if (_pin.length == 4) _submitPin();
  }

  void _onBackspace() {
    _focusNode.requestFocus();
    if (_pin.isEmpty) return;
    setState(() => _pin = _pin.substring(0, _pin.length - 1));
  }

  Future<void> _submitPin() async {
    final result = await AppLockService.instance.attemptPin(_pin);
    if (result.success) {
      AppLockService.instance.unlock();
      return;
    }
    if (!mounted) return;
    if (result.locked) {
      _applyLockout(result.remainingMs);
      return;
    }
    setState(() {
      _attemptsLeft = result.attemptsLeft;
      _error = 'Galat PIN — ${result.attemptsLeft} baar bacha hai';
      _pin = '';
    });
  }

  // ✅ FIX — pehle yahan Get.dialog() use hota tha. Lock-screen poore app ke
  // UPAR overlay ki tarah dikhti hai (main.dart), jabki Get.dialog Navigator
  // ke route par khulta hai jo is overlay ke NEECHE rehta hai — isliye dialog
  // bana to tha par dikhta nahi tha, aur "PIN bhool gaye?" par kuch hota
  // hua nahi lagta tha. Ab confirmation isi screen ke andar (Stack mein)
  // dikhta hai, Navigator par depend nahi karta.
  void _forgotPin() {
    setState(() => _showForgotConfirm = true);
  }

  Future<void> _confirmForgotPin() async {
    await SessionService.logout();
    // Purana PIN hata do, taaki dobara login ke baad naya PIN set ho
    // (dialog ke text mein bhi yahi likha tha).
    await AppLockService.instance.resetPin();
    AppLockService.instance.unlock();
    Get.offAll(() => const WelcomeScreen());
  }

  Widget _buildForgotConfirm() {
    return Positioned.fill(
      child: Container(
        color: Colors.black54,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'PIN Bhool Gaye?',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Isse app se logout ho jayega, phir apne account password se dobara login karo aur naya App Lock PIN set karo.',
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.4,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () =>
                              setState(() => _showForgotConfirm = false),
                          child: const Text('Cancel'),
                        ),
                        TextButton(
                          onPressed: _confirmForgotPin,
                          child: const Text('Logout Karo'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ✅ NAYA — physical keyboard support (laptop): number row aur numpad ke
  // digits PIN mein jaate hain, Backspace ek digit hatata hai. 4 digit poore
  // hote hi PIN apne aap submit hota hai (on-screen keypad jaisa hi).
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _lockTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_showForgotConfirm || _isLockedOut) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _onBackspace();
      return KeyEventResult.handled;
    }
    final ch = event.character;
    if (ch != null && ch.length == 1 && RegExp(r'^[0-9]$').hasMatch(ch)) {
      _onDigit(ch);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: PopScope(
        canPop: false, // Back button se lock-screen skip nahi ho sakti
        child: Scaffold(
          backgroundColor: primaryGreen,
          body: Stack(
            children: [
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 84,
                        height: 84,
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: Colors.white.withOpacity(0.25),
                            width: 1.5,
                          ),
                        ),
                        child: const Icon(
                          Icons.lock_rounded,
                          size: 42,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'App Locked',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _isLockedOut
                            ? 'PIN abhi lock hai'
                            : 'Apna 4-digit PIN daalo',
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.white.withOpacity(0.8),
                        ),
                      ),
                      const SizedBox(height: 32),

                      // PIN dots
                      if (_isLockedOut) _buildLockedNotice(),
                      if (!_isLockedOut)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: List.generate(4, (i) {
                            final filled = i < _pin.length;
                            return Container(
                              margin: const EdgeInsets.symmetric(horizontal: 8),
                              width: 16,
                              height: 16,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: filled
                                    ? Colors.white
                                    : Colors.white.withOpacity(0.25),
                              ),
                            );
                          }),
                        ),

                      if (_error != null && !_isLockedOut) ...[
                        const SizedBox(height: 14),
                        Text(
                          _error!,
                          style: const TextStyle(
                            color: Colors.redAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],

                      // Tries kam bachne par (2 ya 1) saaf chetavani.
                      if (!_isLockedOut &&
                          _attemptsLeft > 0 &&
                          _attemptsLeft <= 2)
                        _buildAttemptWarning(),

                      const SizedBox(height: 32),

                      // Number pad
                      if (!_isLockedOut) _buildNumberPad(),

                      const SizedBox(height: 20),

                      if (!_isCheckingBiometric &&
                          _biometricAvailable &&
                          _biometricEnabled)
                        TextButton.icon(
                          onPressed: _tryBiometric,
                          icon: const Icon(
                            Icons.fingerprint_rounded,
                            color: Colors.white,
                          ),
                          label: const Text(
                            'Face/Fingerprint se unlock karo',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),

                      TextButton(
                        onPressed: _forgotPin,
                        child: Text(
                          'PIN bhool gaye?',
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.7),
                            fontSize: 12,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_showForgotConfirm) _buildForgotConfirm(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAttemptWarning() {
    final n = _attemptsLeft;
    final times = n == 1 ? 'ek baar' : '$n baar';
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withOpacity(0.18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amberAccent.withOpacity(0.6)),
      ),
      child: Text(
        'Aage sirf $n baar bacha hai.\n'
        'Agar aap $times aur galat PIN daalte ho to 24 ghante ke liye lock lag jayega.\n'
        'Ya to "PIN bhool gaye?" dabakar naya PIN banao, nahi to lock lag jayega.',
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12.5,
          height: 1.4,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildLockedNotice() {
    // Poori chaudai wala SizedBox — warna PIN-pad na hone par Column sikud
    // kar screen ke left mein chala jaata tha.
    return SizedBox(
      width: double.infinity,
      child: Center(child: _lockedNoticeCard()),
    );
  }

  Widget _lockedNoticeCard() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 360),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.25)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Bahut zyada galat PIN daale gaye.\nSuraksha ke liye PIN 24 ghante ke liye band hai.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              height: 1.4,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Baaki time: ${_formatRemaining(_lockRemainingMs)}',
            style: const TextStyle(
              color: Colors.amberAccent,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Face/Fingerprint se unlock kar sakte ho, ya "PIN bhool gaye?" dabakar logout karke password se dobara login karo.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withOpacity(0.8),
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNumberPad() {
    const rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
      ['', '0', '⌫'],
    ];

    return Column(
      children: rows.map((row) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: row.map((key) {
              if (key.isEmpty) {
                return const SizedBox(width: 64, height: 64);
              }
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(32),
                  onTap: () {
                    if (key == '⌫') {
                      _onBackspace();
                    } else {
                      _onDigit(key);
                    }
                  },
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withOpacity(0.08),
                    ),
                    child: Center(
                      child: key == '⌫'
                          ? const Icon(
                              Icons.backspace_outlined,
                              color: Colors.white,
                              size: 22,
                            )
                          : Text(
                              key,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        );
      }).toList(),
    );
  }
}
