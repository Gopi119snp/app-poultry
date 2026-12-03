import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:io';
import '../../services/company_store.dart';
import '../../services/session_service.dart';
import '../../widgets/permission_gate.dart';
import '../../services/activity_logger.dart'; // 🛑 NAYA IMPORT

class AddFarmerScreenStep2 extends StatefulWidget {
  final Map<String, dynamic> step1Data;

  const AddFarmerScreenStep2({super.key, required this.step1Data});

  @override
  State<AddFarmerScreenStep2> createState() => _AddFarmerScreenStep2State();
}

class _AddFarmerScreenStep2State extends State<AddFarmerScreenStep2> {
  static const Color primaryGreen = Color(0xFF1B5E20);

  final _aadhaarController = TextEditingController();
  final _panController = TextEditingController();
  final _bankNameController = TextEditingController();
  final _accountHolderController = TextEditingController();
  final _accountNumberController = TextEditingController();
  final _confirmAccountController = TextEditingController();
  final _ifscController = TextEditingController();

  bool _isLoading = false;

  // Pehle se registered farmers — Aadhaar/Account ka duplicate type karte hi
  // pakad liya jaye (final button par nahi).
  List<Map<String, dynamic>> _farmers = [];
  String? _aadhaarError;
  String? _panError;
  String? _accountError;
  String? _confirmError;
  String? _ifscError;

  File? _farmerPhotoFile;
  File? _signaturePhotoFile;
  final ImagePicker _picker = ImagePicker();

  @override
  void initState() {
    super.initState();
    _aadhaarController.addListener(_formatAadhaar);
    for (final c in [
      _aadhaarController,
      _panController,
      _accountNumberController,
      _confirmAccountController,
      _ifscController,
    ]) {
      c.addListener(_refreshErrors);
    }
    _loadFarmers();
  }

  Future<void> _loadFarmers() async {
    try {
      final list = await CompanyStore.instance.getJsonList('companyFarmers');
      if (!mounted) return;
      _farmers = list;
      _refreshErrors();
    } catch (e) {
      debugPrint('Farmer list load error: $e');
    }
  }

  Map<String, dynamic> _findFarmer(String key, String value) {
    return _farmers.firstWhere(
      (f) => (f[key] ?? '').toString().trim() == value,
      orElse: () => {},
    );
  }

  // Har field ka error ek hi jagah — typing ke waqt bhi aur submit par bhi
  // yahi chalta hai. Field adhoora ho to chup rehta hai.
  void _refreshErrors() {
    final aadhaar = _aadhaarController.text.replaceAll(' ', '').trim();
    String? aadhaarErr;
    if (aadhaar.length == 12) {
      final dup = _findFarmer('aadhaar', aadhaar);
      if (dup.isNotEmpty) {
        aadhaarErr =
            'Ye Aadhaar pehle se registered hai — ${dup['name']} ke naam se';
      }
    }

    final pan = _panController.text.trim().toUpperCase();
    String? panErr;
    if (pan.length == 10 &&
        !RegExp(r'^[A-Z]{5}[0-9]{4}[A-Z]{1}$').hasMatch(pan)) {
      panErr = 'PAN ka format galat hai — e.g. ABCDE1234F';
    }

    final acc = _accountNumberController.text.trim();
    String? accErr;
    if (acc.length >= 9) {
      final dup = _findFarmer('accountNumber', acc);
      if (dup.isNotEmpty) {
        accErr =
            'Ye account number pehle se registered hai — ${dup['name']} ke naam se';
      }
    }

    final conf = _confirmAccountController.text.trim();
    String? confErr;
    if (conf.isNotEmpty &&
        (conf.length > acc.length || !acc.startsWith(conf))) {
      confErr = 'Account number match nahi kar raha';
    } else if (conf.length == acc.length && conf.isNotEmpty && conf != acc) {
      confErr = 'Account number match nahi kar raha';
    }

    final ifsc = _ifscController.text.trim().toUpperCase();
    String? ifscErr;
    if (ifsc.length == 11 && !RegExp(r'^[A-Z]{4}[A-Z0-9]{7}$').hasMatch(ifsc)) {
      ifscErr = 'IFSC galat hai — e.g. SBIN0001234';
    }

    if (!mounted) return;
    if (aadhaarErr != _aadhaarError ||
        panErr != _panError ||
        accErr != _accountError ||
        confErr != _confirmError ||
        ifscErr != _ifscError) {
      setState(() {
        _aadhaarError = aadhaarErr;
        _panError = panErr;
        _accountError = accErr;
        _confirmError = confErr;
        _ifscError = ifscErr;
      });
    }
  }

