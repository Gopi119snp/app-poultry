import 'package:flutter/material.dart';

import '../../services/app_lock_service.dart';

/// Profile/Settings mein lagane ke liye chhota tile — user chunta hai ki app
/// kitni der background mein rehne ke baad dobara PIN maange.
/// Use: `const AppLockTimeoutTile()` (kisi bhi ListView/Column ke andar).
class AppLockTimeoutTile extends StatefulWidget {
  const AppLockTimeoutTile({super.key});

  @override
  State<AppLockTimeoutTile> createState() => _AppLockTimeoutTileState();
}

class _AppLockTimeoutTileState extends State<AppLockTimeoutTile> {
  static const primaryGreen = Color(0xFF1B5E20);

  int _seconds = AppLockService.defaultGraceSeconds;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final v = await AppLockService.instance.getGraceSeconds();
    if (!mounted) return;
    setState(() => _seconds = v);
  }

  Future<void> _pick() async {
    final chosen = await showModalBottomSheet<int>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 4),
              child: Text(
                'App Lock kab lage?',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'App itni der background mein rahe, tabhi wapas aane par PIN maangega.',
                style: TextStyle(fontSize: 12.5, color: Colors.black54),
              ),
            ),
            for (final s in AppLockService.graceOptions)
              ListTile(
                title: Text(AppLockService.graceLabel(s)),
                trailing: s == _seconds
                    ? const Icon(Icons.check_circle, color: primaryGreen)
                    : const Icon(Icons.circle_outlined, color: Colors.grey),
                onTap: () => Navigator.pop(ctx, s),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (chosen == null) return;
    await AppLockService.instance.setGraceSeconds(chosen);
    if (!mounted) return;
    setState(() => _seconds = chosen);
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.lock_clock_rounded, color: primaryGreen),
      title: const Text('App Lock Time'),
      subtitle: Text(
        _seconds == 0
            ? 'Har baar wapas aane par PIN maangega'
            : '${AppLockService.graceLabel(_seconds)} ke baad PIN maangega',
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: _pick,
    );
  }
}
