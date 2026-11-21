// lib/screens/dashboards/farmer_self_profile_screen.dart
//
// ═══════════════════════════════════════════════════════════════════════════
// FARMER SELF PROFILE — Company Farmer apna profile dekhta hai. Sirf apni
// PHOTO change kar sakta hai — baaki koi bhi field yahan se edit NAHI ho
// sakti (wo Owner/Office Manager ke "Farmer Profile" screen se hi update
// hoti hai). Har field ke aage ek chhota icon hai — agar farmer ko lagta
// hai ki wo detail galat hai, to wo ek "correction request" bhej sakta hai
// (dekho farmer_correction_request_screen.dart) — value turant change nahi
// hoti, sirf request jaati hai jo Owner/Manager apne Correction Requests
// screen mein approve/dismiss karte hain.
//
// ⚠️ Address ka koi single 'address' field nahi hota — add_farmer_screen
// se farmer register hote waqt 7 ALAG fields save hote hain: street,
// panchayat, postOffice, policeStation, district, state, pin. Isliye
// address ko ek "Address" section mein 7 alag rows ke roop mein dikhaya
// gaya hai, har ek apni correction request ke saath.
//
// Photo ek NAYE field 'farmerSelfPhotoBase64' mein save hoti hai — ye
// Owner/Office Manager ke apne Farmer Profile screen mein kabhi dikhta ya
// use hota hi nahi, isliye company ka official farmer photo kabhi is se
// touch nahi hota. Agar farmer ne apni photo kabhi set nahi ki, to company
// ka official photo hi fallback ke roop mein dikhta hai.
// ═══════════════════════════════════════════════════════════════════════════

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';

import '../../services/company_store.dart';
import 'farmer_correction_request_screen.dart';

class FarmerSelfProfileScreen extends StatefulWidget {
  final String farmerId;
  final Map<String, dynamic> farmerData;

  const FarmerSelfProfileScreen({
    super.key,
    required this.farmerId,
    required this.farmerData,
  });

  @override
  State<FarmerSelfProfileScreen> createState() =>
      _FarmerSelfProfileScreenState();
}

/// Ek field ki value + wo asal mein kis key ke under stored hai — taaki
/// correction request bhejte waqt sahi key reference ho.
class _FieldValue {
  final String key;
  final String value;
  const _FieldValue(this.key, this.value);
}

class _FarmerSelfProfileScreenState extends State<FarmerSelfProfileScreen> {
  static const Color primaryGreen = Color(0xFF1B5E20);

  final ImagePicker _picker = ImagePicker();
  bool _uploading = false;
  late Map<String, dynamic> _farmerData;

  @override
  void initState() {
    super.initState();
    _farmerData = Map<String, dynamic>.from(widget.farmerData);
  }

  // ✅ Pehla non-empty key+value dhundta hai; agar kuch na mile to pehla
  // key hi default "storage key" ke roop mein return hota hai (taaki
  // correction request bhejne par ek nayi entry usi key mein ban sake).
  _FieldValue _firstNonEmpty(List<String> keys) {
    for (final k in keys) {
      final v = _farmerData[k];
      if (v != null && v.toString().trim().isNotEmpty) {
        return _FieldValue(k, v.toString().trim());
      }
    }
    return _FieldValue(keys.first, '');
  }

  // ✅ Same masking pattern jo Settlement Rasid mein use hota hai (PII
  // protection) — sirf last 4 digits dikhte hain.
  String _maskAccountNumber(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '—';
    if (trimmed.length <= 4) return trimmed;
    final lastFour = trimmed.substring(trimmed.length - 4);
    return 'XXXXXX$lastFour';
  }