  void _formatAadhaar() {
    String digits = _aadhaarController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length > 12) digits = digits.substring(0, 12);
    String formatted = '';
    for (int i = 0; i < digits.length; i++) {
      if (i == 4 || i == 8) formatted += ' ';
      formatted += digits[i];
    }
    if (formatted != _aadhaarController.text) {
      _aadhaarController.value = TextEditingValue(
        text: formatted,
        selection: TextSelection.collapsed(offset: formatted.length),
      );
    }
  }

  @override
  void dispose() {
    _aadhaarController.removeListener(_formatAadhaar);
    for (final c in [
      _aadhaarController,
      _panController,
      _accountNumberController,
      _confirmAccountController,
      _ifscController,
    ]) {
      c.removeListener(_refreshErrors);
    }
    _aadhaarController.dispose();
    _panController.dispose();
    _bankNameController.dispose();
    _accountHolderController.dispose();
    _accountNumberController.dispose();
    _confirmAccountController.dispose();
    _ifscController.dispose();
    super.dispose();
  }

  Future<void> _pickImage(bool isFarmerPhoto) async {
    try {
      final XFile? image = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 70,
      );
      if (image != null) {
        setState(() {
          if (isFarmerPhoto) {
            _farmerPhotoFile = File(image.path);
          } else {
            _signaturePhotoFile = File(image.path);
          }
        });
      }
    } catch (e) {
      _showError('Photo select nahi ho saki. Dobara try karo.');
    }
  }

  void _showError(String msg) {
    Get.snackbar(
      'Error',
      msg,
      backgroundColor: Colors.red.shade600,
      colorText: Colors.white,
      snackPosition: SnackPosition.BOTTOM,
      margin: const EdgeInsets.all(15),
      icon: const Icon(Icons.error_rounded, color: Colors.white),
    );
  }

  // ✅ NAYA: Har farmer ka readable, company-scoped unique ID banata hai.
  //
  // Format: {COMPANY-PREFIX}-{FARMER-NAME-PREFIX}-{PHONE-LAST-4}
  // Example: "Singh Poultry Farms" ka "Ramesh Kumar" (phone ...9835551234)
  //          -> SIN-RAM-1234
  //
  // Ye SaaS app hai (kai companies isi app ko use karengi), isliye ID mein
  // company ka apna prefix bhi shamil hai — taaki alag-alag companies ke
  // farmers ka ID kabhi ek jaisa na lage, chahe naam same ho.
  //
  // Note: Ye sirf DISPLAY/READABLE identifier hai. Asli internal unique key
  // ab bhi 'id' (timestamp-based) hi hai, jisse batches/documents/cheque
  // tracking pehle se linked hai — usse chhera nahi gaya hai.
  Future<String> _generateFarmerUniqueId({
    required String farmerName,
    required String phone,
  }) async {
    // Company ka naam CompanyStore prefs mein registration ke time save
    // hota hai — agar kisi wajah se nahi mila to generic 'CMP' fallback.
    String companyName = '';
    try {
      companyName = await CompanyStore.instance.getString('companyName') ?? '';
    } catch (_) {}

    String companyPrefix = companyName.toUpperCase().replaceAll(
      RegExp(r'[^A-Z]'),
      '',
    );
    companyPrefix = companyPrefix.isEmpty
        ? 'CMP'
        : (companyPrefix.length >= 3
              ? companyPrefix.substring(0, 3)
              : companyPrefix.padRight(3, 'X'));

    String namePrefix = farmerName.toUpperCase().replaceAll(
      RegExp(r'[^A-Z]'),
      '',
    );
    namePrefix = namePrefix.isEmpty
        ? 'FAR'
        : (namePrefix.length >= 3
              ? namePrefix.substring(0, 3)
              : namePrefix.padRight(3, 'X'));

    String digitsOnly = phone.replaceAll(RegExp(r'\D'), '');
    String last4 = digitsOnly.length >= 4
        ? digitsOnly.substring(digitsOnly.length - 4)
        : digitsOnly.padLeft(4, '0');

    return '$companyPrefix-$namePrefix-$last4';
  }

  Future<void> _submitFarmer() async {
    // Validations
    final aadhaar = _aadhaarController.text.replaceAll(' ', '').trim();
    if (aadhaar.length != 12 || !RegExp(r'^\d{12}$').hasMatch(aadhaar)) {
      _showError('Aadhaar number 12 digit ka hona chahiye');
      return;
    }

    final pan = _panController.text.trim().toUpperCase();
    if (pan.isNotEmpty &&
        !RegExp(r'^[A-Z]{5}[0-9]{4}[A-Z]{1}$').hasMatch(pan)) {
      _showError('PAN number sahi format mein daalo — e.g. ABCDE1234F');
      return;
    }

    if (_bankNameController.text.trim().isEmpty) {
      _showError('Bank ka naam daalo');
      return;
    }

    if (_accountHolderController.text.trim().length < 3) {
      _showError('Account holder ka naam daalo');
      return;
    }

    if (_accountNumberController.text.trim().length < 9) {
      _showError('Sahi account number daalo');
      return;
    }

    if (_accountNumberController.text.trim() !=
        _confirmAccountController.text.trim()) {
      _showError('Account number match nahi kar raha');
      return;
    }

    final ifsc = _ifscController.text.trim().toUpperCase();
    if (ifsc.length != 11 || !RegExp(r'^[A-Z]{4}[A-Z0-9]{7}$').hasMatch(ifsc)) {
      _showError('IFSC code 11 characters ka hona chahiye');
      return;
    }

    // Live errors ab bhi baaki hain to (duplicate Aadhaar/account/PAN) rok do
    // — message pehle se field ke neeche dikh raha hai.
    final liveErr =
        _aadhaarError ??
        _panError ??
        _accountError ??
        _confirmError ??
        _ifscError;
    if (liveErr != null) {
      _showError(liveErr);
      return;
    }

    setState(() => _isLoading = true);

    // Taaza list (phone ki memory se — turant) aur ek aakhri duplicate check,
    // taaki beech mein kisi aur ne wahi data add kiya ho to bhi pakda jaye.
    final farmers = await CompanyStore.instance.getJsonList('companyFarmers');
    _farmers = farmers;

    final phone = widget.step1Data['phone'];
    final accountNumber = _accountNumberController.text.trim();

    String? clash;
    final dp = _findFarmer('phone', (phone ?? '').toString().trim());
    if (dp.isNotEmpty) {
      clash =
          'Ye phone number pehle se registered hai — ${dp['name']} ke naam se';
    }
    final da = _findFarmer('aadhaar', aadhaar);
    if (clash == null && da.isNotEmpty) {
      clash = 'Ye Aadhaar pehle se registered hai — ${da['name']} ke naam se';
    }
    final dc = _findFarmer('accountNumber', accountNumber);
    if (clash == null && dc.isNotEmpty) {
      clash =
          'Ye account number pehle se registered hai — ${dc['name']} ke naam se';
    }
    if (clash != null) {
      setState(() => _isLoading = false);
      _refreshErrors();
      _showError(clash);
      return;
    }

    final farmerName = (widget.step1Data['name'] ?? '').toString();
    final farmerUniqueId = await _generateFarmerUniqueId(
      farmerName: farmerName,
      phone: (phone ?? '').toString(),
    );

    final farmerData = {
      ...widget.step1Data,
      'aadhaar': aadhaar,
      'pan': pan,
      'bankName': _bankNameController.text.trim(),
      'accountHolder': _accountHolderController.text.trim(),
      'accountNumber': accountNumber,
      'ifsc': ifsc,
      'hasPhoto': _farmerPhotoFile != null,
      'hasSignature': _signaturePhotoFile != null,
      'id': DateTime.now().millisecondsSinceEpoch.toString(),
      'farmerId': farmerUniqueId,
      'registeredOn': DateTime.now().toIso8601String(),
      'status': 'active',
    };

    farmers.add(farmerData);

    // Farmer list aur phone index dono cloud par EK SAATH jaate hain (pehle
    // ek ke baad ek jaate the, isliye dugna time lagta tha). Farmer phone mein
    // pehle hi save ho jata hai; cloud mein dikkat ho to farmer gum nahi hota,
    // bas sync ka warning dikhta hai.
    String? syncProblem;
    String? authUidForDebug;
    String? companyIdForDebug;
    try {
      final companyId = await SessionService.companyId;
      final companyName = await SessionService.companyName ?? '';

      authUidForDebug = FirebaseAuth.instance.currentUser?.uid;
      companyIdForDebug = companyId;

      final results = await Future.wait<Object?>([
        CompanyStore.instance
            .saveJsonList('companyFarmers', farmers)
            .then<Object?>((_) => null)
            .catchError((Object e) => e),
        (companyId == null || companyId.isEmpty)
            ? Future<Object?>.value('Company ID nahi mila')
            : CompanyStore.instance
                  .registerFarmerPhoneIndex(
                    companyId: companyId,
                    phone: phone.toString(),
                    farmerId: farmerData['id'].toString(),
                    farmerName: farmerName,
                    companyName: companyName,
                  )
                  .then<Object?>((_) => null)
                  .catchError((Object e) => e),
      ]);
      if (results[0] != null) {
        debugPrint('❌ farmer list cloud sync failed: ${results[0]}');
        syncProblem =
            'Farmer phone mein save ho gaya, cloud sync baad mein hoga.\nKaaran: ${results[0]}';
      }
      if (results[1] != null) {
        debugPrint('❌ registerFarmerPhoneIndex failed: ${results[1]}');
        syncProblem =
            'Farmer save ho gaya, par uska login-index ban nahi paya.\nKaaran: ${results[1]}\n(company=$companyIdForDebug, uid=$authUidForDebug)';
      }
    } catch (e) {
      debugPrint('❌ save error: $e');
      syncProblem = 'Farmer save ho gaya, par cloud sync mein dikkat aayi.';
    }

    ActivityLogger.log(
      actionType: 'ADD',
      module: 'Farmer',
      message:
          'Naya farmer "$farmerName" system mein register kiya gaya (ID: $farmerUniqueId).',
    );

    if (!mounted) return;
    setState(() => _isLoading = false);

    if (syncProblem != null) {
      Get.snackbar(
        '⚠️ Farmer Registered',
        syncProblem,
        backgroundColor: Colors.orange.shade800,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 12),
        margin: const EdgeInsets.all(15),
      );
    } else {
      Get.snackbar(
        '✅ Farmer Registered!',
        '$farmerName ka profile ban gaya! ID: $farmerUniqueId',
        backgroundColor: primaryGreen,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 2),
        margin: const EdgeInsets.all(15),
      );
    }

    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return PermissionScreenGate(
      moduleId: 'farmerProfile',
      action: 'add',
      child: Scaffold(
        backgroundColor: Colors.grey.shade50,
        appBar: AppBar(
          backgroundColor: primaryGreen,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_rounded, color: Colors.white),
            onPressed: () => Get.back(),
          ),
          title: const Text(
            'Farmer Add Karo',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildProgress(),
                const SizedBox(height: 16),
                _buildStep1Summary(),
                const SizedBox(height: 20),

                // ── DOCUMENTS ──────────────────────────
                _sectionLabel('🪪 DOCUMENTS'),
                const SizedBox(height: 14),

                _buildInput(
                  controller: _aadhaarController,
                  label: 'Aadhaar Number *',
                  hint: '1234 5678 9012',
                  icon: Icons.credit_card_rounded,
                  keyboardType: TextInputType.number,
                  maxLength: 14,
                  errorText: _aadhaarError,
                ),

                _buildInput(
                  controller: _panController,
                  label: 'PAN Number (Optional)',
                  hint: 'e.g. ABCDE1234F',
                  icon: Icons.badge_rounded,
                  maxLength: 10,
                  upperCase: true,
                  errorText: _panError,
                ),

                _buildLabel('Farmer ki Photo'),
                const SizedBox(height: 8),
                _buildPhotoUpload(
                  label: 'Photo Upload Karo',
                  icon: Icons.add_a_photo_rounded,
                  imageFile: _farmerPhotoFile,
                  onTap: () => _pickImage(true),
                ),
                const SizedBox(height: 16),

                _buildLabel('Signature / Thumb Print Photo'),
                const SizedBox(height: 8),
                _buildPhotoUpload(
                  label: 'Signature ya Thumb Upload Karo',
                  icon: Icons.fingerprint_rounded,
                  imageFile: _signaturePhotoFile,
                  onTap: () => _pickImage(false),
                ),
                const SizedBox(height: 20),

                // ── BANK DETAILS ───────────────────────
                _sectionLabel('🏦 BANK DETAILS'),
                const SizedBox(height: 14),

                _buildInput(
                  controller: _bankNameController,
                  label: 'Bank ka Naam *',
                  hint: 'e.g. State Bank of India',
                  icon: Icons.account_balance_rounded,
                ),

                _buildInput(
                  controller: _accountHolderController,
                  label: 'Account Holder ka Naam *',
                  hint: 'e.g. Ramesh Kumar',
                  icon: Icons.person_rounded,
                ),

                _buildInput(
                  controller: _accountNumberController,
                  label: 'Account Number *',
                  hint: 'Bank account number',
                  icon: Icons.numbers_rounded,
                  keyboardType: TextInputType.number,
                  maxLength: 18,
                  digitsOnly: true,
                  errorText: _accountError,
                ),

                _buildInput(
                  controller: _confirmAccountController,
                  label: 'Account Number Confirm Karo *',
                  hint: 'Dobara account number daalo',
                  icon: Icons.numbers_rounded,
                  keyboardType: TextInputType.number,
                  maxLength: 18,
                  digitsOnly: true,
                  errorText: _confirmError,
                ),

                _buildInput(
                  controller: _ifscController,
                  label: 'IFSC Code *',
                  hint: 'e.g. SBIN0001234 ya UCBA0632884',
                  icon: Icons.code_rounded,
                  maxLength: 11,
                  upperCase: true,
                  errorText: _ifscError,
                ),

                Padding(
                  padding: const EdgeInsets.only(bottom: 16, top: 2),
                  child: Text(
                    '* IFSC code cheque book ya passbook mein milega',
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.grey.shade500,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),

                const SizedBox(height: 8),

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _submitFarmer,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primaryGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      elevation: 3,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2.5,
                            ),
                          )
                        : const Text(
                            '✅ Farmer Register Karo',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ), // Scaffold close
    );
  }

  // ── HELPER WIDGETS ─────────────────────────

  Widget _buildProgress() {
    return Row(
      children: [
        _progressStep('Personal &\nLocation', 1, false, true),
        Expanded(child: Container(height: 3, color: primaryGreen)),
        _progressStep('Documents &\nBank', 2, true, false),
      ],
    );
  }

  Widget _progressStep(String label, int step, bool isActive, bool isDone) {
    return Column(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: isActive || isDone ? primaryGreen : Colors.grey.shade200,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: isDone
                ? const Icon(Icons.check_rounded, color: Colors.white, size: 18)
                : Text(
                    '$step',
                    style: TextStyle(
                      color: isActive ? Colors.white : Colors.grey,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 10,
            color: isActive || isDone ? primaryGreen : Colors.grey,
            fontWeight: isActive || isDone
                ? FontWeight.bold
                : FontWeight.normal,
          ),
        ),
      ],
    );
  }

  Widget _buildStep1Summary() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: primaryGreen.withOpacity(0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: primaryGreen.withOpacity(0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.check_circle_rounded,
                color: primaryGreen,
                size: 18,
              ),
              const SizedBox(width: 8),
              const Text(
                'Step 1 Complete ✅',
                style: TextStyle(
                  color: primaryGreen,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _summaryRow('👤 Naam', widget.step1Data['name'] ?? ''),
          _summaryRow('📱 Phone', widget.step1Data['phone'] ?? ''),
          _summaryRow('🎂 DOB', widget.step1Data['dob'] ?? ''),
          _summaryRow(
            '📍 Location',
            '${widget.step1Data['district'] ?? ''}, ${widget.step1Data['state'] ?? ''}',
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Text(
            '$label: ',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoUpload({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    File? imageFile,
  }) {
    final bool isUploaded = imageFile != null;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        height: 120,
        decoration: BoxDecoration(
          color: isUploaded ? primaryGreen.withOpacity(0.06) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isUploaded
                ? primaryGreen.withOpacity(0.4)
                : Colors.grey.shade200,
            width: isUploaded ? 1.5 : 1,
          ),
        ),
        child: imageFile != null
            ? ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: Image.file(imageFile, fit: BoxFit.cover),
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, color: Colors.grey.shade400, size: 32),
                  const SizedBox(height: 8),
                  Text(
                    label,
                    style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Gallery se chuniye',
                    style: TextStyle(color: Colors.grey.shade400, fontSize: 11),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: primaryGreen.withOpacity(0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: primaryGreen.withOpacity(0.2)),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w900,
          color: primaryGreen,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Colors.black54,
      ),
    );
  }

  Widget _buildInput({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    int? maxLength,
    bool enabled = true,
    bool digitsOnly = false,
    bool upperCase = false,
    String? errorText,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildLabel(label),
          const SizedBox(height: 8),
          TextField(
            controller: controller,
            keyboardType: keyboardType,
            maxLength: maxLength,
            enabled: enabled,
            textCapitalization: upperCase
                ? TextCapitalization.characters
                : TextCapitalization.none,
            inputFormatters: digitsOnly
                ? [FilteringTextInputFormatter.digitsOnly]
                : null,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
            decoration: InputDecoration(
              errorText: errorText,
              errorMaxLines: 2,
              hintText: hint,
              hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
              prefixIcon: Icon(icon, color: Colors.grey.shade400, size: 20),
              filled: true,
              fillColor: enabled ? Colors.white : Colors.grey.shade100,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: primaryGreen, width: 1.5),
              ),
              disabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade200),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 18,
              ),
              counterText: '',
            ),
          ),
        ],
      ),
    );
  }
}
