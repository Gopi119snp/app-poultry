// lib/screens/dashboards/farmer_correction_request_screen.dart
//
// ═══════════════════════════════════════════════════════════════════════════
// FARMER CORRECTION REQUEST — Company Farmer ko lagta hai ki uski koi
// detail (Naam/Phone/Address/Bank Details) company ke records mein galat
// hai. Ye screen PURANI (company wali) value read-only dikhata hai, aur
// farmer sirf apni "sahi lagti" value type karke request bhej sakta hai —
// koi bhi field yahan se seedha update NAHI hoti. Request "pending" status
// ke saath farmerCorrectionRequests list mein save hoti hai, jise Owner/
// Office Manager apne Correction Requests screen mein dekh ke phone pe
// confirm karne ke baad khud approve/apply karte hain.
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../services/company_store.dart';
import '../../services/activity_logger.dart';

class FarmerCorrectionRequestScreen extends StatefulWidget {
  final String farmerId;
  final String farmerName;
  final String farmerPhone;
  final String fieldLabel; // e.g. 'Address'
  final String storageKey; // e.g. 'address' — actual key jisme value save hai
  final String oldValue;

  const FarmerCorrectionRequestScreen({
    super.key,
    required this.farmerId,
    required this.farmerName,
    required this.farmerPhone,
    required this.fieldLabel,
    required this.storageKey,
    required this.oldValue,
  });

  @override
  State<FarmerCorrectionRequestScreen> createState() =>
      _FarmerCorrectionRequestScreenState();
}

class _FarmerCorrectionRequestScreenState
    extends State<FarmerCorrectionRequestScreen> {
  static const Color primaryGreen = Color(0xFF1B5E20);
  final TextEditingController _controller = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final suggested = _controller.text.trim();
    if (suggested.isEmpty) {
      Get.snackbar(
        'Error ⚠️',
        'Sahi value likhna zaroori hai.',
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
      return;
    }
    if (suggested == widget.oldValue) {
      Get.snackbar(
        'Same Value ⚠️',
        'Ye to wahi purani value hai — kuch alag likhein.',
        backgroundColor: Colors.orange.shade700,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
      return;
    }

    setState(() => _sending = true);
    try {
      final requests = await CompanyStore.instance.getJsonList(
        'farmerCorrectionRequests',
      );
      final String id = DateTime.now().microsecondsSinceEpoch.toString();
      requests.add({
        'id': id,
        'farmerId': widget.farmerId,
        'farmerName': widget.farmerName,
        'farmerPhone': widget.farmerPhone,
        'fieldLabel': widget.fieldLabel,
        'storageKey': widget.storageKey,
        'oldValue': widget.oldValue,
        'suggestedValue': suggested,
        'status': 'pending', // pending | resolved | dismissed
        'createdAt': DateTime.now().toIso8601String(),
        'resolvedAt': null,
        'resolvedBy': null,
      });
      await CompanyStore.instance.saveJsonList(
        'farmerCorrectionRequests',
        requests,
      );

      // 🛑 Activity Logger — Owner/Manager ke existing Recent Activity feed
      // mein bhi turant dikhega, "Correction Requests" screen ke alawa.
      ActivityLogger.log(
        actionType: 'REQUEST',
        module: 'Farmer',
        message:
            '${widget.farmerName} ne apni ${widget.fieldLabel} galat batayi hai — sahi karne ki request bheji.',
      );

      if (!mounted) return;
      Get.snackbar(
        'Request Bheji Gayi ✅',
        'Company ko pata chal jayega. Wo aapse phone par confirm karenge.',
        backgroundColor: primaryGreen,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
        duration: const Duration(seconds: 4),
      );
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      Get.snackbar(
        'Error ⚠️',
        'Request bhej nahi payi: $e',
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey.shade100,
      appBar: AppBar(
        backgroundColor: primaryGreen,
        title: Text(
          '${widget.fieldLabel} Sahi Karo',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 16,
          ),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.blue.shade100),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: Colors.blue.shade700,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Ye sirf ek request hai — value turant change nahi hogi. '
                    'Company aapse phone par confirm karegi, uske baad hi '
                    'update hogi.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.blue.shade900,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Text(
            'Abhi Company Ke Paas Ye Hai (${widget.fieldLabel})',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Colors.grey.shade600,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.grey.shade200,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              widget.oldValue.isNotEmpty ? widget.oldValue : '(khaali hai)',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Colors.black54,
              ),
            ),
          ),
          const SizedBox(height: 26),
          Text(
            'Aapke Hisaab Se Sahi ${widget.fieldLabel}',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: primaryGreen,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            maxLines: widget.fieldLabel == 'Address' ? 3 : 1,
            decoration: InputDecoration(
              hintText: 'Sahi ${widget.fieldLabel} yahan likhein',
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 26),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton.icon(
              onPressed: _sending ? null : _send,
              style: ElevatedButton.styleFrom(
                backgroundColor: primaryGreen,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: _sending
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(
                      Icons.send_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
              label: Text(
                _sending ? 'Bhej Rahe Hain...' : 'Request Bhejo',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
