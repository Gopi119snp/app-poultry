// lib/screens/farmers/correction_requests_screen.dart
//
// ═══════════════════════════════════════════════════════════════════════════
// CORRECTION REQUESTS — Owner/Office Manager yahan wo saari requests dekhte
// hain jo Company Farmers ne apni "galat lagti" details (Naam/Phone/Address/
// Bank Details) ke baare mein bheji hain. Workflow:
//   1. Farmer request bhejta hai (purani + suggested value ke saath)
//   2. Yahan list mein dikhta hai — Owner/Manager farmer ko FONE karke
//      confirm karta hai ki change sahi mein karna hai
//   3. "Haan" mile to "Approve & Update Karo" — value turant company ke
//      farmer record mein apply ho jaati hai
//   4. "Nahi" mile ya galat request ho to "Dismiss Karo" — data kuch nahi
//      badalta, request list se hat jaati hai
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../services/company_store.dart';
import '../../services/activity_logger.dart';

class CorrectionRequestsScreen extends StatefulWidget {
  const CorrectionRequestsScreen({super.key});

  @override
  State<CorrectionRequestsScreen> createState() =>
      _CorrectionRequestsScreenState();
}

class _CorrectionRequestsScreenState extends State<CorrectionRequestsScreen> {
  static const Color primaryGreen = Color(0xFF1B5E20);
  bool _loading = true;
  List<Map<String, dynamic>> _requests = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await CompanyStore.instance.getJsonList(
      'farmerCorrectionRequests',
    );
    if (!mounted) return;
    setState(() {
      _requests = list.reversed.toList(); // sabse nayi sabse upar
      _loading = false;
    });
  }

  List<Map<String, dynamic>> get _pending =>
      _requests.where((r) => (r['status'] ?? 'pending') == 'pending').toList();

  List<Map<String, dynamic>> get _resolved =>
      _requests.where((r) => (r['status'] ?? '') != 'pending').toList();

  Future<void> _approveAndApply(Map<String, dynamic> request) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          'Update Confirm Karo',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
        ),
        content: Text(
          '${request['farmerName']} ki "${request['fieldLabel']}" ab '
          '"${request['suggestedValue']}" set ho jayegi.\n\n'
          'Kya aapne farmer se phone par confirm kar liya hai?',
          style: const TextStyle(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: primaryGreen),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Haan, Update Karo',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      // ── Farmer record mein naya value apply karo ──────────────────────
      final farmers = await CompanyStore.instance.getJsonList('companyFarmers');
      bool found = false;
      for (final f in farmers) {
        if (f['id'] == request['farmerId']) {
          f[request['storageKey']] = request['suggestedValue'];
          found = true;
          break;
        }
      }
      if (!found) {
        throw Exception('Farmer record nahi mila — shayad delete ho gaya hai');
      }
      await CompanyStore.instance.saveJsonList('companyFarmers', farmers);

      // ── Request ko resolved mark karo ──────────────────────────────────
      final allRequests = await CompanyStore.instance.getJsonList(
        'farmerCorrectionRequests',
      );
      for (final r in allRequests) {
        if (r['id'] == request['id']) {
          r['status'] = 'resolved';
          r['resolvedAt'] = DateTime.now().toIso8601String();
          break;
        }
      }
      await CompanyStore.instance.saveJsonList(
        'farmerCorrectionRequests',
        allRequests,
      );

      ActivityLogger.log(
        actionType: 'UPDATE',
        module: 'Farmer',
        message:
            '${request['farmerName']} ki "${request['fieldLabel']}" '
            '"${request['suggestedValue']}" mein update ki gayi (farmer '
            'ki correction request approve karke).',
      );

      if (!mounted) return;
      Get.snackbar(
        'Update Ho Gaya ✅',
        '${request['fieldLabel']} successfully update ho gayi.',
        backgroundColor: primaryGreen,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      Get.snackbar(
        'Error ⚠️',
        'Update nahi ho paya: $e',
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
    }
  }

  Future<void> _dismiss(Map<String, dynamic> request) async {
    try {
      final allRequests = await CompanyStore.instance.getJsonList(
        'farmerCorrectionRequests',
      );
      for (final r in allRequests) {
        if (r['id'] == request['id']) {
          r['status'] = 'dismissed';
          r['resolvedAt'] = DateTime.now().toIso8601String();
          break;
        }
      }
      await CompanyStore.instance.saveJsonList(
        'farmerCorrectionRequests',
        allRequests,
      );

      if (!mounted) return;
      Get.snackbar(
        'Dismiss Ho Gaya',
        'Ye request list se hat gayi, koi data change nahi hua.',
        backgroundColor: Colors.grey.shade700,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      Get.snackbar(
        'Error ⚠️',
        'Dismiss nahi ho paya: $e',
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  Widget _requestCard(Map<String, dynamic> r, {required bool pending}) {
    final status = (r['status'] ?? 'pending').toString();
    Color statusColor;
    String statusLabel;
    switch (status) {
      case 'resolved':
        statusColor = Colors.green.shade700;
        statusLabel = '✅ Update Ho Gaya';
        break;
      case 'dismissed':
        statusColor = Colors.grey.shade600;
        statusLabel = '🚫 Dismissed';
        break;
      default:
        statusColor = Colors.orange.shade700;
        statusLabel = '⏳ Pending';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: pending ? Colors.orange.shade200 : Colors.grey.shade200,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${r['farmerName'] ?? '-'} — ${r['fieldLabel'] ?? '-'}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '📞 ${r['farmerPhone'] ?? '-'}',
            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Abhi',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: Colors.grey.shade500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (r['oldValue'] ?? '').toString().isNotEmpty
                          ? r['oldValue'].toString()
                          : '(khaali)',
                      style: const TextStyle(
                        fontSize: 12.5,
                        decoration: TextDecoration.lineThrough,
                        color: Colors.black45,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.arrow_forward_rounded,
                size: 16,
                color: Colors.grey,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Farmer Bol Raha',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: Colors.grey.shade500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (r['suggestedValue'] ?? '-').toString(),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: primaryGreen,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (pending) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _dismiss(r),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: Colors.grey.shade400),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'Dismiss Karo',
                      style: TextStyle(color: Colors.black54, fontSize: 12.5),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () => _approveAndApply(r),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primaryGreen,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'Approve & Update',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade100,
      appBar: AppBar(
        backgroundColor: primaryGreen,
        title: const Text(
          'Correction Requests',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_pending.isEmpty && _resolved.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 80),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(
                              Icons.fact_check_outlined,
                              size: 56,
                              color: Colors.grey.shade300,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Abhi koi correction request nahi hai',
                              style: TextStyle(color: Colors.grey.shade500),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_pending.isNotEmpty) ...[
                    Text(
                      'Pending (${_pending.length})',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: Colors.orange,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ..._pending.map((r) => _requestCard(r, pending: true)),
                    const SizedBox(height: 10),
                  ],
                  if (_resolved.isNotEmpty) ...[
                    Text(
                      'Purani Requests (${_resolved.length})',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    ..._resolved.map((r) => _requestCard(r, pending: false)),
                  ],
                ],
              ),
            ),
    );
  }
}
