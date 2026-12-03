import 'dart:async'; // ✅ FIX — naya import, StreamController ke liye
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_functions_client.dart';
import 'firebase_bootstrap.dart';
import 'session_service.dart';

/// Company ka saara operational data — local cache + Firestore sync.
///
/// Firestore layout:
///   companies/{companyId}/profile        → owner/company metadata
///   companies/{companyId}/data/main      → farmers, stock, settings, history
///   phone_lookup/{10digitPhone}          → fast login routing (client se
///                                           read nahi hoti — sirf
///                                           resolvePhoneLookup Cloud
///                                           Function padhti hai, dekho
///                                           lookupPhone() neeche)
///   users/{firebaseAuthUid}              → auth uid → companyId + role
class CompanyStore {
  CompanyStore._();

  static final CompanyStore instance = CompanyStore._();

  static const _dataDocPath = 'data/main';
  // ✅ FIX — real-time change notification stream. Jab bhi cloud se naya
  // data aaye (kisi bhi device se), ye event fire karega taaki saari open
  // screens turant apna data refresh kar sakein.
  final StreamController<void> _changeController =
      StreamController<void>.broadcast();
  Stream<void> get onDataChanged => _changeController.stream;

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _dataSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _profileSub;

  /// String keys jo Firestore data/main document mein sync hote hain.
  static const stringKeys = {
    'companyFarmers',
    'officeManagers',
    'fieldManagers',
    'feedStockMap',
    'medicineStockList',
    'feedPurchaseHistory',
    'labourExpenseHistory',
    'otherExpenseHistory',

    // ✅ MISSING KEYS ADDED HERE
    'chicksPurchaseHistory',
    'globalActivityLogs', // Recent Activity
    'medicinePurchaseHistory',
    'chickSalesHistory', // Sales Data
    'feedSalesHistory',
    'medicineSalesHistory',
    'chickenLiftingSaleHistory',
    'salesHistory', // Common sales key
    // ========================
    'rule1SettlementConfig',
    'rule2SettlementConfig',
    'feedConsumptionRuleConfig',
    'weightGrowthRuleConfig',
    'runningCostConfig',
    'performanceAlertConfig',
    'personalFarmers',
    'password', // legacy owner password — Firebase Auth primary hai
    'ownerSignature', // Owner ka signature — base64 encoded image string
    'customRoles', // Owner ke banaye custom role names (Office/Field Manager se alag)
    'rolePermissions', // Har role ke module-wise View/Add/Edit/Delete permissions
    'personPermissions', // Har individual staff member (name+phone) ka custom permission override
    'farmerAllocationMode', // ✅ NEW — single ya multiple allocation mode
    'staffPerformanceBenchmarkConfig', // ✅ NEW — Staff Performance ke Good/Average/Poor numbers
    'subscriptionStatus', // 'trial' | 'active' | 'expired'
    'trialExpiry', // ISO8601 string — company banne ke 7 din baad
    // ✅ NEW — Company Farmer apne profile ki galat lagti details ke liye
    // "correction request" bhejta hai; Owner/Office Manager ise apne
    // Correction Requests screen mein dekh ke approve/dismiss karte hain.
    'farmerCorrectionRequests',
  };

  static const intKeys = {
    'minLiftingDays',
    'maxLiftingDays',
    'appliedCompanyRuleId',
    // ✅ NEW — paid-plan ki expiry date, millis-since-epoch mein. Firestore
    // mein ye asal mein 'subscriptionExpiry' naam se Timestamp type mein
    // store hoti hai (billing website ke Cloud Function se) — isliye
    // generic sync loop isse handle nahi kar sakta. _writeDataDocToPrefs
    // mein alag se convert karke isi naam se save hota hai.
    'subscriptionExpiryMs',
  };

  // 🔒 SECURITY — ye keys SERVER (Cloud Functions / Admin SDK) control karta
  // hai. App inhe Firestore se sirf PADHTA hai (hydrate/realtime listener se
  // local prefs mein), kabhi wapas cloud par PUSH nahi karta. firestore.rules
  // bhi in keys par client writes block karte hain.
  static const _serverControlledKeys = {
    'subscriptionStatus',
    'trialExpiry',
    'subscriptionExpiryMs',
  };

  bool _hydrated = false;
  String? _activeCompanyId;

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _companies =>
      _db.collection('companies');

