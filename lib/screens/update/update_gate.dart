import 'package:flutter/material.dart';

import '../../services/update_service.dart';

/// App ke upar update ka popup / full-screen block lagane wala wrapper.
///
/// Use (main.dart mein MaterialApp ke `builder` ke andar):
///   builder: (context, child) => UpdateGate(child: child ?? const SizedBox()),
///
/// - soft update: beech mein popup card (Baad mein / Update karo)
/// - hard update: poori screen, sirf Update karo button
class UpdateGate extends StatefulWidget {
  final Widget child;
  const UpdateGate({super.key, required this.child});

  @override
  State<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends State<UpdateGate> with WidgetsBindingObserver {
  static const primaryGreen = Color(0xFF1B5E20);

  UpdateCheckResult _result = UpdateCheckResult.none;
  bool _downloading = false;
  double _progress = 0;
  String? _error;
  DateTime? _lastCheck;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    UpdateService.instance.cleanupDownloads(); // purani downloaded file hatao
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final last = _lastCheck;
    // Har resume par nahi — 6 ghante mein ek baar hi check.
    if (last == null || DateTime.now().difference(last).inHours >= 6) {
      _check();
    }
  }

  Future<void> _check() async {
    if (_downloading) return;
    _lastCheck = DateTime.now();
    final r = await UpdateService.instance.checkForUpdate();
    if (!mounted) return;
    setState(() => _result = r);
  }

  Future<void> _snooze() async {
    final v = _result.info?.latest;
    if (v != null) await UpdateService.instance.snoozeToday(v);
    if (!mounted) return;
    setState(() => _result = UpdateCheckResult.none);
  }

  Future<void> _startUpdate() async {
    final info = _result.info;
    if (info == null || _downloading) return;
    setState(() {
      _downloading = true;
      _progress = 0;
      _error = null;
    });
    try {
      await UpdateService.instance.downloadAndInstall(
        info,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is UpdateException ? e.message : '$e');
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  String _deadlineText(UpdateInfo info) {
    final d = info.forceAfter;
    if (d == null) return '';
    return '${d.day}/${d.month}/${d.year} ke baad ye update zaroori ho jayega.';
  }

  @override
  Widget build(BuildContext context) {
    final info = _result.info;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (info != null && _result.status == UpdateStatus.soft)
          _buildSoft(info),
        if (info != null && _result.status == UpdateStatus.hard)
          _buildHard(info),
      ],
    );
  }

  Widget _progressAndError() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_downloading) ...[
          const SizedBox(height: 14),
          LinearProgressIndicator(
            value: _progress > 0 ? _progress : null,
            minHeight: 6,
          ),
          const SizedBox(height: 6),
          Text(
            _progress > 0
                ? 'Download ho raha hai ${(_progress * 100).toStringAsFixed(0)}%'
                : 'Shuru ho raha hai...',
            style: const TextStyle(fontSize: 12),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.red,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }

  // Popup — "Baad mein" ke saath
  Widget _buildSoft(UpdateInfo info) {
    return Positioned.fill(
      child: Material(
        color: Colors.black54,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.system_update_rounded, color: primaryGreen),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Naya update aaya hai',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: Colors.black87,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Tracko ka naya version ${info.latest} available hai.'
                      '${info.notes.isNotEmpty ? '\n\n${info.notes}' : ''}'
                      '${_deadlineText(info).isNotEmpty ? '\n\n${_deadlineText(info)}' : ''}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        color: Colors.black87,
                      ),
                    ),
                    _progressAndError(),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: _downloading ? null : _snooze,
                          child: const Text('Baad mein'),
                        ),
                        const SizedBox(width: 6),
                        ElevatedButton(
                          onPressed: _downloading ? null : _startUpdate,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: primaryGreen,
                            foregroundColor: Colors.white,
                          ),
                          child: const Text('Update karo'),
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

  // Poori screen — sirf Update button
  Widget _buildHard(UpdateInfo info) {
    return Positioned.fill(
      child: Material(
        color: primaryGreen,
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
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
                        Icons.system_update_rounded,
                        size: 42,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Update Zaroori Hai',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Aap purana version (${_result.currentVersion}) chala rahe ho. '
                      'App chalane ke liye naya version ${info.latest} install karo.'
                      '${info.notes.isNotEmpty ? '\n\n${info.notes}' : ''}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.4,
                        color: Colors.white.withOpacity(0.9),
                      ),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton.icon(
                        onPressed: _downloading ? null : _startUpdate,
                        icon: const Icon(Icons.download_rounded),
                        label: Text(
                          _downloading
                              ? 'Download ho raha hai...'
                              : 'Update karo',
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: primaryGreen,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    if (_downloading || _error != null)
                      Theme(
                        data: Theme.of(context).copyWith(
                          colorScheme: Theme.of(
                            context,
                          ).colorScheme.copyWith(primary: Colors.white),
                        ),
                        child: DefaultTextStyle(
                          style: const TextStyle(color: Colors.white),
                          child: _progressAndError(),
                        ),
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
}