  Uint8List? _decodeBase64(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return base64Decode(raw);
    } catch (_) {
      return null;
    }
  }

  // ✅ Farmer ki apni set ki hui photo — priority yahi hai.
  Uint8List? get _selfPhotoBytes =>
      _decodeBase64(_farmerData['farmerSelfPhotoBase64'] as String?);

  // ✅ Fallback — company ke system mein already jo photo Owner/Office
  // Manager ne save ki hai (agar farmer ne apni photo kabhi set nahi ki).
  Uint8List? get _fallbackCompanyPhotoBytes {
    for (final key in [
      'profileImageBase64',
      'imageBase64',
      'avatarBase64',
      'photo',
      'image',
    ]) {
      final decoded = _decodeBase64(_farmerData[key] as String?);
      if (decoded != null) return decoded;
    }
    return null;
  }

  Future<void> _changePhoto() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 14, bottom: 6),
              child: Text(
                'Profile Photo Change Karo',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
            ),
            ListTile(
              leading: const Icon(
                Icons.camera_alt_rounded,
                color: primaryGreen,
              ),
              title: const Text('Camera se lo'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
            ListTile(
              leading: const Icon(
                Icons.photo_library_rounded,
                color: primaryGreen,
              ),
              title: const Text('Gallery se chuno'),
              onTap: () => Navigator.pop(ctx, 'gallery'),
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
    if (choice == null) return;

    final XFile? picked = await _picker.pickImage(
      source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
      imageQuality: 70,
      maxWidth: 800,
    );
    if (picked == null) return;

    setState(() => _uploading = true);
    try {
      final bytes = await picked.readAsBytes();
      final b64 = base64Encode(bytes);

      final farmers = await CompanyStore.instance.getJsonList('companyFarmers');
      bool found = false;
      for (final f in farmers) {
        if (f['id'] == widget.farmerId) {
          // ✅ Sirf ye NAYA field set hota hai — koi bhi doosra farmer
          // field (naam/phone/address/bank/company-wala official photo)
          // yahan se touch nahi hota.
          f['farmerSelfPhotoBase64'] = b64;
          found = true;
          break;
        }
      }
      if (!found) {
        throw Exception('Farmer record nahi mila');
      }
      await CompanyStore.instance.saveJsonList('companyFarmers', farmers);

      if (!mounted) return;
      setState(() {
        _farmerData['farmerSelfPhotoBase64'] = b64;
        _uploading = false;
      });
      Get.snackbar(
        'Photo Update Ho Gayi ✅',
        'Aapki nayi profile photo save ho gayi.',
        backgroundColor: primaryGreen,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _uploading = false);
      Get.snackbar(
        'Error ⚠️',
        'Photo save nahi ho payi: $e',
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        margin: const EdgeInsets.all(15),
      );
    }
  }

  void _openCorrectionRequest({
    required String fieldLabel,
    required _FieldValue field,
  }) {
    final name = _firstNonEmpty(['name']).value;
    final phone = _firstNonEmpty(['phone']).value;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FarmerCorrectionRequestScreen(
          farmerId: widget.farmerId,
          farmerName: name,
          farmerPhone: phone,
          fieldLabel: fieldLabel,
          storageKey: field.key,
          oldValue: field.value,
        ),
      ),
    );
  }

  Widget _infoRow({
    required String label,
    required String displayValue,
    required _FieldValue field,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              displayValue.isNotEmpty ? displayValue : '—',
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: Colors.black87,
              ),
              textAlign: TextAlign.right,
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () =>
                _openCorrectionRequest(fieldLabel: label, field: field),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                Icons.error_outline_rounded,
                size: 16,
                color: Colors.orange.shade400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required List<Widget> rows,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: primaryGreen),
              const SizedBox(width: 8),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: primaryGreen,
                ),
              ),
            ],
          ),
          const Divider(height: 18),
          ...rows,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nameField = _firstNonEmpty(['name']);
    final phoneField = _firstNonEmpty(['phone']);

    // ✅ FIX — Address ek single field nahi, 7 alag fields hain (jaisa
    // add_farmer_screen_step2.dart save karta hai). Har field apni khud
    // ki correction request bhej sakti hai.
    final streetField = _firstNonEmpty(['street']);
    final panchayatField = _firstNonEmpty(['panchayat']);
    final postOfficeField = _firstNonEmpty(['postOffice']);
    final policeStationField = _firstNonEmpty(['policeStation']);
    final districtField = _firstNonEmpty(['district']);
    final stateField = _firstNonEmpty(['state']);
    final pinField = _firstNonEmpty(['pin']);

    final accountHolderField = _firstNonEmpty(['accountHolder']);
    final bankNameField = _firstNonEmpty(['bankName']);
    final accountNumberField = _firstNonEmpty([
      'accountNumber',
      'accountNo',
      'bankAccountNo',
      'bankAccountNumber',
      'accNo',
      'account_no',
      'account_number',
    ]);
    final ifscField = _firstNonEmpty(['ifsc', 'ifscCode', 'IFSC', 'ifsc_code']);

    final photoBytes = _selfPhotoBytes ?? _fallbackCompanyPhotoBytes;

    return Scaffold(
      backgroundColor: Colors.grey.shade100,
      appBar: AppBar(
        backgroundColor: primaryGreen,
        title: const Text(
          'Mera Profile',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SizedBox(height: 6),
          Center(
            child: Stack(
              children: [
                CircleAvatar(
                  radius: 52,
                  backgroundColor: primaryGreen.withOpacity(0.15),
                  backgroundImage: photoBytes != null
                      ? MemoryImage(photoBytes)
                      : null,
                  child: photoBytes == null
                      ? Text(
                          nameField.value.isNotEmpty
                              ? nameField.value[0].toUpperCase()
                              : 'F',
                          style: const TextStyle(
                            fontSize: 36,
                            fontWeight: FontWeight.bold,
                            color: primaryGreen,
                          ),
                        )
                      : null,
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: GestureDetector(
                    onTap: _uploading ? null : _changePhoto,
                    child: Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: primaryGreen,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: _uploading
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.camera_alt_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                nameField.value.isNotEmpty ? nameField.value : 'Farmer',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 4),
              GestureDetector(
                onTap: () => _openCorrectionRequest(
                  fieldLabel: 'Naam',
                  field: nameField,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: Colors.orange.shade400,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 30),
              child: Text(
                'Photo aap khud badal sakte ho. Koi detail galat lage to '
                '⚠️ icon dabakar sahi karne ki request bhejein.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
              ),
            ),
          ),
          const SizedBox(height: 24),

          _sectionCard(
            title: 'Contact',
            icon: Icons.person_rounded,
            rows: [
              _infoRow(
                label: 'Phone',
                displayValue: phoneField.value,
                field: phoneField,
              ),
            ],
          ),

          _sectionCard(
            title: 'Address',
            icon: Icons.location_on_rounded,
            rows: [
              _infoRow(
                label: 'Street / Mohalla',
                displayValue: streetField.value,
                field: streetField,
              ),
              _infoRow(
                label: 'Panchayat',
                displayValue: panchayatField.value,
                field: panchayatField,
              ),
              _infoRow(
                label: 'Post Office',
                displayValue: postOfficeField.value,
                field: postOfficeField,
              ),
              _infoRow(
                label: 'Police Station',
                displayValue: policeStationField.value,
                field: policeStationField,
              ),
              _infoRow(
                label: 'District',
                displayValue: districtField.value,
                field: districtField,
              ),
              _infoRow(
                label: 'State',
                displayValue: stateField.value,
                field: stateField,
              ),
              _infoRow(
                label: 'PIN Code',
                displayValue: pinField.value,
                field: pinField,
              ),
            ],
          ),

          _sectionCard(
            title: 'Bank Details',
            icon: Icons.account_balance_rounded,
            rows: [
              _infoRow(
                label: 'Account Holder',
                displayValue: accountHolderField.value.isNotEmpty
                    ? accountHolderField.value
                    : nameField.value,
                field: accountHolderField,
              ),
              _infoRow(
                label: 'Bank Name',
                displayValue: bankNameField.value,
                field: bankNameField,
              ),
              _infoRow(
                label: 'Account Number',
                displayValue: _maskAccountNumber(accountNumberField.value),
                field: accountNumberField,
              ),
              _infoRow(
                label: 'IFSC Code',
                displayValue: ifscField.value,
                field: ifscField,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