  CollectionReference<Map<String, dynamic>> get _phoneLookup =>
      _db.collection('phone_lookup');

  CollectionReference<Map<String, dynamic>> get _users =>
      _db.collection('users');

  DocumentReference<Map<String, dynamic>> _companyRef(String companyId) =>
      _companies.doc(companyId);

  DocumentReference<Map<String, dynamic>> _dataRef(String companyId) =>
      _companyRef(companyId).collection('data').doc('main');

  // ── PUBLIC API ────────────────────────────────────────────────────────────

  // ✅ FIX — pehle yahan is method ka ek purana duplicate version bhi tha
  // (bina _startRealtimeListeners call ke). Wo duplicate hata diya gaya hai,
  // ab sirf ye ek hi (updated) version hai jo realtime listener bhi start karta hai.
  Future<void> activateCompany(String companyId) async {
    _activeCompanyId = companyId;
    _hydrated = false;
    await hydrateFromCloud(companyId);
    _startRealtimeListeners(companyId); // ✅ FIX
  }

  Future<void> hydrateFromCloud(String companyId) async {
    _activeCompanyId = companyId;
    final prefs = await SharedPreferences.getInstance();

    if (!FirebaseBootstrap.isReady) {
      _hydrated = true;
      return;
    }

    try {
      // Profile aur data/main ek saath padho (pehle ek ke baad ek padhte the).
      final snaps = await Future.wait([
        _companyRef(companyId).get(),
        _dataRef(companyId).get(),
      ]);
      final profileSnap = snaps[0];
      final dataSnap = snaps[1];

      if (profileSnap.exists) {
        final profile = profileSnap.data() ?? {};
        await _writeProfileToPrefs(prefs, profile);
      }

      if (dataSnap.exists) {
        final data = dataSnap.data() ?? {};
        await _writeDataDocToPrefs(prefs, data);
      }

      _hydrated = true;
      _startRealtimeListeners(companyId); // ✅ FIX — pehli baar hydrate
      // hote hi bhi listener start ho jaye
      debugPrint('[CompanyStore] Hydrated company $companyId from Firestore.');
    } catch (e, st) {
      debugPrint('[CompanyStore] hydrate failed: $e\n$st');
      _hydrated = true; // local cache use karo
    }
  }

  // ✅ FIX — naya method: Firestore ka real-time listener. Jab bhi is
  // company ka data/main document kahi se bhi update hota hai, Firestore
  // khud turant is listener ko naya snapshot bhej deta hai.
  void _startRealtimeListeners(String companyId) {
    if (!FirebaseBootstrap.isReady) return;

    _dataSub?.cancel();
    _profileSub?.cancel();

    _dataSub = _dataRef(companyId).snapshots().listen(
      (snap) async {
        if (!snap.exists) return;
        final data = snap.data() ?? {};
        final prefs = await SharedPreferences.getInstance();
        await _writeDataDocToPrefs(prefs, data);
        _changeController.add(null);
      },
      onError: (e) {
        debugPrint('[CompanyStore] realtime data listener error: $e');
      },
    );

    _profileSub = _companyRef(companyId).snapshots().listen(
      (snap) async {
        if (!snap.exists) return;
        final profile = snap.data() ?? {};
        final prefs = await SharedPreferences.getInstance();
        await _writeProfileToPrefs(prefs, profile);
        _changeController.add(null);
      },
      onError: (e) {
        debugPrint('[CompanyStore] realtime profile listener error: $e');
      },
    );
  }

  // ✅ FIX — logout/company-switch ke waqt listener band karo
  void stopRealtimeListeners() {
    _dataSub?.cancel();
    _profileSub?.cancel();
    _dataSub = null;
    _profileSub = null;
    _hydrated = false;
    _activeCompanyId = null;
  }

  /// Nayi company registration — empty data doc + profile.
  Future<void> createCompanyInCloud({
    required String companyId,
    required Map<String, dynamic> profile,
    Map<String, dynamic>? initialData,
  }) async {
    if (!FirebaseBootstrap.isReady) return;

    final now = FieldValue.serverTimestamp();
    final batch = _db.batch();

    batch.set(_companyRef(companyId), {
      ...profile,
      'createdAt': now,
      'updatedAt': now,
    });

    batch.set(_dataRef(companyId), {
      ...(initialData ?? _defaultData()),
      'updatedAt': now,
    });

    final ownerPhone = _normalizePhone(profile['phone']?.toString() ?? '');
    if (ownerPhone.isNotEmpty) {
      batch.set(_phoneLookup.doc(ownerPhone), {
        'companyId': companyId,
        'role': 'Owner',
        'authEmail': profile['authEmail'],
        'updatedAt': now,
      });
    }

    await batch.commit();
    await activateCompany(companyId);
  }

  Future<void> registerPhoneLookup({
    required String phone,
    required String companyId,
    required String role,
    String? authEmail,
    String? displayName,
  }) async {
    if (!FirebaseBootstrap.isReady) return;
    final normalized = _normalizePhone(phone);
    if (normalized.isEmpty) return;

    await _phoneLookup.doc(normalized).set({
      'companyId': companyId,
      'role': role,
      if (authEmail != null) 'authEmail': authEmail,
      if (displayName != null) 'displayName': displayName,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// ✅ Per-company farmer phone index — collection-group query ke liye.
  /// Global registerPhoneLookup() ki tarah overwrite nahi karta, kyunki
  /// har company apna alag doc rakhti hai: companies/{companyId}/farmerPhoneIndex/{phone}
  ///
  /// 🛑 FIX — pehle 'phone' field is document mein save hi nahi hoti thi,
  /// sirf document-ID (normalized phone) ke roop mein store hota tha.
  /// Isse collection-group query (jo comment mein mention hai) kabhi
  /// possible hi nahi thi — Firestore collection-group query field-value
  /// se match karti hai, sirf document-ID se saari companies mein search
  /// nahi kar sakti bina full path jaane. Ab 'phone' field bhi explicitly
  /// save karte hain, taaki resolveFarmerCompany Cloud Function ise
  /// query kar sake (dekho company_store.dart ka lookupFarmerCompany()).
  Future<void> registerFarmerPhoneIndex({
    required String companyId,
    required String phone,
    required String farmerId,
    required String farmerName,
    required String companyName,
  }) async {
    if (!FirebaseBootstrap.isReady) return;
    final normalized = _normalizePhone(phone);
    if (normalized.isEmpty) return;

    await _companyRef(
      companyId,
    ).collection('farmerPhoneIndex').doc(normalized).set({
      'phone': normalized, // 🛑 FIX — ab query karne layak field bhi hai
      'farmerId': farmerId,
      'farmerName': farmerName,
      'companyId': companyId,
      'companyName': companyName,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// ✅ REPAIR — purane farmers (jo index feature se pehle add hue the) ka
  /// `farmerPhoneIndex` doc bana deta hai. Sirf wahi likhta hai jo missing
  /// ho, isliye baar-baar chalane se koi nuksaan nahi. Login ke baad
  /// background mein chalta hai. Kitne naye index bane, wo count lautata hai.
  Future<int> repairFarmerPhoneIndex({
    required String companyId,
    required String companyName,
  }) async {
    if (!FirebaseBootstrap.isReady) return 0;
    final farmers = await getJsonList('companyFarmers');
    if (farmers.isEmpty) return 0;

    final existing = await _companyRef(
      companyId,
    ).collection('farmerPhoneIndex').get();
    final have = existing.docs.map((d) => d.id).toSet();

    var fixed = 0;
    for (final f in farmers) {
      final phone = _normalizePhone((f['phone'] ?? '').toString());
      if (phone.length != 10 || have.contains(phone)) continue;
      try {
        await registerFarmerPhoneIndex(
          companyId: companyId,
          phone: phone,
          farmerId: (f['id'] ?? '').toString(),
          farmerName: (f['name'] ?? '').toString(),
          companyName: companyName,
        );
        fixed++;
      } catch (e) {
        debugPrint(
          '[CompanyStore] repairFarmerPhoneIndex failed for $phone: $e',
        );
      }
    }
    if (fixed > 0) {
      debugPrint('[CompanyStore] repairFarmerPhoneIndex: $fixed index bane');
    }
    return fixed;
  }

  // 🛑 NAYA — Farmer ke phone number se uski company dhundhta hai, saari
  // companies mein collection-group search karke (Admin SDK ke through,
  // secure Cloud Function se — client kabhi seedha collection-group query
  // nahi chalata). Ye farmer login flow (Company Farmer tab) ke liye hai,
  // jahan farmer ko khud apni companyId pata nahi hoti.
  Future<Map<String, dynamic>?> lookupFarmerCompany(String phone) async {
    if (!FirebaseBootstrap.isReady) return null;
    final normalized = _normalizePhone(phone);
    if (normalized.isEmpty) return null;

    try {
      final data = await CloudFunctionsClient.call('resolveFarmerCompany', {
        'phone': normalized,
      });

      if (data['exists'] != true) return null;

      return {
        'companyId': data['companyId'],
        'farmerId': data['farmerId'],
        'farmerName': data['farmerName'],
        'companyName': data['companyName'],
      };
    } catch (e) {
      debugPrint(
        '[CompanyStore] lookupFarmerCompany (resolveFarmerCompany) failed: $e',
      );
      return null;
    }
  }

  Future<void> registerStaffMembership({
    required String companyId,
    required String staffUid,
    required String phone,
    required String role,
    required String displayName,
  }) async {
    await _db
        .collection('companies')
        .doc(companyId)
        .collection('staff')
        .doc(staffUid)
        .set({
          'phone': phone,
          'role': role,
          'displayName': displayName,
          'createdAt': FieldValue.serverTimestamp(),
        });
  }

  // 🛑 FIX — phone_lookup ab client se DIRECT Firestore read nahi hoti.
  // Pehle yahan `_phoneLookup.doc(normalized).get()` seedha Firestore se
  // padhta tha — jo login/forgot-password/company-farmer-check flows mein
  // LOGIN SE PEHLE (user abhi signed-in nahi hota) call hota tha, aur
  // firestore.rules ka "allow read: if isSignedIn()" hamesha permission-
  // denied deta tha.
  //
  // Ab isके bajaye secure Cloud Function `resolvePhoneLookup` call hoti
  // hai, jo Admin SDK se padhti hai (security rules bypass, koi auth
  // zaroorat nahi) aur sirf zaroori fields wapas bhejti hai. Return type
  // aur shape bilkul same rakha hai (companyId/role/authEmail/displayName
  // wala Map), taaki isko call karne wale saare existing functions
  // (AuthService ke login/registration methods, forgot-password flow)
  // bina kisi badlaav ke chalte rahein.
  Future<Map<String, dynamic>?> lookupPhone(String phone) async {
    if (!FirebaseBootstrap.isReady) return null;
    final normalized = _normalizePhone(phone);
    if (normalized.isEmpty) return null;

    try {
      final data = await CloudFunctionsClient.call('resolvePhoneLookup', {
        'phone': normalized,
      });

      if (data['exists'] != true) return null;

      return {
        'companyId': data['companyId'],
        'role': data['role'],
        'authEmail': data['authEmail'],
        'displayName': data['displayName'],
      };
    } catch (e) {
      debugPrint('[CompanyStore] lookupPhone (resolvePhoneLookup) failed: $e');
      return null;
    }
  }

  Future<void> linkAuthUser({
    required String authUid,
    required String companyId,
    required String role,
    required String phone,
    String? displayName,
  }) async {
    if (!FirebaseBootstrap.isReady) return;
    await _users.doc(authUid).set({
      'companyId': companyId,
      'role': role,
      'phone': _normalizePhone(phone),
      if (displayName != null) 'displayName': displayName,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> updateProfile(Map<String, dynamic> profile) async {
    final companyId = await SessionService.companyId;
    if (companyId == null) return;

    final prefs = await SharedPreferences.getInstance();
    await _writeProfileToPrefs(prefs, profile);

    if (!FirebaseBootstrap.isReady) return;
    await _companyRef(companyId).set({
      ...profile,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  // ── String getters/setters (SharedPreferences compatible) ───────────────────

  Future<String?> getString(String key) async {
    await _ensureHydrated();
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  Future<void> setString(String key, String value) async {
    await _ensureHydrated();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
    await _pushStringKeyToCloud(key, value);
  }

  Future<int?> getInt(String key) async {
    await _ensureHydrated();
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(key);
  }

  Future<void> setInt(String key, int value) async {
    await _ensureHydrated();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(key, value);
    await _pushIntKeyToCloud(key, value);
  }

  /// Poora data document ek saath cloud par save (batch operations ke baad).
  Future<void> syncAllToCloud() async {
    final companyId = _activeCompanyId ?? await SessionService.companyId;
    if (companyId == null || !FirebaseBootstrap.isReady) return;

    final prefs = await SharedPreferences.getInstance();
    final payload = <String, dynamic>{
      'updatedAt': FieldValue.serverTimestamp(),
    };

    for (final key in stringKeys) {
      // 🔒 subscription/trial keys server-controlled hain — kabhi push nahi.
      if (_serverControlledKeys.contains(key)) continue;
      final v = prefs.getString(key);
      if (v != null) payload[key] = v;
    }
    for (final key in intKeys) {
      // 🔒 'subscriptionExpiryMs' local-only (server ke 'subscriptionExpiry'
      // Timestamp se banta hai) — cloud par kabhi wapas push nahi hota.
      if (_serverControlledKeys.contains(key)) continue;
      final v = prefs.getInt(key);
      if (v != null) payload[key] = v;
    }

    await _dataRef(companyId).set(payload, SetOptions(merge: true));
  }

  Future<void> deleteCompanyFromCloud(String companyId) async {
    if (!FirebaseBootstrap.isReady) return;
    // Note: subcollections need recursive delete in production (Cloud Function).
    await _dataRef(companyId).delete();
    await _companyRef(companyId).delete();
  }

  // ── Helpers for JSON lists ────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getJsonList(String key) async {
    final raw = await getString(key);
    if (raw == null || raw.isEmpty) return [];
    try {
      return List<Map<String, dynamic>>.from(json.decode(raw));
    } catch (_) {
      return [];
    }
  }

  Future<void> saveJsonList(String key, List<Map<String, dynamic>> list) async {
    await setString(key, json.encode(list));
  }

  Future<Map<String, double>> getFeedStockMap() async {
    final raw = await getString('feedStockMap');
    if (raw == null) {
      return {'Starter': 0.0, 'Grower': 0.0, 'Finisher': 0.0};
    }
    try {
      final decoded = Map<String, dynamic>.from(json.decode(raw));
      return decoded.map((k, v) => MapEntry(k, (v as num).toDouble()));
    } catch (_) {
      return {'Starter': 0.0, 'Grower': 0.0, 'Finisher': 0.0};
    }
  }

  Future<void> saveFeedStockMap(Map<String, double> map) async {
    await setString('feedStockMap', json.encode(map));
  }

  // ── Private ───────────────────────────────────────────────────────────────

  Future<void> _ensureHydrated() async {
    if (_hydrated) return;
    final companyId = await SessionService.companyId;
    if (companyId != null) {
      await hydrateFromCloud(companyId);
    } else {
      _hydrated = true;
    }
  }

  Map<String, dynamic> _defaultData() => {
    'companyFarmers': '[]',
    'officeManagers': '[]',
    'fieldManagers': '[]',
    'feedStockMap': json.encode({
      'Starter': 0.0,
      'Grower': 0.0,
      'Finisher': 0.0,
    }),
    'medicineStockList': '[]',
    'feedPurchaseHistory': '[]',
    'labourExpenseHistory': '[]',
    'otherExpenseHistory': '[]',
    'minLiftingDays': 23,
    'maxLiftingDays': 60,
    'appliedCompanyRuleId': 1,
    // 🔒 SECURITY — 7-din ka free trial ab SERVER set karta hai (Cloud
    // Function `initCompanyTrial`, server ki clock + company ke createdAt
    // se). Pehle yahan device ki clock se 'trialExpiry' banti thi, jise
    // koi bhi badal sakta tha. Jab tak server field likhta hai (kuch
    // second), PermissionService.isAccountActive() missing field ko
    // "active" maanta hai, isliye koi lock/flicker nahi aata.
  };

  Future<void> _writeProfileToPrefs(
    SharedPreferences prefs,
    Map<String, dynamic> profile,
  ) async {
    for (final entry in profile.entries) {
      final k = entry.key;
      if (entry.value == null) continue;
      if (k == 'createdAt' || k == 'updatedAt') continue;
      // ✅ FIX — 'phone' ko yahan se explicitly EXCLUDE kiya gaya hai.
      //
      // Ye Firestore document (companies/{companyId}) hamesha COMPANY
      // OWNER ka apna registration profile hota hai — iska 'phone' field
      // hamesha Owner ka phone number hota hai, chahe abhi login kaun bhi
      // ho (Owner, Office Manager, Field Manager, ya Company Farmer).
      //
      // SessionService.phone ('phone' SharedPreferences key) ka matlab
      // hamesha "ABHI KAUN LOGIN HAI" hota hai — jo login ke waqt
      // (AuthService._finalizeSession ya main.dart cold-start restore)
      // explicitly set hota hai. Pehle ye generic loop dono alag concepts
      // ko ek hi key ('phone') mein mix kar deta tha — jab bhi
      // hydrateFromCloud() ya real-time listener (_startRealtimeListeners)
      // chalta (jo poori app session mein baar-baar chal sakta hai), ye
      // Owner ka phone Company Farmer/Manager ke session phone ko
      // silently overwrite kar deta tha. Isse farmer ka apna phone-based
      // data lookup (FarmerDashboard mein) fail ho jaata tha — batch
      // gayab, naam Owner ka dikhna, waghera.
      //
      // 'phone' ko kabhi is generic sync ki zaroorat nahi thi — login ke
      // har path (fresh login + cold-start restore) already khud
      // SessionService.phone ko sahi (jo login kar raha hai uska) phone
      // se set karta hai. Isliye yahan se hata dena 100% safe hai aur
      // corruption ko permanently rok deta hai — Owner ke liye bhi kuch
      // nahi badalta (uska phone waisay hi login ke waqt set ho jaata hai).
      if (k == 'phone') continue;
      if (entry.value is String) {
        await prefs.setString(k, entry.value as String);
      } else if (entry.value is int) {
        await prefs.setInt(k, entry.value as int);
      } else if (entry.value is bool) {
        await prefs.setBool(k, entry.value as bool);
      }
    }
  }

  Future<void> _writeDataDocToPrefs(
    SharedPreferences prefs,
    Map<String, dynamic> data,
  ) async {
    for (final key in stringKeys) {
      if (data.containsKey(key) && data[key] is String) {
        await prefs.setString(key, data[key] as String);
      }
    }
    for (final key in intKeys) {
      if (data.containsKey(key) && data[key] is int) {
        await prefs.setInt(key, data[key] as int);
      } else if (data.containsKey(key) && data[key] is num) {
        await prefs.setInt(key, (data[key] as num).toInt());
      }
    }

    // ✅ NEW — 'subscriptionExpiry' billing website ke Cloud Function se
    // Firestore Timestamp type mein aata hai (naam alag hai aur type bhi
    // String/int nahi hai), isliye upar wale generic loops isse pakड़ nahi
    // paate. Yahan alag se handle karke millis-since-epoch int banake
    // 'subscriptionExpiryMs' naam se save karte hain — PermissionService
    // isi naye field ko expiry-warning banner ke liye use karta hai.
    final rawExpiry = data['subscriptionExpiry'];
    if (rawExpiry is Timestamp) {
      await prefs.setInt(
        'subscriptionExpiryMs',
        rawExpiry.millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _pushStringKeyToCloud(String key, String value) async {
    if (!stringKeys.contains(key)) return;
    if (_serverControlledKeys.contains(key)) return; // 🔒 server-only
    final companyId = _activeCompanyId ?? await SessionService.companyId;
    if (companyId == null || !FirebaseBootstrap.isReady) return;

    await _dataRef(companyId).set({
      key: value,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> _pushIntKeyToCloud(String key, int value) async {
    if (!intKeys.contains(key)) return;
    if (_serverControlledKeys.contains(key)) return; // 🔒 server-only
    final companyId = _activeCompanyId ?? await SessionService.companyId;
    if (companyId == null || !FirebaseBootstrap.isReady) return;

    await _dataRef(companyId).set({
      key: value,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  static String _normalizePhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 10) return digits.substring(digits.length - 10);
    return digits;
  }

  /// Manager / farmer ke liye synthetic Firebase email.
  static String syntheticEmail({
    required String companyId,
    required String phone,
  }) {
    final p = _normalizePhone(phone);
    return '$companyId.$p@poultrypro.app'.toLowerCase();
  }
}

// ✅ FIX — Reusable mixin: koi bhi State class jo real-time cloud sync
// chahti hai, wo baar-baar StreamSubscription boilerplate likhne ke bajaye
// sirf ye mixin use kare aur "onCloudDataChanged()" override kare.
mixin CloudSyncMixin<T extends StatefulWidget> on State<T> {
  StreamSubscription<void>? _cloudSyncSub;

  void onCloudDataChanged();

  void startCloudSync() {
    _cloudSyncSub = CompanyStore.instance.onDataChanged.listen((_) {
      if (mounted) onCloudDataChanged();
    });
  }

  void stopCloudSync() {
    _cloudSyncSub?.cancel();
  }
}
