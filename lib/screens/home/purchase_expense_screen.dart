import 'dart:async'; // ✅ EDIT: StreamSubscription + Timer ke liye
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';
import 'dart:math';
import 'package:poultrypro/services/company_store.dart';
import 'package:poultrypro/services/session_service.dart';
import '../../services/permission_service.dart'; // ✅ EDIT 1
import '../../services/activity_logger.dart';
import '../../widgets/permission_gate.dart'; // ✅ FIX — PermissionGate/PermissionScreenGate ke liye

// ═══════════════════════════════════════════════════════════════════════════
// 🔗 SHARED HELPERS — Farmer ka batch dhoondhna / naya batch ID banana
// (Chicks/Feed/Medicine teeno allocation flows yahi use karte hain, taaki
// batch-creation ka pattern farmer_profile_screen.dart jaisa hi rahe.)
// ═══════════════════════════════════════════════════════════════════════════

const List<String> kRunningBatchStatuses = [
  'ACTIVE',
  'LIFTING READY',
  'PARTIAL LIFTED',
];

/// Farmer ke batches mein se abhi "running" (not completed) batch dhoondo.
/// Null aata hai agar koi running batch nahi hai (ya batches hi nahi hain).
Map<String, dynamic>? findRunningBatch(Map<String, dynamic> farmer) {
  final batches = (farmer['batches'] as List?) ?? [];
  for (var b in batches) {
    final status = (b['status'] ?? '').toString().toUpperCase();
    if (kRunningBatchStatuses.contains(status)) {
      return Map<String, dynamic>.from(b as Map);
    }
  }
  return null;
}

/// Farmer ke COMPLETED (ended) batches ki list — purane/back-batch select
/// karne ke liye (Feed/Medicine allocation mein use hota hai).
List<Map<String, dynamic>> findCompletedBatches(Map<String, dynamic> farmer) {
  final batches = (farmer['batches'] as List?) ?? [];
  return batches
      .where((b) => (b['status'] ?? '').toString().toUpperCase() == 'COMPLETED')
      .map((b) => Map<String, dynamic>.from(b as Map))
      .toList();
}

/// farmer_profile_screen.dart jaisa hi Batch ID format:
/// "<3-letter-prefix>001-LOT-<lotNumber padded>"
String generateBatchId(Map<String, dynamic> farmer) {
  final batches = (farmer['batches'] as List?) ?? [];
  int lotNumber = batches.length + 1;
  String farmerName = farmer['name']?.toString() ?? 'FAR';
  String prefix = farmerName.trim().length >= 3
      ? farmerName.trim().substring(0, 3).toUpperCase()
      : farmerName.trim().toUpperCase().padRight(3, 'X');
  return '${prefix}001-LOT-${lotNumber.toString().padLeft(3, '0')}';
}

/// ✅ NEW: Purchase entries mein date ISO format ("2026-07-08T13:40...")
/// mein save hoti hai, lekin batch ka "startDate" hamesha "dd/MM/yyyy"
/// format mein hona chahiye (farmer_profile_screen.dart jaisa) — warna
/// Batch Tracking Details screen mein overflow/galat calculation hoti hai.
String formatDateForBatch(String? rawDate) {
  if (rawDate == null || rawDate.trim().isEmpty) {
    final now = DateTime.now();
    return '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
  }
  try {
    final d = DateTime.parse(rawDate);
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  } catch (_) {
    // Already "dd/MM/yyyy" jaisa kisi aur format mein ho, waisa hi rehne do
    return rawDate;
  }
}

/// ✅ NEW: Common date-picker row — purchase/allocation forms mein "Date"
/// field ke liye reuse hota hai. Default hamesha AAJ ki date hoti hai;
/// user tap karke change kar sakta hai.
/// ✅ NEW: ISO ("2026-10-10T13:40...") ya "dd/MM/yyyy" — dono format ki date
/// parse karta hai. Parse na ho to null.
DateTime? parseFlexibleDate(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    return DateTime.parse(raw.trim());
  } catch (_) {}
  final m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})').firstMatch(raw.trim());
  if (m != null) {
    return DateTime(
      int.parse(m.group(3)!),
      int.parse(m.group(2)!),
      int.parse(m.group(1)!),
    );
  }
  return null;
}

/// ✅ NEW: Sirf date (time hata ke) — compare karne ke liye.
DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// ✅ NEW: Allocation ki date, purchase date se PEHLE hai kya?
bool isBeforePurchaseDate(DateTime allocDate, DateTime purchaseDate) =>
    dateOnly(allocDate).isBefore(dateOnly(purchaseDate));

/// ✅ NEW: Naye picked date ke saath purana time-of-day jod do — taaki
/// purchase ki "date" (jo ek key bhi hai) hamesha unique rahe.
DateTime mergePickedDate(DateTime picked, DateTime? original) {
  final o = original ?? DateTime.now();
  return DateTime(
    picked.year,
    picked.month,
    picked.day,
    o.hour,
    o.minute,
    o.second,
    o.millisecond,
  );
}

String formatDMY(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

/// ✅ NEW: STRONG WARNING — allocation date, purchase date se pehle ki hai.
/// true = user ne phir bhi save karne ko bola. false = wapas jaakar date
/// theek karni hai (default / safe option).
Future<bool> confirmEarlyAllocation({
  required BuildContext context,
  required DateTime purchaseDate,
  required DateTime allocDate,
  required String lotName,
  String itemLabel = 'Maal',
}) async {
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      backgroundColor: Colors.red.shade50,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.red.shade700, width: 2),
      ),
      title: Row(
        children: [
          Icon(Icons.dangerous_rounded, color: Colors.red.shade800, size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '⛔ KHABARDAAR! Galat Date',
              style: TextStyle(
                color: Colors.red.shade900,
                fontWeight: FontWeight.w900,
                fontSize: 17,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '"$lotName" ka $itemLabel ${formatDMY(purchaseDate)} ko kharida gaya tha.',
              style: const TextStyle(fontSize: 14),
            ),
            const SizedBox(height: 10),
            Text(
              'Aap ${formatDMY(allocDate)} ko allocate dikha rahe hain — yaani KHARIDNE SE PEHLE hi maal de diya! Ye ho hi nahi sakta.',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: Colors.red.shade900,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'Galat date se hisaab, batch ki start date aur reports sab bigad jayenge. Date theek karna hi sahi hai.',
              style: TextStyle(fontSize: 13, color: Colors.black87),
            ),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            'Phir Bhi Save Karo',
            style: TextStyle(color: Colors.red.shade800, fontSize: 12),
          ),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green.shade700,
            foregroundColor: Colors.white,
          ),
          child: const Text('Wapas Jao, Date Sahi Karo'),
        ),
      ],
    ),
  );
  return res == true;
}

/// ✅ NEW: STRONG WARNING — purchase date aage badhane se kuch allocations
/// ab purchase se PEHLE ki ho jayengi.
Future<bool> confirmPurchaseDateAfterAllocations({
  required BuildContext context,
  required DateTime newPurchaseDate,
  required int earlyCount,
  required DateTime earliestAllocDate,
}) async {
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      backgroundColor: Colors.red.shade50,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.red.shade700, width: 2),
      ),
      title: Row(
        children: [
          Icon(Icons.dangerous_rounded, color: Colors.red.shade800, size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '⛔ KHABARDAAR! Date Mel Nahi Khati',
              style: TextStyle(
                color: Colors.red.shade900,
                fontWeight: FontWeight.w900,
                fontSize: 17,
              ),
            ),
          ),
        ],
      ),
      content: Text(
        'Naya purchase date ${formatDMY(newPurchaseDate)} hai, lekin is lot ke $earlyCount allocation isse PEHLE ke hain (sabse purana ${formatDMY(earliestAllocDate)}).\n\nYaani maal kharidne se pehle hi baant diya gaya dikhega. Hisaab bigad sakta hai — pehle un allocations ki date theek karo.',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: Colors.red.shade900,
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            'Phir Bhi Save Karo',
            style: TextStyle(color: Colors.red.shade800, fontSize: 12),
          ),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green.shade700,
            foregroundColor: Colors.white,
          ),
          child: const Text('Wapas Jao, Date Sahi Karo'),
        ),
      ],
    ),
  );
  return res == true;
}

/// ✅ NEW: Running-stock (Feed/Medicine) ke liye date-wise stock check.
/// isIn = true → maal aaya (purchase), false → maal gaya (allocation/sale).
class StockEvent {
  final DateTime date;
  final double qty;
  final bool isIn;
  const StockEvent(this.date, this.qty, this.isIn);
}

class StockShortage {
  final DateTime date; // pehli date jis din stock negative hua
  final double shortage; // kitna kam pada
  const StockShortage(this.date, this.shortage);
}

double stockNum(dynamic v) =>
    v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);

/// Events ko date-wise chalao (same din: pehle purchase, phir nikasi).
/// Koi bhi din stock zero se neeche gaya to pehli aisi date return hoti hai.
StockShortage? findStockShortage(List<StockEvent> events) {
  final sorted = List<StockEvent>.from(events);
  sorted.sort((a, b) {
    final c = dateOnly(a.date).compareTo(dateOnly(b.date));
    if (c != 0) return c;
    if (a.isIn == b.isIn) return 0;
    return a.isIn ? -1 : 1;
  });
  double bal = 0.0;
  for (final e in sorted) {
    bal += e.isIn ? e.qty : -e.qty;
    if (bal < -0.000001) return StockShortage(dateOnly(e.date), -bal);
  }
  return null;
}

/// Badlav ke BAAD ki situation, pehle se kharab hai to hi warning (purana
/// kharab data baar-baar na chillaye).
bool isWorseShortage(StockShortage? before, StockShortage? after) {
  if (after == null) return false;
  if (before == null) return true;
  if (after.date.isBefore(before.date)) return true;
  return after.shortage > before.shortage + 0.000001;
}

/// Feed ke ek type ke saare events. Optional: ek purchase/allocation ko
/// badla hua maan kar, ya ek naya allocation jod kar check karne ke liye.
List<StockEvent> buildFeedEvents(
  Map<String, dynamic> feedType, {
  int? replacePurchaseIndex,
  Map<String, dynamic>? newPurchase,
  int? replaceAllocIndex,
  Map<String, dynamic>? newAlloc,
  Map<String, dynamic>? addAlloc,
}) {
  final events = <StockEvent>[];
  final purchases = (feedType['purchaseHistory'] as List?) ?? [];
  for (int i = 0; i < purchases.length; i++) {
    final Map p = (i == replacePurchaseIndex && newPurchase != null)
        ? newPurchase
        : (purchases[i] as Map);
    final d = parseFlexibleDate(p['date']?.toString()) ?? DateTime(2000);
    events.add(StockEvent(d, stockNum(p['bags']), true));
  }
  final allocs = (feedType['allocations'] as List?) ?? [];
  for (int i = 0; i < allocs.length; i++) {
    final Map a = (i == replaceAllocIndex && newAlloc != null)
        ? newAlloc
        : (allocs[i] as Map);
    final d = parseFlexibleDate(a['allocatedOn']?.toString()) ?? DateTime(2100);
    events.add(StockEvent(d, stockNum(a['qty']), false));
  }
  if (addAlloc != null) {
    final d =
        parseFlexibleDate(addAlloc['allocatedOn']?.toString()) ??
        DateTime.now();
    events.add(StockEvent(d, stockNum(addAlloc['qty']), false));
  }
  final sales = (feedType['privateSales'] as List?) ?? [];
  for (final sale in sales) {
    final Map m = sale as Map;
    final d = parseFlexibleDate(m['date']?.toString()) ?? DateTime(2100);
    events.add(StockEvent(d, stockNum(m['qty']), false));
  }
  return events;
}

/// Naya feed allocation (S/G/F quantities, ek date par) — kis type mein us
/// date tak maal kam padega? Warning ki lines return hoti hain.
List<String> feedAddShortageLines(
  List<Map<String, dynamic>> stock,
  Map<String, double> qtyByType,
  DateTime allocDate,
) {
  final lines = <String>[];
  for (final id in kFeedTypeIds) {
    final double q = qtyByType[id] ?? 0.0;
    if (q <= 0) continue;
    final entry = stock.firstWhere((s) => s['id'] == id, orElse: () => {});
    if (entry.isEmpty) continue;
    final before = findStockShortage(buildFeedEvents(entry));
    final after = findStockShortage(
      buildFeedEvents(
        entry,
        addAlloc: {'qty': q, 'allocatedOn': allocDate.toIso8601String()},
      ),
    );
    if (isWorseShortage(before, after)) {
      lines.add(
        '${kFeedTypeNames[id] ?? id}: ${formatDMY(after!.date)} ko ${after.shortage.toStringAsFixed(0)} bag kam padega — us din tak itna maal aaya hi nahi tha.',
      );
    }
  }
  return lines;
}

/// ✅ NEW: Medicine ke private sales (medicineSalesHistory) se is medicine ki
/// nikasi — [{date, qty(base unit)}].
Future<List<Map<String, dynamic>>> loadMedicineSaleLines(String mId) async {
  final lines = <Map<String, dynamic>>[];
  final String? sj = await CompanyStore.instance.getString(
    'medicineSalesHistory',
  );
  if (sj == null) return lines;
  try {
    final List<dynamic> raw = json.decode(sj);
    for (final sale in raw) {
      final items = sale['items'] as List<dynamic>? ?? [];
      for (final item in items) {
        if (item['medicineId']?.toString() != mId) continue;
        lines.add({
          'date': sale['date']?.toString(),
          'qty': stockNum(item['qtyInBaseUnit'] ?? item['qty']),
        });
      }
    }
  } catch (_) {}
  return lines;
}

/// Medicine ke saare stock-in / stock-out events (base unit mein).
List<StockEvent> buildMedicineEvents(
  Map<String, dynamic> med,
  List<Map<String, dynamic>> saleLines, {
  int? replacePurchaseIndex,
  Map<String, dynamic>? newPurchase,
  int? replaceAllocIndex,
  Map<String, dynamic>? newAlloc,
  Map<String, dynamic>? addAlloc,
}) {
  final events = <StockEvent>[];
  final purchases = (med['purchaseHistory'] as List?) ?? [];
  for (int i = 0; i < purchases.length; i++) {
    final Map p = (i == replacePurchaseIndex && newPurchase != null)
        ? newPurchase
        : (purchases[i] as Map);
    final d = parseFlexibleDate(p['date']?.toString()) ?? DateTime(2000);
    events.add(StockEvent(d, stockNum(p['qtyInBaseUnit'] ?? p['qty']), true));
  }
  final allocs = (med['allocations'] as List?) ?? [];
  for (int i = 0; i < allocs.length; i++) {
    final Map a = (i == replaceAllocIndex && newAlloc != null)
        ? newAlloc
        : (allocs[i] as Map);
    final d =
        parseFlexibleDate((a['allocatedOn'] ?? a['date'])?.toString()) ??
        DateTime(2100);
    events.add(StockEvent(d, stockNum(a['qtyInBaseUnit'] ?? a['qty']), false));
  }
  if (addAlloc != null) {
    final d =
        parseFlexibleDate(addAlloc['allocatedOn']?.toString()) ??
        DateTime.now();
    events.add(
      StockEvent(
        d,
        stockNum(addAlloc['qtyInBaseUnit'] ?? addAlloc['qty']),
        false,
      ),
    );
  }
  for (final sl in saleLines) {
    final d = parseFlexibleDate(sl['date']?.toString()) ?? DateTime(2100);
    events.add(StockEvent(d, stockNum(sl['qty']), false));
  }
  return events;
}

/// Badlav ke baad medicine ka stock kisi din kam padta hai? Warning line ya null.
String? medicineShortageMessage(
  Map<String, dynamic> med,
  List<Map<String, dynamic>> saleLines, {
  int? replacePurchaseIndex,
  Map<String, dynamic>? newPurchase,
  int? replaceAllocIndex,
  Map<String, dynamic>? newAlloc,
  Map<String, dynamic>? addAlloc,
  String suffix = 'us din tak itna maal aaya hi nahi tha.',
}) {
  final before = findStockShortage(buildMedicineEvents(med, saleLines));
  final after = findStockShortage(
    buildMedicineEvents(
      med,
      saleLines,
      replacePurchaseIndex: replacePurchaseIndex,
      newPurchase: newPurchase,
      replaceAllocIndex: replaceAllocIndex,
      newAlloc: newAlloc,
      addAlloc: addAlloc,
    ),
  );
  if (!isWorseShortage(before, after)) return null;
  final unit = med['unit']?.toString() ?? '';
  return '${med['name'] ?? 'Medicine'}: ${formatDMY(after!.date)} ko ${after.shortage.toStringAsFixed(2)} $unit kam padega — $suffix';
}

/// ✅ NEW: STRONG WARNING — date-wise stock kam pad raha hai.
Future<bool> confirmStockShortage({
  required BuildContext context,
  required List<String> lines,
  String title = '⛔ KHABARDAAR! Maal Pehle Tha Hi Nahi',
}) async {
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      backgroundColor: Colors.red.shade50,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.red.shade700, width: 2),
      ),
      title: Row(
        children: [
          Icon(Icons.dangerous_rounded, color: Colors.red.shade800, size: 30),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: Colors.red.shade900,
                fontWeight: FontWeight.w900,
                fontSize: 17,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Is date ke hisaab se stock kam pad raha hai:',
              style: TextStyle(fontSize: 14),
            ),
            const SizedBox(height: 8),
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '• $l',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.red.shade900,
                  ),
                ),
              ),
            const SizedBox(height: 6),
            const Text(
              'Galat date se stock, cost aur reports sab bigad sakte hain. Date theek karna hi sahi hai.',
              style: TextStyle(fontSize: 13, color: Colors.black87),
            ),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            'Phir Bhi Save Karo',
            style: TextStyle(color: Colors.red.shade800, fontSize: 12),
          ),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.green.shade700,
            foregroundColor: Colors.white,
          ),
          child: const Text('Wapas Jao, Date Sahi Karo'),
        ),
      ],
    ),
  );
  return res == true;
}

Widget buildDatePickerField({
  required BuildContext context,
  required DateTime selectedDate,
  required void Function(DateTime) onChanged,
  String label = 'Date',
  bool enabled = true, // ✅ NEW: view mode mein sirf dikhao, tap band
}) {
  return InkWell(
    borderRadius: BorderRadius.circular(10),
    onTap: !enabled
        ? null
        : () async {
            final DateTime first = DateTime(2020, 1, 1);
            final DateTime last = DateTime.now();
            DateTime initial = selectedDate;
            if (initial.isBefore(first)) initial = first;
            if (initial.isAfter(last)) initial = last;
            final DateTime? picked = await showDatePicker(
              context: context,
              initialDate: initial,
              firstDate: first,
              lastDate: last,
            );
            if (picked != null) onChanged(picked);
          },
    child: InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        enabled: enabled,
        prefixIcon: const Icon(Icons.calendar_today_rounded, size: 18),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 14,
        ),
      ),
      child: Text(
        '${selectedDate.day.toString().padLeft(2, '0')}/${selectedDate.month.toString().padLeft(2, '0')}/${selectedDate.year}',
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 📦 STEP 1: ChicksPurchase DATA MODEL
// ═══════════════════════════════════════════════════════════════════════════
class ChicksPurchase {
  final String company;
  final String breed;
  final double totalQty;
  final double rate;
  final double effectiveRate;
  final double totalAmount;
  final String date;
  final String addedByName;
  final String addedByRole;
  List<Map<String, dynamic>> allocations;

  ChicksPurchase({
    required this.company,
    required this.breed,
    required this.totalQty,
    required this.rate,
    required this.effectiveRate,
    required this.totalAmount,
    required this.date,
    required this.addedByName,
    this.addedByRole = '',
    this.allocations = const [],
  });

  // Ye getter dynamically remaining qty calculate karta hai
  double get remainingQty {
    double allocated = allocations.fold(
      0.0,
      (sum, item) => sum + ((item['qty'] as num?)?.toDouble() ?? 0.0),
    );
    return totalQty - allocated;
  }

  // SharedPreferences se load karne ke liye (SAFE VERSION)
  factory ChicksPurchase.fromMap(Map<String, dynamic> map) {
    // Ye helper function numbers aur strings dono ko safely double mein convert karega
    double parseDouble(dynamic val) {
      if (val == null) return 0.0;
      if (val is num) return val.toDouble();
      if (val is String) return double.tryParse(val) ?? 0.0;
      return 0.0;
    }

    // Ye helper function allocations ko safely parse karega
    List<Map<String, dynamic>> parseAllocations(dynamic allocData) {
      if (allocData is List) {
        return allocData.map((e) {
          if (e is Map) return Map<String, dynamic>.from(e);
          return <String, dynamic>{};
        }).toList();
      }
      return [];
    }

    return ChicksPurchase(
      company: map['company']?.toString() ?? '',
      breed: map['breed']?.toString() ?? '',
      totalQty: parseDouble(map['quantity']),
      rate: parseDouble(map['rate']),
      effectiveRate: parseDouble(map['effectiveRate']),
      totalAmount: parseDouble(map['totalAmount']),
      date: map['date']?.toString() ?? '',
      addedByName: map['addedByName']?.toString() ?? '',
      addedByRole: map['addedByRole']?.toString() ?? '',
      allocations: parseAllocations(map['allocations']),
    );
  }

  // SharedPreferences mein save karne ke liye
  Map<String, dynamic> toMap() {
    return {
      'company': company,
      'breed': breed,
      'quantity': totalQty,
      'rate': rate,
      'effectiveRate': effectiveRate,
      'totalAmount': totalAmount,
      'date': date,
      'addedByName': addedByName,
      'addedByRole': addedByRole,
      'allocations': allocations,
    };
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🛒 PURCHASE EXPENSE SCREEN — FULL CODE WITH MULTIPLE ALLOCATIONS
// ═══════════════════════════════════════════════════════════════════════════
class PurchaseExpenseScreen extends StatefulWidget {
  final Future<void> Function() onChicksTap;
  final Future<void> Function() onFeedTap;
  final Future<void> Function() onMedicineTap;
  final Future<void> Function() onLabourTap;
  final Future<void> Function() onOtherTap;

  const PurchaseExpenseScreen({
    super.key,
    required this.onChicksTap,
    required this.onFeedTap,
    required this.onMedicineTap,
    required this.onLabourTap,
    required this.onOtherTap,
  });

  static const Color primaryGreen = Color(0xFF1B5E20);

  @override
  State<PurchaseExpenseScreen> createState() => _PurchaseExpenseScreenState();
}

class _PurchaseExpenseScreenState extends State<PurchaseExpenseScreen> {
  StreamSubscription<void>? _dataChangeSub;
  Timer? _permissionPollTimer;

  @override
  void initState() {
    super.initState();

    // ✅ Real-time CompanyStore stream listener — permission/data change hote
    // hi is screen ko turant refresh karega
    _dataChangeSub = CompanyStore.instance.onDataChanged.listen((_) {
      if (!mounted) return;
      setState(() {});
    });

    // ✅ 5-second fast verification timer taaki permission live update ho
    // (stream miss ho jaaye toh bhi backup ke roop mein kaam karega)
    _permissionPollTimer = Timer.periodic(const Duration(seconds: 5), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _dataChangeSub?.cancel();
    _permissionPollTimer?.cancel(); // ✅ Clean up timer
    super.dispose();
  }

  // =============================================================================
  // 🔀 MULTIPLE CHICKS ALLOCATION FORM — ADD MODE (New Allocations)
  // =============================================================================
  void _showAllocationDialog(
    BuildContext context,
    Map<String, dynamic> purchaseEntry,
    VoidCallback onAllocationSaved, {
    bool isInformationMode = false, // true = Existing allocation info/edit karo
    int entryIndex = -1, // Konsi allocation edit karni hai
  }) async {
    // 1. Purchase details nikalna
    String company = purchaseEntry['company']?.toString() ?? 'Hatchery';
    double totalQty = (purchaseEntry['quantity'] as num?)?.toDouble() ?? 0.0;
    double purchaseRate =
        (purchaseEntry['effectiveRate'] as num?)?.toDouble() ??
        (purchaseEntry['rate'] as num?)?.toDouble() ??
        0.0;

    // Pehle se saved allocations load karo (agar koi hain toh)
    List<Map<String, dynamic>> savedAllocations =
        List<Map<String, dynamic>>.from(
          (purchaseEntry['allocations'] as List<dynamic>?)?.map(
                (e) => Map<String, dynamic>.from(e as Map),
              ) ??
              [],
        );

    // ─────────────────────────────────────────────────────────────
    // INFORMATION / EDIT MODE — Existing ek allocation ko dekhna/edit karna
    // ─────────────────────────────────────────────────────────────
    if (isInformationMode &&
        entryIndex >= 0 &&
        entryIndex < savedAllocations.length) {
      final Map<String, dynamic> thisAlloc = savedAllocations[entryIndex];

      // Smart availableQty: edit ke waqt is entry ki qty wapas add kar do
      double alreadyAllocatedTotal = savedAllocations.fold(
        0.0,
        (sum, item) => sum + ((item['qty'] as num?)?.toDouble() ?? 0.0),
      );
      double thisEntryQty = (thisAlloc['qty'] as num?)?.toDouble() ?? 0.0;
      double availableQtyForEdit =
          (totalQty - alreadyAllocatedTotal) + thisEntryQty;

      final nameCtrl = TextEditingController(
        text: thisAlloc['name']?.toString() ?? '',
      );
      final mobileCtrl = TextEditingController(
        text: thisAlloc['mobile']?.toString() ?? '',
      );
      final qtyCtrl = TextEditingController(
        text: thisEntryQty.toStringAsFixed(0),
      );
      final rateCtrl = TextEditingController(
        text: ((thisAlloc['rate'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(
          2,
        ),
      );
      final paidCtrl = TextEditingController(
        text: ((thisAlloc['paid'] as num?)?.toDouble() ?? 0.0).toStringAsFixed(
          2,
        ),
      );

      bool isEditMode = false; // Pehle sirf info dikhegi

      // ✅ NEW: Allocation date edit — purani date ya (na ho to) aaj
      final DateTime? originalAllocDate = parseFlexibleDate(
        thisAlloc['allocatedOn']?.toString(),
      );
      DateTime editAllocDate = originalAllocDate ?? DateTime.now();
      bool allocDateTouched = false;
      final DateTime? purchaseDateParsed = parseFlexibleDate(
        purchaseEntry['date']?.toString(),
      );

      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => Dialog.fullscreen(
          child: StatefulBuilder(
            builder: (context, setModalState) {
              double newQty = double.tryParse(qtyCtrl.text) ?? 0.0;
              double newRate = double.tryParse(rateCtrl.text) ?? 0.0;
              double newPaid = double.tryParse(paidCtrl.text) ?? 0.0;
              double salesVal = newQty * newRate;
              double costVal = newQty * purchaseRate;
              double profit = salesVal - costVal;
              double due = (salesVal - newPaid).clamp(0.0, double.infinity);
              bool isOverQty = newQty > availableQtyForEdit;
              String allocType = thisAlloc['type']?.toString() ?? 'Company';

              return Scaffold(
                backgroundColor: const Color(0xFFF9FBF9),
                appBar: AppBar(
                  backgroundColor: Colors.orange.shade900,
                  elevation: 0,
                  leading: IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                  title: Row(
                    children: [
                      const Icon(
                        Icons.info_outline_rounded,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isEditMode ? 'Edit Allocation' : 'Allocation Details',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    // Edit mode nahi hai toh edit button dikhao
                    if (!isEditMode)
                      PermissionGate(
                        moduleId: 'chicksAllocation',
                        action: 'edit',
                        child: IconButton(
                          icon: const Icon(
                            Icons.edit_rounded,
                            color: Colors.white,
                          ),
                          tooltip: 'Edit this allocation',
                          onPressed: () =>
                              setModalState(() => isEditMode = true),
                        ),
                      ),
                  ],
                ),

                body: Column(
                  children: [
                    // ── TOP: Available Stock Box ──
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: isOverQty
                            ? Colors.red.shade900
                            : Colors.orange.shade800,
                        boxShadow: const [
                          BoxShadow(
                            color: Colors.black12,
                            blurRadius: 5,
                            offset: Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          const Text('📦', style: TextStyle(fontSize: 30)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Lot: $company',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Total: ${totalQty.toStringAsFixed(0)} | Allocation #${entryIndex + 1}',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                                Text(
                                  isEditMode
                                      ? 'Edit ke liye Max Qty: ${availableQtyForEdit.toStringAsFixed(0)}'
                                      : 'Yahan ki Qty: ${thisEntryQty.toStringAsFixed(0)}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 15,
                                  ),
                                ),
                                Text(
                                  'Purchase Rate: ₹${purchaseRate.toStringAsFixed(2)}',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    // ── FIELDS ──
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Type Badge
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: allocType == 'Company'
                                    ? Colors.blue.shade50
                                    : Colors.green.shade50,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: allocType == 'Company'
                                      ? Colors.blue.shade200
                                      : Colors.green.shade200,
                                ),
                              ),
                              child: Text(
                                allocType == 'Company'
                                    ? '🧑 Apna Farmer (Company)'
                                    : '🛒 Private Buyer',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                  color: allocType == 'Company'
                                      ? Colors.blue.shade800
                                      : Colors.green.shade800,
                                ),
                              ),
                            ),
                            const SizedBox(height: 20),

                            // ✅ NEW: Batch ID badge — sirf Company allocation
                            // jo kisi batch se linked hai
                            if (allocType == 'Company' &&
                                (thisAlloc['batchId']?.toString().isNotEmpty ??
                                    false)) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.purple.shade50,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: Colors.purple.shade200,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.badge_rounded,
                                      size: 16,
                                      color: Colors.purple.shade700,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Batch ID: ${thisAlloc['batchId']}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                        color: Colors.purple.shade800,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 14),
                            ],

                            // ✅ NEW: Allocation Date (edit mode mein badal sakte hain)
                            buildDatePickerField(
                              context: context,
                              selectedDate: editAllocDate,
                              label: 'Allocation Date',
                              enabled: isEditMode,
                              onChanged: (d) => setModalState(() {
                                editAllocDate = d;
                                allocDateTouched = true;
                              }),
                            ),
                            if (isEditMode &&
                                purchaseDateParsed != null &&
                                isBeforePurchaseDate(
                                  editAllocDate,
                                  purchaseDateParsed,
                                ))
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(
                                  '⛔ Ye date purchase date (${formatDMY(purchaseDateParsed)}) se pehle ki hai!',
                                  style: TextStyle(
                                    color: Colors.red.shade800,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 14),

                            // Name Field
                            TextField(
                              controller: nameCtrl,
                              enabled: isEditMode,
                              decoration: InputDecoration(
                                labelText: allocType == 'Company'
                                    ? 'Farmer Ka Naam'
                                    : 'Buyer Ka Naam',
                                prefixIcon: const Icon(Icons.person_rounded),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),

                            // Mobile (only Private)
                            if (allocType == 'Private') ...[
                              TextField(
                                controller: mobileCtrl,
                                enabled: isEditMode,
                                keyboardType: TextInputType.phone,
                                maxLength: 10,
                                decoration: InputDecoration(
                                  labelText: 'Mobile Number',
                                  prefixText: '+91 ',
                                  prefixIcon: const Icon(
                                    Icons.phone_android_rounded,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  counterText: '',
                                ),
                              ),
                              const SizedBox(height: 14),
                            ],

                            // Qty & Rate Row
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: qtyCtrl,
                                    enabled: isEditMode,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    onChanged: (_) => setModalState(() {}),
                                    decoration: InputDecoration(
                                      labelText: 'Quantity',
                                      errorText: isEditMode && isOverQty
                                          ? 'Max ${availableQtyForEdit.toStringAsFixed(0)}'
                                          : null,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    controller: rateCtrl,
                                    enabled: isEditMode,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    onChanged: (_) => setModalState(() {}),
                                    decoration: InputDecoration(
                                      labelText: allocType == 'Company'
                                          ? 'Billing Rate (₹)'
                                          : 'Sale Rate (₹)',
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            // Payment (only Private)
                            if (allocType == 'Private') ...[
                              const SizedBox(height: 14),
                              const Divider(),
                              const SizedBox(height: 8),
                              TextField(
                                controller: paidCtrl,
                                enabled: isEditMode,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                onChanged: (_) => setModalState(() {}),
                                decoration: InputDecoration(
                                  labelText: 'Kitna Cash / Advance Mila? (₹)',
                                  prefixIcon: const Icon(
                                    Icons.payments_rounded,
                                    color: Colors.green,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            ],

                            const SizedBox(height: 20),

                            // Due Box (only Private)
                            if (allocType == 'Private' && salesVal > 0)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: due > 0
                                      ? Colors.red.shade50
                                      : Colors.green.shade50,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: due > 0
                                        ? Colors.red.shade200
                                        : Colors.green.shade200,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      due > 0
                                          ? Icons.cancel
                                          : Icons.check_circle,
                                      color: due > 0
                                          ? Colors.red
                                          : Colors.green,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        due > 0
                                            ? 'Udhaar Bacha: ₹${due.toStringAsFixed(2)}'
                                            : 'Pura Payment Clear Hai!',
                                        style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          color: due > 0
                                              ? Colors.red.shade800
                                              : Colors.green.shade800,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                            const SizedBox(height: 20),

                            // Profit/Loss Box
                            if (salesVal > 0)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: profit >= 0
                                      ? Colors.blue.shade50
                                      : Colors.orange.shade50,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: profit >= 0
                                        ? Colors.blue.shade200
                                        : Colors.orange.shade200,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          'Purchase Cost (₹$purchaseRate × ${newQty.toStringAsFixed(0)})',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Colors.black54,
                                          ),
                                        ),
                                        Text(
                                          '₹${costVal.toStringAsFixed(2)}',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          'Billing/Sale Value (₹$newRate × ${newQty.toStringAsFixed(0)})',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Colors.black54,
                                          ),
                                        ),
                                        Text(
                                          '₹${salesVal.toStringAsFixed(2)}',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const Padding(
                                      padding: EdgeInsets.symmetric(
                                        vertical: 6.0,
                                      ),
                                      child: Divider(
                                        height: 1,
                                        color: Colors.black12,
                                      ),
                                    ),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Text(
                                          profit >= 0
                                              ? '📈 Margin / Profit'
                                              : '📉 Loss',
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                            color: profit >= 0
                                                ? Colors.blue.shade800
                                                : Colors.orange.shade800,
                                          ),
                                        ),
                                        Text(
                                          '₹${profit.abs().toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold,
                                            color: profit >= 0
                                                ? Colors.blue.shade800
                                                : Colors.orange.shade800,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),

                    // ── SAVE BUTTON (Only in Edit Mode) ──
                    if (isEditMode)
                      Container(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                        color: Colors.white,
                        child: SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: () async {
                              double newQtyVal =
                                  double.tryParse(qtyCtrl.text) ?? 0.0;
                              double newRateVal =
                                  double.tryParse(rateCtrl.text) ?? 0.0;

                              // Validation
                              if (newQtyVal <= 0 || newRateVal <= 0) {
                                Get.snackbar(
                                  'Galti ⚠️',
                                  'Quantity aur Rate sahi bharo.',
                                  backgroundColor: Colors.red,
                                  colorText: Colors.white,
                                );
                                return;
                              }
                              if (newQtyVal > availableQtyForEdit) {
                                Get.snackbar(
                                  'Galti ⚠️',
                                  'Limit se zyada stock nahi de sakte! Max: ${availableQtyForEdit.toStringAsFixed(0)}',
                                  backgroundColor: Colors.red,
                                  colorText: Colors.white,
                                );
                                return;
                              }
                              if (allocType == 'Private' &&
                                  mobileCtrl.text.trim().length != 10) {
                                Get.snackbar(
                                  'Galti ⚠️',
                                  '10-digit Mobile Number zaruri hai.',
                                  backgroundColor: Colors.red,
                                  colorText: Colors.white,
                                );
                                return;
                              }

                              // ✅ NEW: Date purchase se pehle ki ho to STRONG warning
                              if (allocDateTouched &&
                                  purchaseDateParsed != null &&
                                  isBeforePurchaseDate(
                                    editAllocDate,
                                    purchaseDateParsed,
                                  )) {
                                final bool goAhead =
                                    await confirmEarlyAllocation(
                                      context: context,
                                      purchaseDate: purchaseDateParsed,
                                      allocDate: editAllocDate,
                                      lotName: company,
                                      itemLabel: 'Chicks',
                                    );
                                if (!goAhead) return;
                              }
                              final String newAllocatedOnIso = allocDateTouched
                                  ? mergePickedDate(
                                      editAllocDate,
                                      originalAllocDate,
                                    ).toIso8601String()
                                  : (thisAlloc['allocatedOn']?.toString() ??
                                        '');

                              // Update logic
                              savedAllocations[entryIndex] = {
                                ...savedAllocations[entryIndex],
                                'name': nameCtrl.text.trim(),
                                'mobile': mobileCtrl.text.trim(),
                                'qty': newQtyVal,
                                'rate': newRateVal,
                                'paid': double.tryParse(paidCtrl.text) ?? 0.0,
                                if (allocDateTouched)
                                  'allocatedOn': newAllocatedOnIso,
                                'editedOn': DateTime.now().toIso8601String(),
                              };

                              // CompanyStore mein save karo (company-prefixed key)
                              final String? jsonStr = await CompanyStore
                                  .instance
                                  .getString('chicksPurchaseHistory');
                              List<dynamic> allEntries = [];
                              if (jsonStr != null) {
                                try {
                                  allEntries = json.decode(jsonStr);
                                } catch (_) {}
                              }

                              for (int i = 0; i < allEntries.length; i++) {
                                if (allEntries[i]['date'] ==
                                    purchaseEntry['date']) {
                                  allEntries[i]['allocations'] =
                                      savedAllocations;
                                  break;
                                }
                              }

                              await CompanyStore.instance.setString(
                                'chicksPurchaseHistory',
                                json.encode(allEntries),
                              );

                              // ✅ NEW: Date badli aur ye allocation farmer ke
                              // batch se linked hai → batch ki startDate bhi
                              // usi date par sync karo.
                              if (allocDateTouched &&
                                  allocType == 'Company' &&
                                  (thisAlloc['batchId']
                                          ?.toString()
                                          .isNotEmpty ??
                                      false)) {
                                try {
                                  final linkedBatchId = thisAlloc['batchId']
                                      .toString();
                                  final farmersList = await CompanyStore
                                      .instance
                                      .getJsonList('companyFarmers');
                                  bool farmersChanged = false;
                                  for (final f in farmersList) {
                                    final bl = f['batches'];
                                    if (bl is! List) continue;
                                    for (final b in bl) {
                                      if (b is Map &&
                                          b['batchId']?.toString() ==
                                              linkedBatchId) {
                                        b['startDate'] = formatDateForBatch(
                                          newAllocatedOnIso,
                                        );
                                        farmersChanged = true;
                                      }
                                    }
                                  }
                                  if (farmersChanged) {
                                    await CompanyStore.instance.saveJsonList(
                                      'companyFarmers',
                                      farmersList,
                                    );
                                  }
                                } catch (e) {
                                  debugPrint('Batch startDate sync fail: $e');
                                }
                              }

                              Navigator.pop(context);
                              Get.snackbar(
                                'Saved ✅',
                                'Allocation #${entryIndex + 1} update ho gaya!',
                                backgroundColor: Colors.green,
                                colorText: Colors.white,
                              );
                              onAllocationSaved();
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green.shade700,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: const Text(
                              'Save Changes',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      return; // Information/Edit mode complete — ADD mode nahi chalana
    }

    // ─────────────────────────────────────────────────────────────
    // ADD MODE — New allocations add karna (existing logic unchanged)
    // ─────────────────────────────────────────────────────────────

    // ✅ NEW: Allocation Date — default aaj
    DateTime selectedAllocDate = DateTime.now();
    final DateTime? purchaseDateForAdd = parseFlexibleDate(
      purchaseEntry['date']?.toString(),
    );

    // Already allocated qty
    double alreadyAllocated = savedAllocations.fold(
      0.0,
      (sum, item) => sum + ((item['qty'] as num?)?.toDouble() ?? 0.0),
    );
    double availableQty = totalQty - alreadyAllocated;

    // 2. Company Farmers load karo
    List<dynamic> rawFarmers = await CompanyStore.instance.getJsonList(
      'companyFarmers',
    );
    // Null-safe map — koi bhi field missing ho toh crash nahi hoga
    List<String> farmerOptions = rawFarmers.map((f) {
      String name = f['name']?.toString() ?? 'Unknown';
      String mobile =
          f['phone']?.toString() ??
          'No Mobile'; // farmer_profile mein phone save hota hai
      String location =
          f['district']?.toString() ??
          'No Location'; // farmer_profile mein district save hota hai
      return "$name - $mobile - $location";
    }).toList();
    // ✅ NEW: display-string → farmerId map, taaki batch auto-link/create ke
    // liye asli farmer record dhoondh sakein (sirf naam se match risky hai).
    final Map<String, String> farmerDisplayToId = {};
    for (int fi = 0; fi < rawFarmers.length; fi++) {
      farmerDisplayToId[farmerOptions[fi]] =
          rawFarmers[fi]['id']?.toString() ?? '';
    }

    // 3. Settlement billing rate
    double settlementBillingRate = 40.00;

    // 4. Naye allocation blocks ki list (is session ke liye)
    List<Map<String, dynamic>> allocations = [];

    Map<String, dynamic> createAllocationBlock(String type) {
      return {
        'id':
            DateTime.now().millisecondsSinceEpoch.toString() +
            Random().nextInt(1000).toString(),
        'type': type, // Currently active type
        // ── Company data (hamesha preserve hota hai) ──
        'farmerInfo': null,
        'farmerId': null,
        'farmerSearchCtrl': TextEditingController(),
        'companyQtyCtrl': TextEditingController(),
        'companyRateCtrl': TextEditingController(
          text: settlementBillingRate.toStringAsFixed(2),
        ),
        'dropdownVisible': false,

        // ── Private data (hamesha preserve hota hai) ──
        'buyerNameCtrl': TextEditingController(),
        'buyerMobileCtrl': TextEditingController(),
        'privateQtyCtrl': TextEditingController(),
        'privateRateCtrl': TextEditingController(),
        'paidCtrl': TextEditingController(),

        // ── Flags: kya dono fill hain? ──
        'companyFilled': false,
        'privateFilled': false,
      };
    }

    allocations.add(createAllocationBlock('Company'));

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => Dialog.fullscreen(
        child: StatefulBuilder(
          builder: (context, setModalState) {
            double totalAllocated = 0.0;
            for (var a in allocations) {
              totalAllocated +=
                  (double.tryParse(
                        (a['companyQtyCtrl'] as TextEditingController).text,
                      ) ??
                      0.0) +
                  (double.tryParse(
                        (a['privateQtyCtrl'] as TextEditingController).text,
                      ) ??
                      0.0);
            }
            double remainingStock = availableQty - totalAllocated;
            bool isOverAllocating = remainingStock < 0;

            return Scaffold(
              backgroundColor: const Color(0xFFF9FBF9),
              appBar: AppBar(
                backgroundColor: Colors.orange.shade900,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(context),
                ),
                title: const Row(
                  children: [
                    Icon(Icons.call_split_rounded, color: Colors.white),
                    SizedBox(width: 8),
                    Text(
                      'Multi-Allocate Chicks',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              body: Column(
                children: [
                  // ── TOP: STOCK INFO BOX ──
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isOverAllocating
                          ? Colors.red.shade900
                          : Colors.orange.shade800,
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black12,
                          blurRadius: 5,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        const Text('📦', style: TextStyle(fontSize: 30)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Lot: $company',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Pehle Allocated: ${alreadyAllocated.toStringAsFixed(0)} / ${totalQty.toStringAsFixed(0)}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                              Text(
                                'Bacha Hua Stock: ${remainingStock.toStringAsFixed(0)} / ${availableQty.toStringAsFixed(0)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 15,
                                ),
                              ),
                              Text(
                                'Company Purchase Rate: ₹${purchaseRate.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // ✅ NEW: Allocation Date field
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        buildDatePickerField(
                          context: context,
                          selectedDate: selectedAllocDate,
                          label: 'Allocation Date',
                          onChanged: (d) =>
                              setModalState(() => selectedAllocDate = d),
                        ),
                        if (purchaseDateForAdd != null &&
                            isBeforePurchaseDate(
                              selectedAllocDate,
                              purchaseDateForAdd,
                            ))
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              '⛔ Ye date purchase date (${formatDMY(purchaseDateForAdd)}) se pehle ki hai!',
                              style: TextStyle(
                                color: Colors.red.shade800,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                  // ── MIDDLE: DYNAMIC ALLOCATION BLOCKS ──
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: allocations.length,
                      itemBuilder: (context, index) {
                        var alloc = allocations[index];
                        String type = alloc['type'];

                        double companyQty =
                            double.tryParse(
                              (alloc['companyQtyCtrl'] as TextEditingController)
                                  .text,
                            ) ??
                            0.0;
                        double privateQty =
                            double.tryParse(
                              (alloc['privateQtyCtrl'] as TextEditingController)
                                  .text,
                            ) ??
                            0.0;
                        double qty = type == 'Company'
                            ? companyQty
                            : privateQty;
                        double rate = type == 'Company'
                            ? (double.tryParse(
                                    (alloc['companyRateCtrl']
                                            as TextEditingController)
                                        .text,
                                  ) ??
                                  0.0)
                            : (double.tryParse(
                                    (alloc['privateRateCtrl']
                                            as TextEditingController)
                                        .text,
                                  ) ??
                                  0.0);
                        double paid =
                            double.tryParse(alloc['paidCtrl'].text) ?? 0.0;

                        double salesVal = qty * rate;
                        double costVal = qty * purchaseRate;
                        double profit = salesVal - costVal;
                        double due = salesVal - paid;
                        if (due < 0) due = 0.0;

                        return Container(
                          margin: const EdgeInsets.only(bottom: 24),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: Colors.orange.shade200,
                              width: 1.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.04),
                                blurRadius: 8,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // ─ Header ─
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.orange.shade50,
                                  borderRadius: const BorderRadius.only(
                                    topLeft: Radius.circular(14),
                                    topRight: Radius.circular(14),
                                  ),
                                ),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Allocation #${index + 1}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: Colors.orange.shade900,
                                      ),
                                    ),
                                    if (allocations.length > 1)
                                      InkWell(
                                        onTap: () {
                                          setModalState(
                                            () => allocations.removeAt(index),
                                          );
                                        },
                                        child: const Icon(
                                          Icons.cancel_rounded,
                                          color: Colors.red,
                                        ),
                                      ),
                                  ],
                                ),
                              ),

                              Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // ─ Type Selector ─
                                    Row(
                                      children: [
                                        Expanded(
                                          child: ChoiceChip(
                                            label: const Center(
                                              child: Text('🧑 Apna Farmer'),
                                            ),
                                            selected: type == 'Company',
                                            selectedColor:
                                                Colors.orange.shade800,
                                            labelStyle: TextStyle(
                                              color: type == 'Company'
                                                  ? Colors.white
                                                  : Colors.black87,
                                              fontWeight: FontWeight.bold,
                                            ),
                                            onSelected: (_) {
                                              setModalState(() {
                                                alloc['type'] = 'Company';
                                              });
                                            },
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: ChoiceChip(
                                            label: const Center(
                                              child: Text('🛒 Private Buyer'),
                                            ),
                                            selected: type == 'Private',
                                            selectedColor:
                                                Colors.orange.shade800,
                                            labelStyle: TextStyle(
                                              color: type == 'Private'
                                                  ? Colors.white
                                                  : Colors.black87,
                                              fontWeight: FontWeight.bold,
                                            ),
                                            onSelected: (_) {
                                              setModalState(() {
                                                alloc['type'] = 'Private';
                                              });
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 20),

                                    // ─ Identity Fields ─
                                    if (type == 'Company') ...[
                                      // Stable farmer search — rebuild pe reset nahi hoga
                                      TextField(
                                        key: ValueKey(
                                          '${alloc["id"]}_farmerSearch',
                                        ),
                                        controller: alloc['farmerSearchCtrl'],
                                        decoration: InputDecoration(
                                          labelText:
                                              'Search Farmer (Naam, Mobile ya Jagah) *',
                                          prefixIcon: const Icon(
                                            Icons.search_rounded,
                                          ),
                                          suffixIcon:
                                              alloc['farmerInfo'] != null
                                              ? const Icon(
                                                  Icons.check_circle_rounded,
                                                  color: Colors.green,
                                                )
                                              : null,
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                          ),
                                          helperText:
                                              alloc['farmerInfo'] != null
                                              ? '✅ Selected: ${alloc["farmerInfo"]}'
                                              : 'Type karein aur neeche se select karein',
                                          helperMaxLines: 2,
                                        ),
                                        onChanged: (_) => setModalState(() {
                                          alloc['dropdownVisible'] = true;
                                          alloc['farmerInfo'] =
                                              null; // typing kiya toh selection reset
                                          alloc['farmerId'] = null;
                                        }),
                                      ),
                                      // Filtered dropdown — sirf tab dikhe jab dropdownVisible=true
                                      if (alloc['dropdownVisible'] == true &&
                                          (alloc['farmerSearchCtrl']
                                                  as TextEditingController)
                                              .text
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Container(
                                          constraints: const BoxConstraints(
                                            maxHeight: 160,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.white,
                                            border: Border.all(
                                              color: Colors.orange.shade200,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: Colors.black.withOpacity(
                                                  0.08,
                                                ),
                                                blurRadius: 6,
                                                offset: const Offset(0, 3),
                                              ),
                                            ],
                                          ),
                                          child: Builder(
                                            builder: (ctx) {
                                              final query =
                                                  (alloc['farmerSearchCtrl']
                                                          as TextEditingController)
                                                      .text
                                                      .toLowerCase();
                                              final filtered = farmerOptions
                                                  .where(
                                                    (f) => f
                                                        .toLowerCase()
                                                        .contains(query),
                                                  )
                                                  .toList();
                                              if (filtered.isEmpty) {
                                                return const Padding(
                                                  padding: EdgeInsets.all(12),
                                                  child: Text(
                                                    'Koi farmer nahi mila',
                                                    style: TextStyle(
                                                      color: Colors.grey,
                                                    ),
                                                  ),
                                                );
                                              }
                                              return ListView.builder(
                                                shrinkWrap: true,
                                                itemCount: filtered.length,
                                                itemBuilder: (ctx2, fi) {
                                                  final option = filtered[fi];
                                                  return InkWell(
                                                    onTap: () {
                                                      setModalState(() {
                                                        alloc['farmerInfo'] =
                                                            option;
                                                        alloc['farmerId'] =
                                                            farmerDisplayToId[option];
                                                        (alloc['farmerSearchCtrl']
                                                                    as TextEditingController)
                                                                .text =
                                                            option;
                                                        alloc['dropdownVisible'] =
                                                            false; // ← select ke baad hide karo
                                                      });
                                                    },
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 14,
                                                            vertical: 10,
                                                          ),
                                                      child: Text(
                                                        option,
                                                        style: const TextStyle(
                                                          fontSize: 13,
                                                        ),
                                                      ),
                                                    ),
                                                  );
                                                },
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                    ] else ...[
                                      TextField(
                                        key: ValueKey(
                                          '${alloc["id"]}_buyerName',
                                        ),
                                        controller: alloc['buyerNameCtrl'],
                                        decoration: InputDecoration(
                                          labelText: 'Private Buyer Ka Naam *',
                                          prefixIcon: const Icon(
                                            Icons.storefront_rounded,
                                          ),
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      TextField(
                                        key: ValueKey(
                                          '${alloc["id"]}_buyerMobile',
                                        ),
                                        controller: alloc['buyerMobileCtrl'],
                                        keyboardType: TextInputType.phone,
                                        maxLength: 10,
                                        decoration: InputDecoration(
                                          labelText: 'Buyer Ka Mobile Number *',
                                          prefixText: '+91 ',
                                          prefixIcon: const Icon(
                                            Icons.phone_android_rounded,
                                          ),
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                          ),
                                          counterText: "",
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 16),

                                    // ─ Quantity & Rate ─
                                    Row(
                                      children: [
                                        Expanded(
                                          child: TextField(
                                            key: ValueKey(
                                              '${alloc["id"]}_${type}_qty',
                                            ),
                                            controller: type == 'Company'
                                                ? alloc['companyQtyCtrl']
                                                      as TextEditingController
                                                : alloc['privateQtyCtrl']
                                                      as TextEditingController,
                                            keyboardType:
                                                const TextInputType.numberWithOptions(
                                                  decimal: true,
                                                ),
                                            onChanged: (_) =>
                                                setModalState(() {}),
                                            decoration: InputDecoration(
                                              labelText: 'Quantity *',
                                              border: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: TextField(
                                            key: ValueKey(
                                              '${alloc["id"]}_${type}_rate',
                                            ),
                                            controller: type == 'Company'
                                                ? alloc['companyRateCtrl']
                                                      as TextEditingController
                                                : alloc['privateRateCtrl']
                                                      as TextEditingController,
                                            keyboardType:
                                                const TextInputType.numberWithOptions(
                                                  decimal: true,
                                                ),
                                            onChanged: (_) =>
                                                setModalState(() {}),
                                            decoration: InputDecoration(
                                              labelText: type == 'Company'
                                                  ? 'Billing Rate (₹)'
                                                  : 'Sale Rate (₹)',
                                              border: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),

                                    // ─ Payment (Only Private) ─
                                    if (type == 'Private') ...[
                                      const SizedBox(height: 16),
                                      const Divider(),
                                      const SizedBox(height: 8),
                                      TextField(
                                        key: ValueKey('${alloc["id"]}_paid'),
                                        controller: alloc['paidCtrl'],
                                        keyboardType:
                                            const TextInputType.numberWithOptions(
                                              decimal: true,
                                            ),
                                        onChanged: (_) => setModalState(() {}),
                                        decoration: InputDecoration(
                                          labelText:
                                              'Kitna Cash / Advance Mila? (₹)',
                                          prefixIcon: const Icon(
                                            Icons.payments_rounded,
                                            color: Colors.green,
                                          ),
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 12),

                                      if (salesVal > 0)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 10,
                                          ),
                                          decoration: BoxDecoration(
                                            color: due > 0
                                                ? Colors.red.shade50
                                                : Colors.green.shade50,
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            border: Border.all(
                                              color: due > 0
                                                  ? Colors.red.shade200
                                                  : Colors.green.shade200,
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                due > 0
                                                    ? Icons.cancel
                                                    : Icons.check_circle,
                                                color: due > 0
                                                    ? Colors.red
                                                    : Colors.green,
                                                size: 18,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  due > 0
                                                      ? 'Udhaar Bacha: ₹${due.toStringAsFixed(2)}'
                                                      : 'Pura Payment Clear Hai!',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    color: due > 0
                                                        ? Colors.red.shade800
                                                        : Colors.green.shade800,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                    ],

                                    const SizedBox(height: 20),

                                    // ─ Profit / Loss ─
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: profit >= 0
                                            ? Colors.blue.shade50
                                            : Colors.orange.shade50,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: profit >= 0
                                              ? Colors.blue.shade200
                                              : Colors.orange.shade200,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                'Purchase Cost (₹$purchaseRate × ${qty.toStringAsFixed(0)})',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.black54,
                                                ),
                                              ),
                                              Text(
                                                '₹${costVal.toStringAsFixed(2)}',
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 4),
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                'Billing/Sale Value (₹$rate × ${qty.toStringAsFixed(0)})',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.black54,
                                                ),
                                              ),
                                              Text(
                                                '₹${salesVal.toStringAsFixed(2)}',
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const Padding(
                                            padding: EdgeInsets.symmetric(
                                              vertical: 6.0,
                                            ),
                                            child: Divider(
                                              height: 1,
                                              color: Colors.black12,
                                            ),
                                          ),
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                profit >= 0
                                                    ? '📈 Margin / Profit'
                                                    : '📉 Loss',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.bold,
                                                  color: profit >= 0
                                                      ? Colors.blue.shade800
                                                      : Colors.orange.shade800,
                                                ),
                                              ),
                                              Text(
                                                '₹${profit.abs().toStringAsFixed(2)}',
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.bold,
                                                  color: profit >= 0
                                                      ? Colors.blue.shade800
                                                      : Colors.orange.shade800,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                  // ── BOTTOM BUTTONS ──
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                    color: Colors.white,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: isOverAllocating
                                ? null
                                : () {
                                    setModalState(() {
                                      allocations.add(
                                        createAllocationBlock('Company'),
                                      );
                                    });
                                  },
                            icon: const Icon(Icons.add_circle_outline_rounded),
                            label: const Text(
                              'Ek Aur Farmer/Buyer Jodein',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.orange.shade900,
                              side: BorderSide(
                                color: Colors.orange.shade400,
                                width: 2,
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            onPressed: () async {
                              if (isOverAllocating) {
                                Get.snackbar(
                                  'Galti ⚠️',
                                  'Aapne available stock se zyada allocate kar diya hai.',
                                  backgroundColor: Colors.red,
                                  colorText: Colors.white,
                                );
                                return;
                              }

                              // Validation — har block mein jo bhi filled hai check karo
                              for (int i = 0; i < allocations.length; i++) {
                                var a = allocations[i];
                                double compQty =
                                    double.tryParse(
                                      (a['companyQtyCtrl']
                                              as TextEditingController)
                                          .text,
                                    ) ??
                                    0.0;
                                double privQty =
                                    double.tryParse(
                                      (a['privateQtyCtrl']
                                              as TextEditingController)
                                          .text,
                                    ) ??
                                    0.0;

                                // Koi bhi fill nahi hua
                                if (compQty <= 0 && privQty <= 0) {
                                  Get.snackbar(
                                    'Error',
                                    'Block #${i + 1} mein koi quantity nahi bhari.',
                                    backgroundColor: Colors.red,
                                    colorText: Colors.white,
                                  );
                                  return;
                                }

                                // Company data validate karo agar qty bhari hai
                                if (compQty > 0) {
                                  double compRate =
                                      double.tryParse(
                                        (a['companyRateCtrl']
                                                as TextEditingController)
                                            .text,
                                      ) ??
                                      0.0;
                                  if (compRate <= 0) {
                                    Get.snackbar(
                                      'Error',
                                      'Block #${i + 1} Company: Billing Rate bhari nahi.',
                                      backgroundColor: Colors.red,
                                      colorText: Colors.white,
                                    );
                                    return;
                                  }
                                  final String farmerText =
                                      (a['farmerInfo']
                                              ?.toString()
                                              .trim()
                                              .isNotEmpty ==
                                          true)
                                      ? a['farmerInfo'].toString().trim()
                                      : (a['farmerSearchCtrl']
                                                as TextEditingController)
                                            .text
                                            .trim();
                                  if (farmerText.isEmpty) {
                                    Get.snackbar(
                                      'Error',
                                      'Block #${i + 1} Company: Farmer select karein.',
                                      backgroundColor: Colors.red,
                                      colorText: Colors.white,
                                    );
                                    return;
                                  }
                                }

                                // Private data validate karo agar qty bhari hai
                                if (privQty > 0) {
                                  if ((a['buyerNameCtrl']
                                          as TextEditingController)
                                      .text
                                      .trim()
                                      .isEmpty) {
                                    Get.snackbar(
                                      'Error',
                                      'Block #${i + 1} Private: Buyer ka naam likhein.',
                                      backgroundColor: Colors.red,
                                      colorText: Colors.white,
                                    );
                                    return;
                                  }
                                  if ((a['buyerMobileCtrl']
                                              as TextEditingController)
                                          .text
                                          .trim()
                                          .length !=
                                      10) {
                                    Get.snackbar(
                                      'Error',
                                      'Block #${i + 1} Private: 10-digit Mobile Number zaruri hai.',
                                      backgroundColor: Colors.red,
                                      colorText: Colors.white,
                                    );
                                    return;
                                  }
                                }
                              }

                              // ══════════════════════════════════════
                              // ✅ NEW: BATCH LINK/CREATE PRE-FLIGHT CHECK
                              // Company allocation ke liye farmer ka batch
                              // dhoondo/validate karo SAVE se pehle — taaki
                              // partial save na ho agar koi block fail ho.
                              // ══════════════════════════════════════
                              List<dynamic> freshFarmersForBatchCheck =
                                  await CompanyStore.instance.getJsonList(
                                    'companyFarmers',
                                  );
                              for (int i = 0; i < allocations.length; i++) {
                                var a = allocations[i];
                                double compQty =
                                    double.tryParse(
                                      (a['companyQtyCtrl']
                                              as TextEditingController)
                                          .text,
                                    ) ??
                                    0.0;
                                if (compQty <= 0) continue;

                                String? farmerId = a['farmerId']?.toString();
                                if (farmerId == null || farmerId.isEmpty) {
                                  Get.snackbar(
                                    'Farmer Select Karein ⚠️',
                                    'Block #${i + 1}: Kripya dropdown list se hi farmer select karein (batch link karne ke liye zaroori hai).',
                                    backgroundColor: Colors.red,
                                    colorText: Colors.white,
                                  );
                                  return;
                                }

                                Map<String, dynamic>? farmerMap;
                                for (var f in freshFarmersForBatchCheck) {
                                  if (f['id']?.toString() == farmerId) {
                                    farmerMap = Map<String, dynamic>.from(f);
                                    break;
                                  }
                                }
                                if (farmerMap == null) {
                                  Get.snackbar(
                                    'Error ⚠️',
                                    'Block #${i + 1}: Farmer record nahi mila.',
                                    backgroundColor: Colors.red,
                                    colorText: Colors.white,
                                  );
                                  return;
                                }

                                final runningBatch = findRunningBatch(
                                  farmerMap,
                                );
                                if (runningBatch != null) {
                                  double runningChicks =
                                      (runningBatch['chicksCount'] as num?)
                                          ?.toDouble() ??
                                      0.0;
                                  if (runningChicks != compQty) {
                                    Get.snackbar(
                                      'Batch Mismatch ⚠️',
                                      'Block #${i + 1}: ${farmerMap['name']} ka running batch (${runningBatch['batchId']}) mein $runningChicks chicks hain, lekin aap $compQty allocate kar rahe hain. Dono same hone chahiye — allocate nahi ho sakta.',
                                      backgroundColor: Colors.red,
                                      colorText: Colors.white,
                                      duration: const Duration(seconds: 5),
                                    );
                                    return;
                                  }
                                  // ✅ Match ho gaya — isi running batch se link hoga
                                  a['_batchAction'] = 'link';
                                  a['_batchId'] = runningBatch['batchId'];
                                } else {
                                  // Koi running batch nahi — naya batch banega
                                  a['_batchAction'] = 'create';
                                  a['_batchId'] = null;
                                }
                              }

                              // ✅ NEW: Allocation date, purchase date se pehle ki
                              // ho to STRONG warning — user confirm kare tabhi aage.
                              if (purchaseDateForAdd != null &&
                                  isBeforePurchaseDate(
                                    selectedAllocDate,
                                    purchaseDateForAdd,
                                  )) {
                                final bool goAhead =
                                    await confirmEarlyAllocation(
                                      context: context,
                                      purchaseDate: purchaseDateForAdd,
                                      allocDate: selectedAllocDate,
                                      lotName: company,
                                      itemLabel: 'Chicks',
                                    );
                                if (!goAhead) return;
                              }

                              // ══════════════════════════════════════
                              // STEP 2: SAVE LOGIC — CompanyStore mein update (company-prefixed)
                              // ══════════════════════════════════════
                              // Current user ka naam aur role read karo
                              final String allocatedByRole =
                                  await SessionService.currentRole ?? 'Owner';
                              final String allocatedByName =
                                  await SessionService.currentName ?? '';
                              final String? jsonStr = await CompanyStore
                                  .instance
                                  .getString('chicksPurchaseHistory');
                              List<dynamic> allEntries = [];
                              if (jsonStr != null) {
                                try {
                                  allEntries = json.decode(jsonStr);
                                } catch (_) {}
                              }

                              // ✅ NEW: Company farmers list bhi load karo —
                              // isi mein batch link/create hoga.
                              List<Map<String, dynamic>> farmersForBatchWrite =
                                  await CompanyStore.instance.getJsonList(
                                    'companyFarmers',
                                  );
                              bool farmersListChanged = false;

                              // Match karo purchaseEntry ko list mein se (date se)
                              for (int i = 0; i < allEntries.length; i++) {
                                if (allEntries[i]['date'] ==
                                    purchaseEntry['date']) {
                                  List<Map<String, dynamic>> existingAllocs =
                                      List<Map<String, dynamic>>.from(
                                        (allEntries[i]['allocations']
                                                    as List<dynamic>?)
                                                ?.map(
                                                  (e) =>
                                                      Map<String, dynamic>.from(
                                                        e as Map,
                                                      ),
                                                ) ??
                                            [],
                                      );

                                  // Naye allocations add karo — ek block se 2 ban sakte hain
                                  for (var a in allocations) {
                                    double compQty =
                                        double.tryParse(
                                          (a['companyQtyCtrl']
                                                  as TextEditingController)
                                              .text,
                                        ) ??
                                        0.0;
                                    double privQty =
                                        double.tryParse(
                                          (a['privateQtyCtrl']
                                                  as TextEditingController)
                                              .text,
                                        ) ??
                                        0.0;

                                    // Company allocation save karo agar qty bhari hai
                                    if (compQty > 0) {
                                      final String farmerName =
                                          (a['farmerInfo']
                                                  ?.toString()
                                                  .trim()
                                                  .isNotEmpty ==
                                              true)
                                          ? a['farmerInfo'].toString().trim()
                                          : (a['farmerSearchCtrl']
                                                    as TextEditingController)
                                                .text
                                                .trim();

                                      // ✅ NEW: Batch link/create — pre-flight
                                      // check mein already decide ho chuka hai.
                                      String? linkedBatchId = a['_batchId'];
                                      if (a['_batchAction'] == 'create') {
                                        final String? farmerId = a['farmerId']
                                            ?.toString();
                                        for (var f in farmersForBatchWrite) {
                                          if (f['id']?.toString() == farmerId) {
                                            if (f['batches'] == null) {
                                              f['batches'] = [];
                                            }
                                            final String newBatchId =
                                                generateBatchId(
                                                  Map<String, dynamic>.from(f),
                                                );
                                            final double compRate =
                                                double.tryParse(
                                                  (a['companyRateCtrl']
                                                          as TextEditingController)
                                                      .text,
                                                ) ??
                                                0.0;
                                            // NAYA:
                                            f['batches'].add({
                                              'id': newBatchId,
                                              'batchId': newBatchId,
                                              'lotNumber':
                                                  f['batches'].length + 1,
                                              'chicksCount': compQty.toInt(),
                                              'chicksRate': compRate,
                                              'totalChicksCost':
                                                  (compQty * compRate)
                                                      .toStringAsFixed(2),
                                              'startDate': formatDateForBatch(
                                                selectedAllocDate
                                                    .toIso8601String(), // ✅ CHANGED: purchase date ki jagah allocation date
                                              ),
                                              'status': 'ACTIVE',
                                              'dailyEntries': [],
                                            });
                                            linkedBatchId = newBatchId;
                                            farmersListChanged = true;
                                            break;
                                          }
                                        }
                                      }

                                      existingAllocs.add({
                                        'name': farmerName.isNotEmpty
                                            ? farmerName
                                            : 'Unknown Farmer',
                                        'mobile': '',
                                        'qty': compQty,
                                        'rate':
                                            double.tryParse(
                                              (a['companyRateCtrl']
                                                      as TextEditingController)
                                                  .text,
                                            ) ??
                                            0.0,
                                        'paid': 0.0,
                                        'type': 'Company',
                                        'allocatedOn': selectedAllocDate
                                            .toIso8601String(),
                                        'allocatedByName': allocatedByName,
                                        'allocatedByRole': allocatedByRole,
                                        'farmerId': a['farmerId'],
                                        'batchId':
                                            linkedBatchId, // ✅ NEW: batch number allocation ke saath save
                                      });
                                    }

                                    // Private allocation save karo agar qty bhari hai
                                    if (privQty > 0) {
                                      existingAllocs.add({
                                        'name':
                                            (a['buyerNameCtrl']
                                                    as TextEditingController)
                                                .text
                                                .trim(),
                                        'mobile':
                                            (a['buyerMobileCtrl']
                                                    as TextEditingController)
                                                .text
                                                .trim(),
                                        'qty': privQty,
                                        'rate':
                                            double.tryParse(
                                              (a['privateRateCtrl']
                                                      as TextEditingController)
                                                  .text,
                                            ) ??
                                            0.0,
                                        'paid':
                                            double.tryParse(
                                              (a['paidCtrl']
                                                      as TextEditingController)
                                                  .text,
                                            ) ??
                                            0.0,
                                        'type': 'Private',
                                        'allocatedOn': selectedAllocDate
                                            .toIso8601String(),
                                        'allocatedByName': allocatedByName,
                                        'allocatedByRole': allocatedByRole,
                                      });
                                    }
                                  }

                                  allEntries[i]['allocations'] = existingAllocs;
                                  break;
                                }
                              }

                              await CompanyStore.instance.setString(
                                'chicksPurchaseHistory',
                                json.encode(allEntries),
                              );
                              // NAYA CODE: Activity Logger
                              ActivityLogger.log(
                                actionType: 'ALLOCATE',
                                module: 'Batch',
                                message:
                                    'Chicks lot "$company" me se total $totalAllocated chicks allocate hue',
                              );

                              // ✅ NEW: agar naya batch bana ho to farmers list
                              // bhi persist karo.
                              if (farmersListChanged) {
                                await CompanyStore.instance.saveJsonList(
                                  'companyFarmers',
                                  farmersForBatchWrite,
                                );
                              }

                              Navigator.pop(context);
                              Get.snackbar(
                                'Success ✅',
                                'Sabhi chicks successfully allocate ho gaye!',
                                backgroundColor: Colors.green,
                                colorText: Colors.white,
                              );

                              // Parent list refresh karo
                              onAllocationSaved();
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green.shade700,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: const Text(
                              'Save All Allocations',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  // ✅ EDIT 2: helper method for loading permissions
  Future<Map<String, bool>> _loadCategoryPermissions() async {
    final chicks = await PermissionService.can('chicksPurchase', 'view');
    final feed = await PermissionService.can('feedPurchase', 'view');
    final medicine = await PermissionService.can('medicinePurchase', 'view');
    final labour = await PermissionService.can('labourExpense', 'view');
    final other = await PermissionService.can('otherExpense', 'view');
    final labourAdd = await PermissionService.can('labourExpense', 'add');
    final otherAdd = await PermissionService.can('otherExpense', 'add');
    return {
      'chicks': chicks,
      'feed': feed,
      'medicine': medicine,
      'labour': labour,
      'other': other,
      'labourAdd': labourAdd,
      'otherAdd': otherAdd,
    };
  }

  // ✅ EDIT 2: replaced build method
  @override
  Widget build(BuildContext context) {
    // ✅ FIX — poori screen ab 'purchaseExpense' ke 'view' permission se
    // gated hai. Owner jaise hi permission OFF karega, ye screen turant
    // "Access Nahi Hai" mein badal jayegi — manager ko back karne ki
    // zaroorat nahi (PermissionScreenGate khud reactive hai).
    return PermissionScreenGate(
      moduleId: 'purchaseExpense',
      action: 'view',
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: PurchaseExpenseScreen.primaryGreen,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
            ),
            onPressed: () => Get.back(),
          ),
          title: const Row(
            children: [
              Text('🛒', style: TextStyle(fontSize: 20)),
              SizedBox(width: 8),
              Text(
                'Purchase / Expense',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
        body: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                decoration: const BoxDecoration(
                  color: PurchaseExpenseScreen.primaryGreen,
                  borderRadius: BorderRadius.only(
                    bottomLeft: Radius.circular(28),
                    bottomRight: Radius.circular(28),
                  ),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Kya kharida ya kharcha kiya?',
                      style: TextStyle(color: Colors.white70, fontSize: 14),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Category select karein',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Categories',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 14),
                    FutureBuilder<Map<String, bool>>(
                      future: _loadCategoryPermissions(),
                      builder: (context, snapshot) {
                        if (!snapshot.hasData) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 40),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        final perms = snapshot.data!;
                        final List<Widget> cards = [];

                        if (perms['chicks'] == true) {
                          cards.add(
                            _PurchaseCategoryCard(
                              emoji: '🐣',
                              label: 'Chicks',
                              subtitle: 'Day Old Chicks',
                              bgColor: Colors.yellow.shade50,
                              borderColor: Colors.yellow.shade300,
                              iconBg: Colors.yellow.shade200,
                              textColor: Colors.orange.shade900,
                              badgeText: 'Stock In',
                              onTap: () => Get.to(
                                () => ChicksHistoryScreen(
                                  onChicksTap: widget.onChicksTap,
                                  onShowAllocation: _showAllocationDialog,
                                ),
                              ),
                            ),
                          );
                        }
                        if (perms['feed'] == true) {
                          cards.add(
                            _PurchaseCategoryCard(
                              emoji: '🌾',
                              label: 'Feed',
                              subtitle: 'Starter, Grower, Finisher',
                              bgColor: Colors.blue.shade50,
                              borderColor: Colors.blue.shade200,
                              iconBg: Colors.blue.shade100,
                              textColor: Colors.blue.shade800,
                              badgeText: 'Stock Ready',
                              onTap: () => Get.to(
                                () => FeedHistoryScreen(
                                  onFeedTap: widget.onFeedTap,
                                ),
                              ),
                            ),
                          );
                        }
                        if (perms['medicine'] == true) {
                          cards.add(
                            _PurchaseCategoryCard(
                              emoji: '💊',
                              label: 'Medicine',
                              subtitle: 'Dawai, Tika, Vitamin',
                              bgColor: Colors.teal.shade50,
                              borderColor: Colors.teal.shade200,
                              iconBg: Colors.teal.shade100,
                              textColor: Colors.teal.shade800,
                              badgeText: 'Farmer Rate',
                              onTap: () => Get.to(
                                () => MedicineHistoryScreen(
                                  onMedicineTap: widget.onMedicineTap,
                                ),
                              ),
                            ),
                          );
                        }
                        if (perms['labour'] == true) {
                          cards.add(
                            _PurchaseCategoryCard(
                              emoji: '👷',
                              label: 'Labour',
                              subtitle: 'Majdoor, Kaam kharcha',
                              bgColor: Colors.orange.shade50,
                              borderColor: Colors.orange.shade200,
                              iconBg: Colors.orange.shade100,
                              textColor: Colors.orange.shade800,
                              badgeText: 'Company Expense',
                              onTap: () => Get.to(
                                () => CategoryHistoryScreen(
                                  title: 'Labour Expense',
                                  emoji: '👷',
                                  themeColor: Colors.orange.shade800,
                                  historyPrefsKey: 'labourExpenseHistory',
                                  dateKey: 'date',
                                  onAddTap: widget.onLabourTap,
                                  addButtonLabel: 'Naya Labour Expense',
                                  emptyMessage: 'Koi record nahi.',
                                  canAdd: perms['labourAdd'] == true,
                                  itemBuilder: (context, entry) => historyEntryCard(
                                    title: entry['workerName'] ?? '-',
                                    subtitle:
                                        '${entry['labourType']} | ${entry['unitMode']}',
                                    amountLabel:
                                        '₹${(entry['totalAmount'] as num).toDouble().toStringAsFixed(2)}',
                                    entry: entry,
                                    dateKey: 'date',
                                    color: Colors.orange.shade800,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }
                        if (perms['other'] == true) {
                          cards.add(
                            _PurchaseCategoryCard(
                              emoji: '📋',
                              label: 'Other Expense',
                              subtitle: 'Miscellaneous kharcha',
                              bgColor: Colors.purple.shade50,
                              borderColor: Colors.purple.shade200,
                              iconBg: Colors.purple.shade100,
                              textColor: Colors.purple.shade800,
                              badgeText: 'Company Expense',
                              onTap: () => Get.to(
                                () => CategoryHistoryScreen(
                                  title: 'Other Expense',
                                  emoji: '📋',
                                  themeColor: Colors.purple.shade700,
                                  historyPrefsKey: 'otherExpenseHistory',
                                  dateKey: 'date',
                                  onAddTap: widget.onOtherTap,
                                  addButtonLabel: 'Naya Expense Add Karo',
                                  emptyMessage: 'Koi record nahi.',
                                  canAdd: perms['otherAdd'] == true,
                                  itemBuilder: (context, entry) => historyEntryCard(
                                    title: entry['expenseType'] ?? '-',
                                    subtitle: entry['note'] ?? 'Koi note nahi',
                                    amountLabel:
                                        '₹${(entry['amount'] as num).toDouble().toStringAsFixed(2)}',
                                    entry: entry,
                                    dateKey: 'date',
                                    color: Colors.purple.shade700,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }

                        if (cards.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 30),
                            child: Center(
                              child: Text(
                                'Aapko is section ka access nahi diya gaya hai.',
                                style: TextStyle(color: Colors.grey.shade500),
                              ),
                            ),
                          );
                        }

                        final List<Widget> rows = [];
                        for (int i = 0; i < cards.length; i += 2) {
                          final bool hasSecond = i + 1 < cards.length;
                          rows.add(
                            Padding(
                              padding: const EdgeInsets.only(bottom: 14),
                              child: Row(
                                children: [
                                  Expanded(child: cards[i]),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: hasSecond
                                        ? cards[i + 1]
                                        : const SizedBox(),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }
                        return Column(children: rows);
                      },
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ],
          ),
        ),
      ), // Scaffold
    ); // PermissionScreenGate
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🐣 STEP 3: CHICKS HISTORY SCREEN — Allocation list + Remaining qty dikhata hai
// ═══════════════════════════════════════════════════════════════════════════
class ChicksHistoryScreen extends StatefulWidget {
  final Future<void> Function() onChicksTap;
  final void Function(
    BuildContext context,
    Map<String, dynamic> entry,
    VoidCallback onSaved, {
    bool isInformationMode,
    int entryIndex,
  })
  onShowAllocation;

  const ChicksHistoryScreen({
    super.key,
    required this.onChicksTap,
    required this.onShowAllocation,
  });

  @override
  State<ChicksHistoryScreen> createState() => _ChicksHistoryScreenState();
}

class _ChicksHistoryScreenState extends State<ChicksHistoryScreen>
    with CloudSyncMixin {
  List<ChicksPurchase> _entries = [];
  bool _isLoading = true;
  // ✅ EDIT 4: permission flags
  bool _canAddPurchase = false;
  bool _canAllocate = false;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    _loadPermissions();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _loadHistory();
    _loadPermissions(); // ✅ FIX — permission live-refresh
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  // ✅ EDIT 4: load permissions
  Future<void> _loadPermissions() async {
    final addPerm = await PermissionService.can('chicksPurchaseEntry', 'add');
    final allocPerm = await PermissionService.can('chicksAllocation', 'add');
    if (!mounted) return;
    setState(() {
      _canAddPurchase = addPerm;
      _canAllocate = allocPerm;
    });
  }

  // SAFE LOAD — ek corrupt entry se puri list crash nahi hogi
  Future<void> _loadHistory() async {
    setState(() => _isLoading = true);
    final String? jsonStr = await CompanyStore.instance.getString(
      'chicksPurchaseHistory',
    );
    if (jsonStr != null) {
      try {
        final List<dynamic> raw = json.decode(jsonStr);
        List<ChicksPurchase> loadedEntries = [];

        for (var e in raw) {
          if (e is Map) {
            try {
              loadedEntries.add(
                ChicksPurchase.fromMap(Map<String, dynamic>.from(e)),
              );
            } catch (err) {
              debugPrint(
                'Chicks parse error: $err',
              ); // Kisi ek error pe puri list crash nahi hogi
            }
          }
        }
        _entries = loadedEntries;
      } catch (_) {}
    }
    if (mounted) setState(() => _isLoading = false);
  }

  // ✅ NEW: Ek lot ko date se dobara fresh load karo (edit/delete ke baad
  // sub-list screen refresh karne ke liye).
  Future<ChicksPurchase?> _refetchByDate(String date) async {
    await _loadHistory();
    try {
      return _entries.firstWhere((e) => e.date == date);
    } catch (_) {
      return null;
    }
  }

  // ✅ NEW: Chicks purchase edit — poora full-screen form (add form jaisa:
  // Billed + Free chicks, Bhada, Summary) aur Purchase Date bhi edit hoti hai.
  // NOTE: Purchase ko list mein uski PURANI date se dhoondha jaata hai (date
  // hi key hai), phir naya data + (agar badli ho to) nayi date likhi jaati hai.
  Future<void> _showEditPurchaseDialog(ChicksPurchase purchase) async {
    double numOf(dynamic v) =>
        v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);

    // 1. Raw entry nikalo (billedQty/freeQty/transportCost yahin milte hain)
    final String? firstJson = await CompanyStore.instance.getString(
      'chicksPurchaseHistory',
    );
    List<dynamic> firstAll = [];
    if (firstJson != null) {
      try {
        firstAll = json.decode(firstJson);
      } catch (_) {}
    }
    final int firstIdx = firstAll.indexWhere(
      (e) => e is Map && e['date']?.toString() == purchase.date,
    );
    if (firstIdx == -1) {
      Get.snackbar(
        'Error ⚠️',
        'Ye purchase list mein nahi mila. Screen refresh karke dobara try karo.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    final Map<String, dynamic> raw = Map<String, dynamic>.from(
      firstAll[firstIdx] as Map,
    );

    // 2. Purani values — purane entries mein billed/free/transport nahi the
    final double oldTotalChicks = numOf(raw['quantity']);
    final double oldRate = numOf(raw['rate']);
    final bool hasBreakup = raw['billedQty'] != null;
    final double oldBilled = hasBreakup
        ? numOf(raw['billedQty'])
        : oldTotalChicks;
    final double oldFree = hasBreakup ? numOf(raw['freeQty']) : 0.0;
    double oldTransport = 0.0;
    if (raw['transportCost'] != null) {
      oldTransport = numOf(raw['transportCost']);
    } else {
      final double diff = numOf(raw['totalAmount']) - (oldBilled * oldRate);
      oldTransport = diff > 0 ? diff : 0.0;
    }

    final double allocatedQty = purchase.allocations.fold(
      0.0,
      (sum, a) => sum + ((a['qty'] as num?)?.toDouble() ?? 0.0),
    );

    String fmtNum(double v) =>
        v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

    final companyCtrl = TextEditingController(text: purchase.company);
    final breedCtrl = TextEditingController(text: purchase.breed);
    final billedQtyCtrl = TextEditingController(text: fmtNum(oldBilled));
    final freeQtyCtrl = TextEditingController(
      text: oldFree > 0 ? fmtNum(oldFree) : '',
    );
    final rateCtrl = TextEditingController(text: fmtNum(oldRate));
    final transportCtrl = TextEditingController(
      text: oldTransport > 0 ? fmtNum(oldTransport) : '',
    );
    String freeType = 'Number';
    final DateTime? originalDate = parseFlexibleDate(purchase.date);
    DateTime pickedDate = originalDate ?? DateTime.now();
    bool dateTouched = false;

    final bool? saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => Dialog.fullscreen(
        child: StatefulBuilder(
          builder: (dialogCtx, setModalState) {
            final double billedQty =
                double.tryParse(billedQtyCtrl.text.trim()) ?? 0.0;
            final double freeInput =
                double.tryParse(freeQtyCtrl.text.trim()) ?? 0.0;
            final double freeQty = freeType == 'Percentage'
                ? (billedQty * freeInput / 100)
                : freeInput;
            final double totalChicks = billedQty + freeQty;
            final double rate = double.tryParse(rateCtrl.text.trim()) ?? 0.0;
            final double transportCost =
                double.tryParse(transportCtrl.text.trim()) ?? 0.0;
            final double chicksCost = billedQty * rate;
            final double grandTotal = chicksCost + transportCost;
            final double effectiveRate = totalChicks > 0
                ? (grandTotal / totalChicks)
                : 0.0;
            final bool belowAllocated = totalChicks < allocatedQty;

            // Live check: naye purchase date se pehle ki allocations
            int earlyCount = 0;
            DateTime? earliest;
            if (dateTouched) {
              for (final a in purchase.allocations) {
                final ad = parseFlexibleDate(a['allocatedOn']?.toString());
                if (ad != null && isBeforePurchaseDate(ad, pickedDate)) {
                  earlyCount++;
                  if (earliest == null || ad.isBefore(earliest)) {
                    earliest = ad;
                  }
                }
              }
            }
            final DateTime? earliestAlloc = earliest;

            return Scaffold(
              backgroundColor: const Color(0xFFF9FBF9),
              appBar: AppBar(
                backgroundColor: Colors.orange.shade800,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(dialogCtx, false),
                ),
                title: const Row(
                  children: [
                    Text('✏️', style: TextStyle(fontSize: 20)),
                    SizedBox(width: 8),
                    Text(
                      'Edit Chicks Purchase',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (allocatedQty > 0) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: belowAllocated
                              ? Colors.red.shade50
                              : Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: belowAllocated
                                ? Colors.red.shade300
                                : Colors.orange.shade200,
                          ),
                        ),
                        child: Text(
                          belowAllocated
                              ? '⛔ ${allocatedQty.toStringAsFixed(0)} chicks pehle se allocate ho chuke hain. Total chicks (Billed + Free) isse kam nahi ho sakte.'
                              : 'ℹ️ ${allocatedQty.toStringAsFixed(0)} chicks pehle se allocate hain. Total chicks (Billed + Free) isse kam nahi ho sakte.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: belowAllocated
                                ? Colors.red.shade800
                                : Colors.orange.shade900,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    TextField(
                      controller: companyCtrl,
                      decoration: InputDecoration(
                        labelText: 'Hatchery/Company Ka Naam *',
                        prefixIcon: const Icon(Icons.business_rounded),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: breedCtrl,
                      decoration: InputDecoration(
                        labelText: 'Breed / Nasal (Optional)',
                        prefixIcon: const Icon(Icons.pets_rounded),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    buildDatePickerField(
                      context: dialogCtx,
                      selectedDate: pickedDate,
                      label: 'Purchase Date',
                      onChanged: (d) => setModalState(() {
                        pickedDate = d;
                        dateTouched = true;
                      }),
                    ),
                    if (earlyCount > 0 && earliestAlloc != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '⛔ Is lot ke $earlyCount allocation is date se pehle ke hain (sabse purana ${formatDMY(earliestAlloc)})!',
                          style: TextStyle(
                            color: Colors.red.shade800,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    const Text(
                      'Chicks Quantity & Rate',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: billedQtyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            onChanged: (_) => setModalState(() {}),
                            decoration: InputDecoration(
                              labelText: 'Billed Chicks *',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: rateCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            onChanged: (_) => setModalState(() {}),
                            decoration: InputDecoration(
                              labelText: 'Rate/Chick (₹) *',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Free Chicks (Mortality Cover)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87,
                                ),
                              ),
                              Row(
                                children: [
                                  ChoiceChip(
                                    label: const Text('%'),
                                    selected: freeType == 'Percentage',
                                    onSelected: (val) => setModalState(
                                      () => freeType = 'Percentage',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  const SizedBox(width: 8),
                                  ChoiceChip(
                                    label: const Text('Num'),
                                    selected: freeType == 'Number',
                                    onSelected: (val) => setModalState(
                                      () => freeType = 'Number',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: freeQtyCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            onChanged: (_) => setModalState(() {}),
                            decoration: InputDecoration(
                              labelText: freeType == 'Percentage'
                                  ? 'Free Percentage (%)'
                                  : 'Free Chicks Number',
                              filled: true,
                              fillColor: Colors.white,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                          if (freeQty > 0) ...[
                            const SizedBox(height: 8),
                            Text(
                              '💡 Calculated Free Chicks: ${freeQty.toStringAsFixed(0)} pcs',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.orange.shade800,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: transportCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setModalState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Gaadi Bhada / Transport (₹)',
                        prefixIcon: const Icon(Icons.local_shipping_rounded),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade800,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '📊 Purchase Summary',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Total Chicks (Billed + Free)',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '${totalChicks.toStringAsFixed(0)} pcs',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'Actual Rate/Chick (Bhada milakar)',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '₹${effectiveRate.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8.0),
                            child: Divider(color: Colors.white24, height: 1),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                '💰 Grand Total',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                '₹${grandTotal.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 30),
                  ],
                ),
              ),
              bottomNavigationBar: Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                color: Colors.white,
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () async {
                      final String company = companyCtrl.text.trim();
                      if (company.isEmpty || billedQty <= 0 || rate <= 0) {
                        Get.snackbar(
                          'Sahi Value Daalein ⚠️',
                          'Company ka naam, Billed Quantity aur rate bharna zaroori hai.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                          snackPosition: SnackPosition.BOTTOM,
                          margin: const EdgeInsets.all(15),
                        );
                        return;
                      }
                      if (totalChicks < allocatedQty) {
                        Get.snackbar(
                          'Galti ⚠️',
                          'Total chicks ${allocatedQty.toStringAsFixed(0)} se kam nahi ho sakte — itne chicks allocate ho chuke hain.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                          snackPosition: SnackPosition.BOTTOM,
                          margin: const EdgeInsets.all(15),
                        );
                        return;
                      }

                      // Date aage badhne se allocations purchase se pehle ki
                      // ho gayi to STRONG warning
                      if (earlyCount > 0 && earliestAlloc != null) {
                        final bool ok =
                            await confirmPurchaseDateAfterAllocations(
                              context: dialogCtx,
                              newPurchaseDate: pickedDate,
                              earlyCount: earlyCount,
                              earliestAllocDate: earliestAlloc,
                            );
                        if (!ok) return;
                      }

                      // Fresh read — purani date se entry dhoondo (date hi key hai)
                      final String? jsonStr = await CompanyStore.instance
                          .getString('chicksPurchaseHistory');
                      List<dynamic> all = [];
                      if (jsonStr != null) {
                        try {
                          all = json.decode(jsonStr);
                        } catch (_) {}
                      }
                      final int idx = all.indexWhere(
                        (e) =>
                            e is Map && e['date']?.toString() == purchase.date,
                      );
                      if (idx == -1) {
                        Get.snackbar(
                          'Error ⚠️',
                          'Ye purchase list mein nahi mila. Screen refresh karke dobara try karo.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                        );
                        return;
                      }

                      final Map<String, dynamic> updated =
                          Map<String, dynamic>.from(all[idx] as Map);
                      updated['company'] = company;
                      updated['breed'] = breedCtrl.text.trim();
                      updated['quantity'] = totalChicks;
                      updated['billedQty'] = billedQty;
                      updated['freeQty'] = freeQty;
                      updated['rate'] = rate;
                      updated['transportCost'] = transportCost;
                      updated['totalAmount'] = grandTotal;
                      updated['effectiveRate'] = effectiveRate;
                      if (dateTouched) {
                        updated['date'] = mergePickedDate(
                          pickedDate,
                          originalDate,
                        ).toIso8601String();
                      }
                      updated['editedOn'] = DateTime.now().toIso8601String();
                      all[idx] = updated;

                      await CompanyStore.instance.setString(
                        'chicksPurchaseHistory',
                        json.encode(all),
                      );
                      ActivityLogger.log(
                        actionType: 'EDIT',
                        module: 'Purchase',
                        message:
                            'Chicks purchase edit hua: "$company" ${totalChicks.toStringAsFixed(0)} chicks @ ₹${rate.toStringAsFixed(2)}'
                            '${dateTouched ? " (date: ${formatDMY(pickedDate)})" : ""}',
                      );

                      if (!dialogCtx.mounted) return;
                      Navigator.pop(dialogCtx, true);
                    },
                    child: const Text(
                      'Save Changes',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    companyCtrl.dispose();
    breedCtrl.dispose();
    billedQtyCtrl.dispose();
    freeQtyCtrl.dispose();
    rateCtrl.dispose();
    transportCtrl.dispose();

    if (saved != true) return;
    await _loadHistory();
    Get.snackbar(
      'Saved ✅',
      'Chicks purchase update ho gaya!',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
  }

  // ✅ NEW: Farmer Allocation / Private Buyer summary row (Feed/Medicine
  // jaisa hi look) — tap karke filtered sub-list khulti hai.
  Widget _allocSummaryNavRow({
    required IconData icon,
    required String label,
    required MaterialColor color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.shade100),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color.shade700),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: color.shade900,
                ),
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: color.shade400),
          ],
        ),
      ),
    );
  }

  // ✅ NEW: Us lot ke sirf ek type (Company/Private) ke allocations ki
  // filtered sub-list screen khulo — tap karke wahi purana edit/delete
  // detail dialog khulta hai.
  void _openFilteredAllocationList(ChicksPurchase purchase, String filterType) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (routeContext) => _ChicksAllocSubListScreen(
          initialPurchase: purchase,
          filterType: filterType,
          onShowAllocation: widget.onShowAllocation,
          refetch: () => _refetchByDate(purchase.date),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // ✅ FIX — Ye screen ab 'chicksPurchase' ke 'view' se gated hai, aur
    // canNested() ke through iska grandparent 'purchaseExpense' bhi
    // automatically check hota hai. Dono mein se koi bhi OFF ho, ye screen
    // turant "Access Nahi Hai" mein badal jayegi.
    return PermissionScreenGate(
      moduleId: 'chicksPurchase',
      action: 'view',
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: Colors.orange.shade800,
          title: const Row(
            children: [
              Text('🐣', style: TextStyle(fontSize: 18)),
              SizedBox(width: 8),
              Text('Chicks Purchase'),
            ],
          ),
        ),
        body: Column(
          children: [
            // Add Button — ab PermissionGate se khud-reactive hai
            PermissionGate(
              moduleId: 'chicksPurchaseEntry',
              action: 'add',
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      await widget.onChicksTap();
                      _loadHistory();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange.shade800,
                    ),
                    icon: const Icon(Icons.add, color: Colors.white),
                    label: const Text(
                      'Naya Chicks Purchase Add Karo',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),

            // List
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _entries.isEmpty
                  ? const Center(child: Text('Koi record nahi.'))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: _entries.length,
                      itemBuilder: (context, index) {
                        final purchase = _entries[index];
                        final double remaining = purchase.remainingQty;
                        final bool fullyAllocated = remaining <= 0;

                        return Container(
                          margin: const EdgeInsets.only(bottom: 14),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.orange.shade200,
                              width: 1.2,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // ── Purchase Header ──
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: Colors.orange.shade50,
                                  borderRadius: const BorderRadius.only(
                                    topLeft: Radius.circular(14),
                                    topRight: Radius.circular(14),
                                  ),
                                ),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            purchase.company,
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 14,
                                              color: Colors.orange.shade900,
                                            ),
                                          ),
                                          Text(
                                            'Breed: ${purchase.breed} | Total: ${purchase.totalQty.toStringAsFixed(0)} Chicks',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: Colors.black54,
                                            ),
                                          ),
                                          if (purchase.addedByName.isNotEmpty)
                                            Text(
                                              '👤 ${purchase.addedByRole.isNotEmpty ? "${purchase.addedByRole}: " : ""}${purchase.addedByName}',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: Colors.black54,
                                              ),
                                            ),
                                          Text(
                                            '🕒 ${formatHistoryDateTime(purchase.date)}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Colors.black45,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '₹${purchase.totalAmount.toStringAsFixed(2)}',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 15,
                                            color: Colors.orange.shade900,
                                          ),
                                        ),
                                        // ✅ NEW: Purchase edit (date bhi)
                                        PermissionGate(
                                          moduleId: 'chicksPurchaseEntry',
                                          action: 'edit',
                                          child: IconButton(
                                            icon: Icon(
                                              Icons.edit_rounded,
                                              size: 20,
                                              color: Colors.blue.shade700,
                                            ),
                                            tooltip: 'Purchase edit karo',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: () =>
                                                _showEditPurchaseDialog(
                                                  purchase,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),

                              // ── ✅ NEW: Ab inline mixed list nahi — 2 alag
                              // buttons (Farmer Allocation / Private Buyer),
                              // Feed/Medicine jaisa hi pattern. Tap karne par
                              // us lot ke sirf usi type ke allocations ki list
                              // khulti hai, aur wahan se tap karke same
                              // edit/delete detail dialog khulta hai.
                              if (purchase.allocations.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    14,
                                    10,
                                    14,
                                    0,
                                  ),
                                  child: Column(
                                    children: [
                                      _allocSummaryNavRow(
                                        icon: Icons.people_alt_rounded,
                                        label:
                                            'Farmer Allocation (${purchase.allocations.where((a) => a['type'] == 'Company').length})',
                                        color: Colors.blue,
                                        onTap: () =>
                                            _openFilteredAllocationList(
                                              purchase,
                                              'Company',
                                            ),
                                      ),
                                      const SizedBox(height: 8),
                                      _allocSummaryNavRow(
                                        icon: Icons.storefront_rounded,
                                        label:
                                            'Private Buyer (${purchase.allocations.where((a) => a['type'] == 'Private').length})',
                                        color: Colors.green,
                                        onTap: () =>
                                            _openFilteredAllocationList(
                                              purchase,
                                              'Private',
                                            ),
                                      ),
                                    ],
                                  ),
                                ),

                              // ── STEP 3: Pending Allocation (remainingQty) ──
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  8,
                                  14,
                                  0,
                                ),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: fullyAllocated
                                        ? Colors.green.shade50
                                        : Colors.red.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: fullyAllocated
                                          ? Colors.green.shade300
                                          : Colors.red.shade300,
                                    ),
                                  ),
                                  child: Text(
                                    fullyAllocated
                                        ? '✅ Sabhi Chicks Allocate Ho Gaye!'
                                        : '⏳ Pending Allocation: ${remaining.toStringAsFixed(0)} Chicks',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                      color: fullyAllocated
                                          ? Colors.green.shade800
                                          : Colors.red.shade800,
                                    ),
                                  ),
                                ),
                              ),

                              // ── Allocate Button (remaining > 0 ho toh enable) ──
                              Padding(
                                padding: const EdgeInsets.all(14),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: PermissionGate(
                                    moduleId: 'chicksAllocation',
                                    action: 'add',
                                    // Permission na ho to bhi button dikhega,
                                    // bas hamesha disabled rahega.
                                    fallback: ElevatedButton.icon(
                                      onPressed: null,
                                      icon: const Icon(
                                        Icons.call_split_rounded,
                                        size: 18,
                                      ),
                                      label: Text(
                                        fullyAllocated
                                            ? 'Fully Allocated'
                                            : 'Allocate Chicks',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: Colors.grey.shade400,
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                        ),
                                      ),
                                    ),
                                    child: ElevatedButton.icon(
                                      // STEP 3 CONDITION: remainingQty > 0 ho toh enable
                                      onPressed: fullyAllocated
                                          ? null
                                          : () {
                                              widget.onShowAllocation(
                                                context,
                                                purchase.toMap(),
                                                _loadHistory,
                                              );
                                            },
                                      icon: const Icon(
                                        Icons.call_split_rounded,
                                        size: 18,
                                      ),
                                      label: Text(
                                        fullyAllocated
                                            ? 'Fully Allocated'
                                            : 'Allocate Chicks',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: fullyAllocated
                                            ? Colors.grey.shade400
                                            : Colors.orange.shade900,
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ), // Scaffold
    ); // PermissionScreenGate
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🧾 CHICKS ALLOCATION SUB-LIST — Ek lot ke sirf ek type (Farmer/Private)
// ke allocations ki filtered list. Tap karke wahi purana edit/delete detail
// dialog khulta hai (widget.onShowAllocation), koi naya dialog nahi likha.
// ═══════════════════════════════════════════════════════════════════════════
class _ChicksAllocSubListScreen extends StatefulWidget {
  final ChicksPurchase initialPurchase;
  final String filterType; // 'Company' ya 'Private'
  final void Function(
    BuildContext context,
    Map<String, dynamic> entry,
    VoidCallback onSaved, {
    bool isInformationMode,
    int entryIndex,
  })
  onShowAllocation;
  final Future<ChicksPurchase?> Function() refetch;

  const _ChicksAllocSubListScreen({
    required this.initialPurchase,
    required this.filterType,
    required this.onShowAllocation,
    required this.refetch,
  });

  @override
  State<_ChicksAllocSubListScreen> createState() =>
      _ChicksAllocSubListScreenState();
}

class _ChicksAllocSubListScreenState extends State<_ChicksAllocSubListScreen> {
  late ChicksPurchase _purchase;

  @override
  void initState() {
    super.initState();
    _purchase = widget.initialPurchase;
  }

  Future<void> _reload() async {
    final fresh = await widget.refetch();
    if (fresh != null && mounted) {
      setState(() => _purchase = fresh);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isFarmer = widget.filterType == 'Company';
    final List<MapEntry<int, Map<String, dynamic>>> filtered = [];
    for (int i = 0; i < _purchase.allocations.length; i++) {
      if (_purchase.allocations[i]['type'] == widget.filterType) {
        filtered.add(MapEntry(i, _purchase.allocations[i]));
      }
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.orange.shade800,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          isFarmer ? '🧑 Farmer Allocations' : '🛒 Private Buyers',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 15,
          ),
        ),
      ),
      body: filtered.isEmpty
          ? const Center(child: Text('Koi record nahi.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: filtered.length,
              itemBuilder: (context, idx) {
                final allocIndex = filtered[idx].key;
                final alloc = filtered[idx].value;
                double pending = 0.0;
                if (!isFarmer) {
                  double qty = (alloc['qty'] as num?)?.toDouble() ?? 0.0;
                  double rate = (alloc['rate'] as num?)?.toDouble() ?? 0.0;
                  double paid = (alloc['paid'] as num?)?.toDouble() ?? 0.0;
                  pending = (qty * rate) - paid;
                }
                return InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    widget.onShowAllocation(
                      context,
                      _purchase.toMap(),
                      _reload,
                      isInformationMode: true,
                      entryIndex: allocIndex,
                    );
                  },
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: isFarmer
                          ? Colors.blue.shade50
                          : Colors.green.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isFarmer
                            ? Colors.blue.shade200
                            : Colors.green.shade200,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Text(
                                    isFarmer ? '🧑 ' : '🛒 ',
                                    style: const TextStyle(fontSize: 14),
                                  ),
                                  Expanded(
                                    child: Text(
                                      '${alloc['name']}',
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${(alloc['qty'] as num).toStringAsFixed(0)} Chicks',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                if (!isFarmer) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pending > 0
                                          ? Colors.red.shade100
                                          : Colors.green.shade100,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      pending > 0
                                          ? 'Due: ₹${pending.toStringAsFixed(0)}'
                                          : 'Paid',
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: pending > 0
                                            ? Colors.red.shade900
                                            : Colors.green.shade900,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 16,
                                  color: Colors.grey.shade500,
                                ),
                              ],
                            ),
                          ],
                        ),
                        if (alloc['batchId']?.toString().isNotEmpty ?? false)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '🏷️ Batch: ${alloc['batchId']}',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                                color: Colors.purple.shade700,
                              ),
                            ),
                          ),
                        if ((alloc['allocatedByName']?.toString() ?? '')
                            .isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              '👤 ${alloc['allocatedByRole'] != null && (alloc['allocatedByRole'] as String).isNotEmpty ? "${alloc['allocatedByRole']}: " : ""}${alloc['allocatedByName']}',
                              style: TextStyle(
                                fontSize: 10,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ),
                        if (alloc['allocatedOn'] != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              '🕒 ${formatHistoryDateTime(alloc['allocatedOn']?.toString())}',
                              style: TextStyle(
                                fontSize: 10,
                                color: Colors.grey.shade500,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🌾 FEED STOCK SYSTEM — Medicine jaisa hi pattern: 3 FIXED running-stock
// entities (Starter/Grower/Finisher). Har purchase isi mein add hota hai,
// aur Farmer Allocation bhi isi se hoti hai (per-type Purchase History +
// Farmer Allocations, jaisa Medicine mein hai).
//
// NOTE: Purani "Private Sales" (feedSalesHistory, lot-name se match) feature
// yahan carry-forward nahi ki — Gopi ke spec mein sirf 2 sections maange the
// (Purchase History + Farmer Allocations), Private Buyers nahi. Agar wo bhi
// chahiye ho to sales_screen.dart dekhna padega (uploaded nahi hai abhi).
// ═══════════════════════════════════════════════════════════════════════════

const List<String> kFeedTypeIds = ['starter', 'grower', 'finisher'];
const Map<String, String> kFeedTypeNames = {
  'starter': 'Starter Feed',
  'grower': 'Grower Feed',
  'finisher': 'Finisher Feed',
};
const Map<String, String> kFeedTypeEmoji = {
  'starter': '🐣',
  'grower': '🐥',
  'finisher': '🐔',
};

/// Ek baar purane 'feedPurchaseHistory' lots ko naye 3-entity system mein
/// migrate karta hai (Gopi ke confirm kiye anusaar) — allocations bhi split
/// karke migrate hoti hain (ek purani allocation jisme S+G+F teeno ho, wo
/// teeno type ki apni-apni list mein chali jaati hai). Dobara migration nahi
/// chalta agar ek baar ho chuka ho.
Future<List<Map<String, dynamic>>> ensureFeedStockMigrated() async {
  List<Map<String, dynamic>> stock = await CompanyStore.instance.getJsonList(
    'feedStockList',
  );

  for (final id in kFeedTypeIds) {
    if (!stock.any((s) => s['id'] == id)) {
      stock.add({
        'id': id,
        'name': kFeedTypeNames[id],
        'unit': 'bag',
        'totalBags': 0.0,
        'weightedAvgCost': 0.0,
        'purchaseHistory': [],
        'allocations': [],
        'privateSales': [],
      });
    }
  }

  final bool migrationDone = stock.any((s) => s['migratedFromOldLots'] == true);
  if (!migrationDone) {
    List<Map<String, dynamic>> oldLots = await CompanyStore.instance
        .getJsonList('feedPurchaseHistory');
    for (final lot in oldLots) {
      final String company = lot['company']?.toString() ?? '';
      final String date =
          lot['date']?.toString() ?? DateTime.now().toIso8601String();
      final String addedByName = lot['addedByName']?.toString() ?? '';
      final String addedByRole = lot['addedByRole']?.toString() ?? '';

      for (final id in kFeedTypeIds) {
        final typeData = lot[id] as Map?;
        final double bags = (typeData?['bags'] as num?)?.toDouble() ?? 0.0;
        final double perBagPrice =
            (typeData?['perBagPrice'] as num?)?.toDouble() ?? 0.0;
        if (bags <= 0) continue;

        final entry = stock.firstWhere((s) => s['id'] == id);
        final double oldTotal = (entry['totalBags'] as num?)?.toDouble() ?? 0.0;
        final double oldAvg =
            (entry['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
        final double newTotal = oldTotal + bags;
        final double newAvg = newTotal > 0
            ? ((oldTotal * oldAvg) + (bags * perBagPrice)) / newTotal
            : perBagPrice;
        entry['totalBags'] = newTotal;
        entry['weightedAvgCost'] = newAvg;
        final hist = (entry['purchaseHistory'] as List?) ?? [];
        hist.add({
          'id': '${DateTime.now().microsecondsSinceEpoch}_$id',
          'company': company,
          'bags': bags,
          'perBagPrice': perBagPrice,
          'date': date,
          'addedByName': addedByName,
          'addedByRole': addedByRole,
          'migrated': true,
        });
        entry['purchaseHistory'] = hist;
      }

      final List<dynamic> oldAllocs = lot['allocations'] ?? [];
      for (final a in oldAllocs) {
        for (final id in kFeedTypeIds) {
          final double qty = (a['${id}Qty'] as num?)?.toDouble() ?? 0.0;
          if (qty <= 0) continue;
          final entry = stock.firstWhere((s) => s['id'] == id);
          final allocs = (entry['allocations'] as List?) ?? [];
          allocs.add({
            'id': '${a['id'] ?? DateTime.now().microsecondsSinceEpoch}_$id',
            'farmerName': a['farmerName'],
            'farmerId': a['farmerId'],
            'batchId': a['batchId'],
            'qty': qty,
            'rate': a['${id}Rate'] ?? 0.0,
            'allocatedOn': a['allocatedOn'],
            'allocatedByName': a['allocatedByName'],
            'allocatedByRole': a['allocatedByRole'],
            'migrated': true,
          });
          entry['allocations'] = allocs;
        }
      }
    }
    for (final s in stock) {
      s['migratedFromOldLots'] = true;
    }
  }

  await CompanyStore.instance.saveJsonList('feedStockList', stock);
  return stock;
}

// ═══════════════════════════════════════════════════════════════════════════
// 📦 FEED SIZE-WISE STOCK (derived — koi naya stock field save nahi hota)
// ═══════════════════════════════════════════════════════════════════════════
class FeedSizeStock {
  final Map<double, double> sized; // kgPerBag -> bacha bags
  final double unsized; // "Size nahi pata" (purana) bags
  const FeedSizeStock(this.sized, this.unsized);

  double get totalKg => sized.entries.fold(0.0, (a, e) => a + e.key * e.value);

  /// Is kg-size ka allocate-able stock (size ka apna + purane unsized bags).
  double availFor(double kg) => (sized[kg] ?? 0.0) + unsized;

  List<double> get kgsWithStock {
    final l = sized.keys.where((k) => (sized[k] ?? 0) > 0).toList();
    l.sort((a, b) => b.compareTo(a));
    return l;
  }

  String defaultKgText() {
    double? best;
    for (final k in kgsWithStock) {
      if (best == null || sized[k]! > sized[best]!) best = k;
    }
    return (best ?? 50.0).toStringAsFixed(1);
  }

  String describe() {
    final parts = <String>[
      for (final k in kgsWithStock)
        '${feedFmtQty(k)} kg × ${feedFmtQty(sized[k]!)} bag',
      if (unsized > 0) 'Size nahi pata × ${feedFmtQty(unsized)} bag',
    ];
    return parts.isEmpty ? 'koi nahi' : parts.join(' • ');
  }
}

FeedSizeStock computeFeedSizeStock(Map entry) {
  final purchased = <double, double>{};
  double sizedPurchased = 0.0;
  for (final p in ((entry['purchaseHistory'] as List?) ?? [])) {
    final sz = (p as Map)['sizes'];
    if (sz is List) {
      for (final z in sz) {
        final kg = stockNum((z as Map)['kgPerBag']);
        final b = stockNum(z['bags']);
        if (kg > 0 && b > 0) {
          purchased[kg] = (purchased[kg] ?? 0.0) + b;
          sizedPurchased += b;
        }
      }
    }
  }
  double unsized = stockNum(entry['totalBags']) - sizedPurchased;
  if (unsized < 0) unsized = 0.0;

  final out = <double, double>{};
  double extra = 0.0; // jis outflow ki size match nahi hui
  void take(dynamic m) {
    final q = stockNum((m as Map)['qty']);
    final kg = stockNum(m['kgPerBag']);
    if (kg > 0 && purchased.containsKey(kg)) {
      out[kg] = (out[kg] ?? 0.0) + q;
    } else {
      extra += q;
    }
  }

  for (final a in ((entry['allocations'] as List?) ?? [])) {
    take(a);
  }
  for (final sale in ((entry['privateSales'] as List?) ?? [])) {
    take(sale);
  }

  final sized = <double, double>{};
  purchased.forEach((kg, b) {
    double left = b - (out[kg] ?? 0.0);
    if (left < 0) {
      extra += -left;
      left = 0.0;
    }
    sized[kg] = left;
  });

  // Unsized outflow pehle purane "size nahi pata" bags se kato
  final double fromUnsized = extra < unsized ? extra : unsized;
  unsized -= fromUnsized;
  extra -= fromUnsized;
  if (extra > 0) {
    final keys = sized.keys.toList()..sort((a, b) => b.compareTo(a));
    for (final k in keys) {
      if (extra <= 0) break;
      final t = sized[k]! < extra ? sized[k]! : extra;
      sized[k] = sized[k]! - t;
      extra -= t;
    }
  }
  return FeedSizeStock(sized, unsized);
}

/// ✅ NEW: Farmer se wapas aaya (return) feed — khula KG me, type ke andar.
double feedReturnAvailable(Map entry) {
  double inKg = 0.0;
  for (final r in ((entry['returns'] as List?) ?? [])) {
    inKg += stockNum((r as Map)['kg']);
  }
  double outKg = 0.0;
  for (final a in ((entry['returnAllocations'] as List?) ?? [])) {
    outKg += stockNum((a as Map)['kg']);
  }
  final d = inKg - outKg;
  return d > 0 ? d : 0.0;
}

/// Return feed ki cost: type ka average cost per bag ÷ average KG per bag.
double feedCostPerKg(Map entry) {
  final double avgBag = stockNum(entry['weightedAvgCost']);
  double kgSum = 0.0, bagSum = 0.0;
  for (final p in ((entry['purchaseHistory'] as List?) ?? [])) {
    final sz = (p as Map)['sizes'];
    if (sz is List) {
      for (final z in sz) {
        final kg = stockNum((z as Map)['kgPerBag']);
        final bg = stockNum(z['bags']);
        if (kg > 0 && bg > 0) {
          kgSum += kg * bg;
          bagSum += bg;
        }
      }
    }
  }
  final double avgKgPerBag = bagSum > 0 ? kgSum / bagSum : 50.0;
  return avgKgPerBag > 0 ? avgBag / avgKgPerBag : 0.0;
}

/// Stock screen: "• 2875 kg" (size-wise purchase na ho to khali).
String feedTotalKgText(Map entry) {
  final st = computeFeedSizeStock(entry);
  if (st.sized.isEmpty) return '';
  return '• ${feedFmtQty(st.totalKg)} kg';
}

/// Stock screen: har bag size ki line — "50 kg bag | 40 bag | 2000 kg".
Widget feedSizeStockLines(Map entry, MaterialColor c) {
  final st = computeFeedSizeStock(entry);
  final double retKg = feedReturnAvailable(entry);
  final kgs = st.kgsWithStock;
  if ((st.sized.isEmpty || (kgs.isEmpty && st.unsized <= 0)) && retKg <= 0) {
    return const SizedBox.shrink();
  }
  Widget line(String a, String b, String d, {bool bold = true}) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Row(
      children: [
        Expanded(
          flex: 5,
          child: Text(
            a,
            style: TextStyle(
              fontSize: 12,
              fontWeight: bold ? FontWeight.bold : FontWeight.normal,
              color: c.shade800,
            ),
          ),
        ),
        Expanded(flex: 3, child: Text(b, style: const TextStyle(fontSize: 12))),
        Expanded(
          flex: 3,
          child: Text(
            d,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: c.shade700,
            ),
          ),
        ),
      ],
    ),
  );
  return Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, color: c.shade100),
        for (final k in kgs)
          line(
            '${feedFmtQty(k)} kg bag',
            '${feedFmtQty(st.sized[k]!)} bag',
            '${feedFmtQty(k * st.sized[k]!)} kg',
          ),
        if (st.sized.isNotEmpty && st.unsized > 0)
          line(
            'Size nahi pata (purana)',
            '${feedFmtQty(st.unsized)} bag',
            '—',
            bold: false,
          ),
        if (retKg > 0)
          line('↩️ Return Feed (khula)', '', '${feedFmtQty(retKg)} kg'),
      ],
    ),
  );
}

/// Feed Purchase screen: sirf kharida ka breakup (kitne kg ke kitne bag).
Widget feedPurchaseSizeChips(Map entry) {
  final purchased = <double, double>{};
  double sizedBags = 0.0;
  for (final p in ((entry['purchaseHistory'] as List?) ?? [])) {
    final sz = (p as Map)['sizes'];
    if (sz is List) {
      for (final z in sz) {
        final kg = stockNum((z as Map)['kgPerBag']);
        final b = stockNum(z['bags']);
        if (kg > 0 && b > 0) {
          purchased[kg] = (purchased[kg] ?? 0.0) + b;
          sizedBags += b;
        }
      }
    }
  }
  if (purchased.isEmpty) return const SizedBox.shrink();
  final kgs = purchased.keys.toList()..sort((a, b) => b.compareTo(a));
  final double legacy = stockNum(entry['totalBags']) - sizedBags;
  Widget chip(String t) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: Colors.blue.shade100),
    ),
    child: Text(t, style: TextStyle(fontSize: 11, color: Colors.blue.shade900)),
  );
  return Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 2),
    child: Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final k in kgs)
          chip('${feedFmtQty(k)} kg × ${feedFmtQty(purchased[k]!)} bag'),
        if (legacy > 0) chip('Size nahi pata × ${feedFmtQty(legacy)} bag'),
      ],
    ),
  );
}

double computeFeedRemaining(Map<String, dynamic> feedType) {
  final double total = (feedType['totalBags'] as num?)?.toDouble() ?? 0.0;
  double allocated = 0.0;
  for (final a in ((feedType['allocations'] as List?) ?? [])) {
    allocated += (a['qty'] as num?)?.toDouble() ?? 0.0;
  }
  double sold = 0.0;
  for (final s in ((feedType['privateSales'] as List?) ?? [])) {
    sold += (s['qty'] as num?)?.toDouble() ?? 0.0;
  }
  return (total - allocated - sold).clamp(0.0, double.infinity);
}

/// ✅ NEW: Private (non-farmer) feed sale record karo — sales_screen.dart
/// se call hota hai. Medicine ke private-buyer pattern jaisa, bas ab feed
/// bhi persistent per-type stock (feedStockList) se link hai, lot se nahi.
Future<void> recordFeedPrivateSale({
  required String feedTypeId,
  required String buyerName,
  required String mobile,
  required double qty,
  required double rate,
  required double paidAmount,
  String addedByName = '',
  String addedByRole = '',
  double kgPerBag = 0.0, // ✅ NEW: optional bag size
}) async {
  List<Map<String, dynamic>> stock = await ensureFeedStockMigrated();
  final idx = stock.indexWhere((s) => s['id'] == feedTypeId);
  if (idx == -1) return;
  final sales = (stock[idx]['privateSales'] as List?) ?? [];
  sales.add({
    'id': DateTime.now().millisecondsSinceEpoch.toString(),
    'buyerName': buyerName,
    'mobile': mobile,
    'qty': qty,
    'rate': rate,
    'paidAmount': paidAmount,
    'date': DateTime.now().toIso8601String(),
    'addedByName': addedByName,
    'addedByRole': addedByRole,
    if (kgPerBag > 0) 'kgPerBag': kgPerBag,
  });
  stock[idx]['privateSales'] = sales;
  await CompanyStore.instance.saveJsonList('feedStockList', stock);
}

// ═══════════════════════════════════════════════════════════════════════════
// 🌾 FEED BAG-SIZE ROWS — ek type me alag-alag bag size (10×50kg, 15×25kg...)
// ═══════════════════════════════════════════════════════════════════════════
String feedFmtQty(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

String feedFmtExact(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

class FeedSizeRow {
  final TextEditingController bags;
  final TextEditingController kg;
  final TextEditingController rate;
  FeedSizeRow({String bags = '', String kg = '50', String rate = ''})
    : bags = TextEditingController(text: bags),
      kg = TextEditingController(text: kg),
      rate = TextEditingController(text: rate);

  double get bagsV => double.tryParse(bags.text.trim()) ?? 0.0;
  double get kgV => double.tryParse(kg.text.trim()) ?? 0.0;
  double get rateV => double.tryParse(rate.text.trim()) ?? 0.0;
  double get totalKg => bagsV * kgV;
  double get amount => bagsV * rateV;

  void dispose() {
    bags.dispose();
    kg.dispose();
    rate.dispose();
  }
}

class FeedSizeGroup {
  final List<FeedSizeRow> rows;
  FeedSizeGroup({List<FeedSizeRow>? rows}) : rows = rows ?? [FeedSizeRow()];

  /// Purchase-history entry se rows banao (purani entry = ek row, KG khali).
  factory FeedSizeGroup.fromHistory(Map raw) {
    final s = raw['sizes'];
    if (s is List && s.isNotEmpty) {
      return FeedSizeGroup(
        rows: s.map<FeedSizeRow>((e) {
          final m = e as Map;
          return FeedSizeRow(
            bags: feedFmtExact(stockNum(m['bags'])),
            kg: feedFmtExact(stockNum(m['kgPerBag'])),
            rate: feedFmtExact(stockNum(m['rate'])),
          );
        }).toList(),
      );
    }
    return FeedSizeGroup(
      rows: [
        FeedSizeRow(
          bags: feedFmtExact(stockNum(raw['bags'])),
          kg: '',
          rate: feedFmtExact(stockNum(raw['perBagPrice'])),
        ),
      ],
    );
  }

  double get totalBags => rows.fold(0.0, (a, r) => a + r.bagsV);
  double get totalKg => rows.fold(0.0, (a, r) => a + r.totalKg);
  double get totalAmount => rows.fold(0.0, (a, r) => a + r.amount);

  /// Sirf wo rows jinme bags > 0 hain.
  List<Map<String, dynamic>> toSizes() => [
    for (final r in rows)
      if (r.bagsV > 0) {'bags': r.bagsV, 'kgPerBag': r.kgV, 'rate': r.rateV},
  ];

  String? validate({bool requireKg = true}) {
    for (final r in rows) {
      if (r.bagsV <= 0) continue;
      if (r.rate.text.trim().isEmpty || r.rateV < 0) {
        return 'Jis row me bags hain, uska Rate/bag bharo.';
      }
      if (requireKg && r.kgV <= 0) {
        return 'Jis row me bags hain, uska KG/bag bharo.';
      }
    }
    return null;
  }

  void dispose() {
    for (final r in rows) {
      r.dispose();
    }
  }
}

class FeedSizeSection extends StatelessWidget {
  final String emoji;
  final String label;
  final MaterialColor color;
  final FeedSizeGroup group;
  final VoidCallback onChanged;
  const FeedSizeSection({
    super.key,
    required this.emoji,
    required this.label,
    required this.color,
    required this.group,
    required this.onChanged,
  });

  InputDecoration _dec(String label) => InputDecoration(
    labelText: label,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
  );

  @override
  Widget build(BuildContext context) {
    final numKb = const TextInputType.numberWithOptions(decimal: true);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.shade300, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '$emoji $label',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: color.shade800,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: color.shade50,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '₹${group.totalAmount.toStringAsFixed(2)}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: color.shade800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final r in group.rows)
            Padding(
              key: ObjectKey(r),
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 10,
                    child: TextField(
                      controller: r.bags,
                      keyboardType: numKb,
                      onChanged: (_) => onChanged(),
                      decoration: _dec('Bags'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 10,
                    child: TextField(
                      controller: r.kg,
                      keyboardType: numKb,
                      onChanged: (_) => onChanged(),
                      decoration: _dec('KG/bag'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 12,
                    child: TextField(
                      controller: r.rate,
                      keyboardType: numKb,
                      onChanged: (_) => onChanged(),
                      decoration: _dec('Rate/bag ₹'),
                    ),
                  ),
                  SizedBox(
                    width: 36,
                    child: group.rows.length > 1
                        ? IconButton(
                            padding: EdgeInsets.zero,
                            icon: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: Colors.red.shade600,
                            ),
                            onPressed: () {
                              group.rows.remove(r);
                              WidgetsBinding.instance.addPostFrameCallback(
                                (_) => r.dispose(),
                              );
                              onChanged();
                            },
                          )
                        : null,
                  ),
                ],
              ),
            ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: color.shade700,
              side: BorderSide(color: color.shade300),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Aur bag size jodo'),
            onPressed: () {
              group.rows.add(FeedSizeRow());
              onChanged();
            },
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${feedFmtQty(group.totalBags)} bags • ${feedFmtQty(group.totalKg)} kg',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.black87,
                ),
              ),
              Text(
                '₹${group.totalAmount.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Feed purchase add karo — Medicine ke `addOrUpdateMedicinePurchase` jaisa
/// hi weighted-average pattern, bas unit hamesha "bag" fixed hai.
Future<void> addOrUpdateFeedPurchase({
  required String feedTypeId,
  required double bags,
  required double perBagPrice,
  required String company,
  String addedByName = '',
  String addedByRole = '',
  DateTime? purchaseDate, // ✅ NEW
  List<Map<String, dynamic>>? sizes, // ✅ NEW: bag-size rows
}) async {
  final DateTime effectiveDate = purchaseDate ?? DateTime.now(); // ✅ NEW
  List<Map<String, dynamic>> stock = await ensureFeedStockMigrated();
  final idx = stock.indexWhere((s) => s['id'] == feedTypeId);
  if (idx == -1) return;
  final entry = stock[idx];
  final double oldTotal = (entry['totalBags'] as num?)?.toDouble() ?? 0.0;
  final double oldAvg = (entry['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
  final double newTotal = oldTotal + bags;
  final double newAvg = newTotal > 0
      ? ((oldTotal * oldAvg) + (bags * perBagPrice)) / newTotal
      : perBagPrice;
  entry['totalBags'] = newTotal;
  entry['weightedAvgCost'] = newAvg;
  final hist = (entry['purchaseHistory'] as List?) ?? [];
  hist.add({
    'id': DateTime.now().millisecondsSinceEpoch.toString(),
    'company': company,
    'bags': bags,
    'perBagPrice': perBagPrice,
    'date': effectiveDate.toIso8601String(), // ✅ CHANGED: use selected date
    'addedByName': addedByName,
    'addedByRole': addedByRole,
    if (sizes != null && sizes.isNotEmpty) 'sizes': sizes,
  });
  entry['purchaseHistory'] = hist;
  stock[idx] = entry;
  await CompanyStore.instance.saveJsonList('feedStockList', stock);
  // NAYA CODE: Activity Logger
  ActivityLogger.log(
    actionType: 'ADD',
    module: 'Feed',
    message:
        'Naya $feedTypeId feed kharida gaya: $bags Bags @ ₹$perBagPrice/bag company "$company" se',
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 🌾 FEED HISTORY SCREEN — Medicine jaisa 3 running-stock cards
// ═══════════════════════════════════════════════════════════════════════════
class FeedHistoryScreen extends StatefulWidget {
  final Future<void> Function() onFeedTap;
  const FeedHistoryScreen({super.key, required this.onFeedTap});

  @override
  State<FeedHistoryScreen> createState() => _FeedHistoryScreenState();
}

class _FeedHistoryScreenState extends State<FeedHistoryScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _feedStock = [];
  bool _isLoading = true;
  bool _changed = false;
  // ✅ EDIT 5: permission flags
  bool _canAddPurchase = false;
  bool _canAllocate = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadPermissions();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
    _loadPermissions(); // ✅ FIX — permission live-refresh
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _loadPermissions() async {
    final addPerm = await PermissionService.can('feedPurchaseEntry', 'add');
    final allocPerm = await PermissionService.can('feedAllocation', 'add');
    if (!mounted) return;
    setState(() {
      _canAddPurchase = addPerm;
      _canAllocate = allocPerm;
    });
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final stock = await ensureFeedStockMigrated();
    stock.sort(
      (a, b) => kFeedTypeIds
          .indexOf(a['id'])
          .compareTo(kFeedTypeIds.indexOf(b['id'])),
    );
    if (mounted) {
      setState(() {
        _feedStock = stock;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // ✅ FIX — 'feedPurchase' ke 'view' se gated, aur canNested() ke through
    // grandparent 'purchaseExpense' bhi automatically cascade hota hai.
    return PermissionScreenGate(
      moduleId: 'feedPurchase',
      action: 'view',
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) Get.back(result: _changed);
        },
        child: Scaffold(
          backgroundColor: const Color(0xFFF5F5F5),
          appBar: AppBar(
            backgroundColor: Colors.blue.shade700,
            leading: IconButton(
              icon: const Icon(
                Icons.arrow_back_ios_new_rounded,
                color: Colors.white,
              ),
              onPressed: () => Get.back(result: _changed),
            ),
            title: const Row(
              children: [
                Text('🌾', style: TextStyle(fontSize: 18)),
                SizedBox(width: 8),
                Text('Feed Purchase'),
              ],
            ),
          ),
          body: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    PermissionGate(
                      moduleId: 'feedPurchaseEntry',
                      action: 'add',
                      child: Column(
                        children: [
                          SizedBox(
                            width: double.infinity,
                            height: 50,
                            child: ElevatedButton.icon(
                              onPressed: () async {
                                await widget.onFeedTap();
                                _changed = true;
                                _load();
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.blue.shade700,
                              ),
                              icon: const Icon(Icons.add, color: Colors.white),
                              label: const Text(
                                'Naya Feed Purchase',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                    PermissionGate(
                      moduleId: 'feedAllocation',
                      action: 'add',
                      child: Column(
                        children: [
                          SizedBox(
                            width: double.infinity,
                            height: 50,
                            child: ElevatedButton.icon(
                              onPressed: () async {
                                final result =
                                    await _showFeedAllocateToFarmerDialog(
                                      context,
                                      _feedStock,
                                    );
                                if (result == true) {
                                  _changed = true;
                                  _load();
                                }
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.orange.shade700,
                              ),
                              icon: const Icon(
                                Icons.person_add_alt_1_rounded,
                                color: Colors.white,
                              ),
                              label: const Text(
                                'Allocate to Farmer',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    ..._feedStock.map(
                      (f) => _FeedRunningStockCard(
                        feedType: f,
                        onChanged: () {
                          _changed = true;
                          _load();
                        },
                      ),
                    ),
                  ],
                ),
        ),
      ), // PopScope
    ); // PermissionScreenGate
  }
}

// ── Running stock card (Medicine's _MedicineRunningLotCard jaisa) ──
class _FeedRunningStockCard extends StatelessWidget {
  final Map<String, dynamic> feedType;
  final VoidCallback onChanged;
  const _FeedRunningStockCard({
    required this.feedType,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final String id = feedType['id']?.toString() ?? '';
    final String name =
        feedType['name']?.toString() ?? kFeedTypeNames[id] ?? id;
    final String emoji = kFeedTypeEmoji[id] ?? '🌾';
    final double total = (feedType['totalBags'] as num?)?.toDouble() ?? 0.0;
    final double remaining = computeFeedRemaining(feedType);
    final double avgCost =
        (feedType['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
    final int purchaseCount =
        ((feedType['purchaseHistory'] as List?) ?? []).length;
    final int allocCount = ((feedType['allocations'] as List?) ?? []).length;
    final int privateSaleCount =
        ((feedType['privateSales'] as List?) ?? []).length;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.blue.shade100),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(14),
                topRight: Radius.circular(14),
              ),
            ),
            child: Row(
              children: [
                Text(emoji, style: const TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                          color: Colors.blue.shade900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Total Kharida: ${total.toStringAsFixed(0)} bag',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black54,
                        ),
                      ),
                      feedPurchaseSizeChips(feedType),
                      Text(
                        'Bacha: ${remaining.toStringAsFixed(0)} bag',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: remaining > 0
                              ? Colors.green.shade700
                              : Colors.grey,
                        ),
                      ),
                      if (feedReturnAvailable(feedType) > 0)
                        Text(
                          '↩️ Return Feed (khula): ${feedFmtQty(feedReturnAvailable(feedType))} kg',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.teal.shade700,
                          ),
                        ),
                      if (avgCost > 0)
                        Text(
                          'Avg Cost: ₹${avgCost.toStringAsFixed(2)} / bag',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black45,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                _navRow(
                  icon: Icons.history_rounded,
                  label: 'Purchase History ($purchaseCount baar kharida)',
                  onTap: () async {
                    await Get.to(
                      () => FeedPurchaseHistoryScreen(feedTypeId: id),
                    );
                    onChanged();
                  },
                ),
                const SizedBox(height: 8),
                _navRow(
                  icon: Icons.people_alt_rounded,
                  label: 'Farmer Allocations ($allocCount)',
                  onTap: () async {
                    await Get.to(
                      () => FeedFarmerAllocationsListScreen(feedTypeId: id),
                    );
                    onChanged();
                  },
                ),
                const SizedBox(height: 8),
                _navRow(
                  icon: Icons.storefront_rounded,
                  label: 'Private Buyers ($privateSaleCount)',
                  onTap: () async {
                    await Get.to(
                      () => FeedPrivateBuyersListScreen(feedTypeId: id),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _navRow({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.blue.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.blue.shade100),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: Colors.blue.shade700),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.blue.shade900,
                ),
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: Colors.blue.shade400),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🌾 ALLOCATE TO FARMER — single farmer, teeno type ek session mein optional
// ═══════════════════════════════════════════════════════════════════════════
Future<bool?> _showFeedAllocateToFarmerDialog(
  BuildContext context,
  List<Map<String, dynamic>> feedStock,
) async {
  double availFor(String id) {
    final entry = feedStock.firstWhere((s) => s['id'] == id, orElse: () => {});
    if (entry.isEmpty) return 0.0;
    return computeFeedRemaining(entry);
  }

  double avgCostFor(String id) {
    final entry = feedStock.firstWhere((s) => s['id'] == id, orElse: () => {});
    return (entry['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
  }

  final double availS = availFor('starter');
  final double availG = availFor('grower');
  final double availF = availFor('finisher');

  // ✅ FIX #11 — CompanyStore se Rule-1 config padho
  double defaultBillingPerBag = 42.0 * 50.0;
  double feedKgPerBagCfg = 50.0;
  try {
    final String? r1Json = await CompanyStore.instance.getString(
      'rule1SettlementConfig',
    );
    if (r1Json != null) {
      final Map<String, dynamic> r1 = json.decode(r1Json);
      final double bigFeedRate = (r1['bigFeedRate'] ?? 42.0).toDouble();
      final double bigKgPerBag = (r1['bigKgPerBag'] ?? 50.0).toDouble();
      defaultBillingPerBag = bigFeedRate * bigKgPerBag;
      feedKgPerBagCfg = bigKgPerBag;
    }
  } catch (_) {}

  List<dynamic> rawFarmers = await CompanyStore.instance.getJsonList(
    'companyFarmers',
  );
  List<String> farmerOptions = rawFarmers.map((f) {
    String name = f['name']?.toString() ?? 'Unknown';
    String mobile = f['phone']?.toString() ?? 'No Mobile';
    String location = f['district']?.toString() ?? 'No Location';
    return "$name - $mobile - $location";
  }).toList();
  final Map<String, String> farmerDisplayToId = {};
  for (int fi = 0; fi < rawFarmers.length; fi++) {
    farmerDisplayToId[farmerOptions[fi]] =
        rawFarmers[fi]['id']?.toString() ?? '';
  }

  final farmerSearchCtrl = TextEditingController();
  String? selectedFarmer;
  String? selectedFarmerId;
  bool dropdownVisible = false;
  DateTime selectedAllocDate = DateTime.now(); // ✅ NEW

  final starterQtyCtrl = TextEditingController();
  final starterRateCtrl = TextEditingController(
    text: defaultBillingPerBag.toStringAsFixed(2),
  );
  final growerQtyCtrl = TextEditingController();
  final growerRateCtrl = TextEditingController(
    text: defaultBillingPerBag.toStringAsFixed(2),
  );
  final finisherQtyCtrl = TextEditingController();
  final finisherRateCtrl = TextEditingController(
    text: defaultBillingPerBag.toStringAsFixed(2),
  );

  // ✅ FIX: New controllers for per‑type kg per bag
  Map<String, dynamic> feedEntryFor(String id) =>
      feedStock.firstWhere((s) => s['id'] == id, orElse: () => {});
  double retAvailFor(String id) {
    final e = feedEntryFor(id);
    return e.isEmpty ? 0.0 : feedReturnAvailable(e);
  }

  double retCostFor(String id) {
    final e = feedEntryFor(id);
    return e.isEmpty ? 0.0 : feedCostPerKg(e);
  }

  final starterRetCtrl = TextEditingController();
  final growerRetCtrl = TextEditingController();
  final finisherRetCtrl = TextEditingController();

  FeedSizeStock sizeStockFor(String id) {
    final e = feedStock.firstWhere((s) => s['id'] == id, orElse: () => {});
    return e.isEmpty ? const FeedSizeStock({}, 0.0) : computeFeedSizeStock(e);
  }

  final starterKgPerBagCtrl = TextEditingController(
    text: sizeStockFor('starter').defaultKgText(),
  );
  final growerKgPerBagCtrl = TextEditingController(
    text: sizeStockFor('grower').defaultKgText(),
  );
  final finisherKgPerBagCtrl = TextEditingController(
    text: sizeStockFor('finisher').defaultKgText(),
  );

  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Dialog.fullscreen(
      child: StatefulBuilder(
        builder: (context, setModalState) {
          return Scaffold(
            backgroundColor: const Color(0xFFF9FBF9),
            appBar: AppBar(
              backgroundColor: Colors.orange.shade800,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.pop(context, false),
              ),
              title: const Text(
                'Feed Allocate Karo',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
            body: Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.orange.shade800,
                  width: double.infinity,
                  child: Text(
                    'Bacha: S ${availS.toStringAsFixed(0)} | G ${availG.toStringAsFixed(0)} | F ${availF.toStringAsFixed(0)} Bag',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ✅ NEW: Allocation Date — default aaj
                        buildDatePickerField(
                          context: context,
                          selectedDate: selectedAllocDate,
                          label: 'Allocation Date',
                          onChanged: (d) =>
                              setModalState(() => selectedAllocDate = d),
                        ),
                        Builder(
                          builder: (_) {
                            final lines = feedAddShortageLines(feedStock, {
                              'starter':
                                  double.tryParse(starterQtyCtrl.text.trim()) ??
                                  0.0,
                              'grower':
                                  double.tryParse(growerQtyCtrl.text.trim()) ??
                                  0.0,
                              'finisher':
                                  double.tryParse(
                                    finisherQtyCtrl.text.trim(),
                                  ) ??
                                  0.0,
                            }, selectedAllocDate);
                            if (lines.isEmpty) return const SizedBox.shrink();
                            return Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                '⛔ Is date tak maal kam hai: ${lines.length} type mein. Save par warning aayegi.',
                                style: TextStyle(
                                  color: Colors.red.shade800,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: farmerSearchCtrl,
                          decoration: InputDecoration(
                            labelText:
                                'Apna Farmer Search Karein (Naam, Mobile ya Jagah) *',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: selectedFarmer != null
                                ? const Icon(
                                    Icons.check_circle_rounded,
                                    color: Colors.green,
                                  )
                                : null,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            helperText: selectedFarmer != null
                                ? '✅ Selected: $selectedFarmer'
                                : 'Type karein aur neeche se select karein',
                            helperMaxLines: 2,
                          ),
                          onChanged: (_) => setModalState(() {
                            dropdownVisible = true;
                            selectedFarmer = null;
                            selectedFarmerId = null;
                          }),
                        ),
                        if (dropdownVisible &&
                            farmerSearchCtrl.text.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Container(
                            constraints: const BoxConstraints(maxHeight: 160),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              border: Border.all(color: Colors.orange.shade200),
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.08),
                                  blurRadius: 6,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Builder(
                              builder: (ctx) {
                                final query = farmerSearchCtrl.text
                                    .toLowerCase();
                                final filtered = farmerOptions
                                    .where(
                                      (f) => f.toLowerCase().contains(query),
                                    )
                                    .toList();
                                if (filtered.isEmpty) {
                                  return const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Text(
                                      'Koi farmer nahi mila',
                                      style: TextStyle(color: Colors.grey),
                                    ),
                                  );
                                }
                                return ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: filtered.length,
                                  itemBuilder: (ctx2, fi) {
                                    final option = filtered[fi];
                                    return InkWell(
                                      onTap: () => setModalState(() {
                                        selectedFarmer = option;
                                        selectedFarmerId =
                                            farmerDisplayToId[option];
                                        farmerSearchCtrl.text = option;
                                        dropdownVisible = false;
                                      }),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        child: Text(
                                          option,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        _feedAllocInput(
                          'Starter',
                          starterQtyCtrl,
                          starterRateCtrl,
                          starterKgPerBagCtrl, // ✅ FIX: pass kg controller
                          availS,
                          avgCostFor('starter'),
                          setModalState,
                          sizeStock: sizeStockFor('starter'),
                          retKgCtrl: starterRetCtrl,
                          retAvail: retAvailFor('starter'),
                          retCostPerKg: retCostFor('starter'),
                        ),
                        _feedAllocInput(
                          'Grower',
                          growerQtyCtrl,
                          growerRateCtrl,
                          growerKgPerBagCtrl, // ✅ FIX
                          availG,
                          avgCostFor('grower'),
                          setModalState,
                          sizeStock: sizeStockFor('grower'),
                          retKgCtrl: growerRetCtrl,
                          retAvail: retAvailFor('grower'),
                          retCostPerKg: retCostFor('grower'),
                        ),
                        _feedAllocInput(
                          'Finisher',
                          finisherQtyCtrl,
                          finisherRateCtrl,
                          finisherKgPerBagCtrl, // ✅ FIX
                          availF,
                          avgCostFor('finisher'),
                          setModalState,
                          sizeStock: sizeStockFor('finisher'),
                          retKgCtrl: finisherRetCtrl,
                          retAvail: retAvailFor('finisher'),
                          retCostPerKg: retCostFor('finisher'),
                        ),
                      ],
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  color: Colors.white,
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () async {
                        final String farmerName =
                            (selectedFarmer ?? farmerSearchCtrl.text).trim();
                        double sQty =
                            double.tryParse(starterQtyCtrl.text) ?? 0.0;
                        double gQty =
                            double.tryParse(growerQtyCtrl.text) ?? 0.0;
                        double fQty =
                            double.tryParse(finisherQtyCtrl.text) ?? 0.0;

                        if (farmerName.isEmpty) {
                          Get.snackbar(
                            'Error',
                            'Farmer select karein.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        final double rS =
                            double.tryParse(starterRetCtrl.text.trim()) ?? 0.0;
                        final double rG =
                            double.tryParse(growerRetCtrl.text.trim()) ?? 0.0;
                        final double rF =
                            double.tryParse(finisherRetCtrl.text.trim()) ?? 0.0;
                        if (rS > retAvailFor('starter') ||
                            rG > retAvailFor('grower') ||
                            rF > retAvailFor('finisher')) {
                          Get.snackbar(
                            'Error',
                            'Return feed available KG se zyada nahi de sakte.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (sQty <= 0 &&
                            gQty <= 0 &&
                            fQty <= 0 &&
                            rS <= 0 &&
                            rG <= 0 &&
                            rF <= 0) {
                          Get.snackbar(
                            'Error',
                            'Kam se kam ek type ki quantity bharein.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (sQty > availS) {
                          Get.snackbar(
                            'Error',
                            'Starter: sirf ${availS.toStringAsFixed(0)} bag available hai',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (gQty > availG) {
                          Get.snackbar(
                            'Error',
                            'Grower: sirf ${availG.toStringAsFixed(0)} bag available hai',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (fQty > availF) {
                          Get.snackbar(
                            'Error',
                            'Finisher: sirf ${availF.toStringAsFixed(0)} bag available hai',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (selectedFarmerId == null ||
                            selectedFarmerId!.isEmpty) {
                          Get.snackbar(
                            'Farmer Select Karein ⚠️',
                            'Kripya dropdown list se hi farmer select karein.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }

                        List<Map<String, dynamic>> farmersForBatch =
                            await CompanyStore.instance.getJsonList(
                              'companyFarmers',
                            );
                        Map<String, dynamic>? farmerMap;
                        int farmerIdxInList = -1;
                        for (int fi = 0; fi < farmersForBatch.length; fi++) {
                          if (farmersForBatch[fi]['id']?.toString() ==
                              selectedFarmerId) {
                            farmerMap = Map<String, dynamic>.from(
                              farmersForBatch[fi],
                            );
                            farmerIdxInList = fi;
                            break;
                          }
                        }
                        if (farmerMap == null) {
                          Get.snackbar(
                            'Error',
                            'Farmer record nahi mila.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }

                        String? linkedBatchId;
                        final runningBatch = findRunningBatch(farmerMap);
                        if (runningBatch != null) {
                          linkedBatchId = runningBatch['batchId']?.toString();
                        } else {
                          final completedBatches = findCompletedBatches(
                            farmerMap,
                          );
                          final String? choice = await showDialog<String>(
                            context: context,
                            barrierDismissible: false,
                            builder: (ctx) => AlertDialog(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              title: const Text('Batch Nahi Mila ⚠️'),
                              content: Text(
                                '$farmerName ka koi RUNNING batch nahi hai.\n\n'
                                'Kya ye feed kisi NAYE batch ke liye hai (jo abhi banega), '
                                'ya kisi PURANE (completed) batch ke liye hai?',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, 'cancel'),
                                  child: const Text(
                                    'Cancel',
                                    style: TextStyle(color: Colors.grey),
                                  ),
                                ),
                                if (completedBatches.isNotEmpty)
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx, 'old'),
                                    child: const Text('Purane Batch Ka'),
                                  ),
                                ElevatedButton(
                                  onPressed: () => Navigator.pop(ctx, 'new'),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: Colors.blue.shade800,
                                  ),
                                  child: const Text(
                                    'Naya Batch',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          );

                          if (choice == null || choice == 'cancel') return;

                          if (choice == 'old') {
                            final Map<String, dynamic>?
                            picked = await showDialog<Map<String, dynamic>>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Batch Chuniye'),
                                content: SizedBox(
                                  width: double.maxFinite,
                                  child: ListView.builder(
                                    shrinkWrap: true,
                                    itemCount: completedBatches.length,
                                    itemBuilder: (c, bi) {
                                      final b = completedBatches[bi];
                                      return ListTile(
                                        title: Text(
                                          b['batchId']?.toString() ?? '-',
                                        ),
                                        subtitle: Text(
                                          '${b['chicksCount']} chicks | ${b['startDate'] ?? ''}',
                                        ),
                                        onTap: () => Navigator.pop(ctx, b),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            );
                            if (picked == null) return;
                            linkedBatchId = picked['batchId']?.toString();
                          }
                        }

                        // ✅ NEW: Date-wise stock kam ho to STRONG warning
                        {
                          final freshStock = await ensureFeedStockMigrated();
                          final shortLines = feedAddShortageLines(freshStock, {
                            'starter': sQty,
                            'grower': gQty,
                            'finisher': fQty,
                          }, selectedAllocDate);
                          if (shortLines.isNotEmpty) {
                            if (!context.mounted) return;
                            final bool goAhead = await confirmStockShortage(
                              context: context,
                              lines: shortLines,
                            );
                            if (!goAhead) return;
                          }
                        }

                        // ✅ NEW: Bag-size ke hisaab se stock check
                        {
                          final fs = await ensureFeedStockMigrated();
                          final Map<String, TextEditingController> kgIn = {
                            'starter': starterKgPerBagCtrl,
                            'grower': growerKgPerBagCtrl,
                            'finisher': finisherKgPerBagCtrl,
                          };
                          final Map<String, double> qIn = {
                            'starter': sQty,
                            'grower': gQty,
                            'finisher': fQty,
                          };
                          for (final id in kFeedTypeIds) {
                            final rk =
                                double.tryParse(
                                  (id == 'starter'
                                          ? starterRetCtrl
                                          : id == 'grower'
                                          ? growerRetCtrl
                                          : finisherRetCtrl)
                                      .text
                                      .trim(),
                                ) ??
                                0.0;
                            if (rk > 0) {
                              final e0 = fs.firstWhere(
                                (x) => x['id'] == id,
                                orElse: () => {},
                              );
                              if (e0.isEmpty || rk > feedReturnAvailable(e0)) {
                                Get.snackbar(
                                  'Error',
                                  '${kFeedTypeNames[id] ?? id}: return feed itna available nahi hai.',
                                  backgroundColor: Colors.red,
                                  colorText: Colors.white,
                                );
                                return;
                              }
                            }
                            final q = qIn[id] ?? 0.0;
                            if (q <= 0) continue;
                            final ent = fs.firstWhere(
                              (x) => x['id'] == id,
                              orElse: () => {},
                            );
                            if (ent.isEmpty) continue;
                            final st = computeFeedSizeStock(ent);
                            if (st.sized.isEmpty) continue;
                            final double kg =
                                double.tryParse(kgIn[id]!.text.trim()) ?? 50.0;
                            final double a = st.availFor(kg);
                            if (q > a) {
                              Get.snackbar(
                                'Bag Size Check Karo ⚠️',
                                '${kFeedTypeNames[id] ?? id}: ${feedFmtQty(kg)} kg size ke sirf ${feedFmtQty(a)} bag bache hain. Sahi size chuno.',
                                backgroundColor: Colors.red,
                                colorText: Colors.white,
                                snackPosition: SnackPosition.BOTTOM,
                                margin: const EdgeInsets.all(15),
                              );
                              return;
                            }
                          }
                        }

                        final String allocatedByRole =
                            await SessionService.currentRole ?? 'Owner';
                        final String allocatedByName =
                            await SessionService.currentName ?? '';
                        final String groupId = DateTime.now()
                            .millisecondsSinceEpoch
                            .toString();
                        final String allocDate = selectedAllocDate
                            .toIso8601String();

                        if (linkedBatchId != null && farmerIdxInList >= 0) {
                          final target = farmersForBatch[farmerIdxInList];
                          for (var b in (target['batches'] ?? [])) {
                            if (b['batchId']?.toString() == linkedBatchId) {
                              final DateTime now = selectedAllocDate; // ✅ NEW
                              final dateStr =
                                  '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
                              final int totalBags = (sQty + gQty + fQty)
                                  .toInt();

                              // ✅ FIX: per‑type kg values from controllers
                              final double sKgPerBag =
                                  double.tryParse(
                                    starterKgPerBagCtrl.text.trim(),
                                  ) ??
                                  50.0;
                              final double gKgPerBag =
                                  double.tryParse(
                                    growerKgPerBagCtrl.text.trim(),
                                  ) ??
                                  50.0;
                              final double fKgPerBag =
                                  double.tryParse(
                                    finisherKgPerBagCtrl.text.trim(),
                                  ) ??
                                  50.0;
                              final double totalFeedKgCalc =
                                  (sQty * sKgPerBag) +
                                  (gQty * gKgPerBag) +
                                  (fQty * fKgPerBag) +
                                  rS +
                                  rG +
                                  rF;

                              b['dailyEntries'] ??= [];
                              b['dailyEntries'].add({
                                'type': 'cost',
                                'date': dateStr,
                                'weight': '0',
                                'mortality': '0',
                                'feed': totalBags.toString(),
                                'feedStarterBags': sQty.toInt(),
                                'feedGrowerBags': gQty.toInt(),
                                'feedFinisherBags': fQty.toInt(),
                                'feedStarterKgPerBag': sKgPerBag,
                                'feedGrowerKgPerBag': gKgPerBag,
                                'feedFinisherKgPerBag': fKgPerBag,
                                'feedTotalKg': totalFeedKgCalc,
                                if (rS + rG + rF > 0)
                                  'feedReturnKg': rS + rG + rF,
                                'remainingFeed': '0',
                                'enteredBy': allocatedByRole,
                                'timestamp': now.toIso8601String(),
                                'source': 'feedAllocation',
                              });
                              break;
                            }
                          }
                          await CompanyStore.instance.saveJsonList(
                            'companyFarmers',
                            farmersForBatch,
                          );
                        }

                        List<Map<String, dynamic>> stock =
                            await ensureFeedStockMigrated();
                        final Map<String, double> qtyByType = {
                          'starter': sQty,
                          'grower': gQty,
                          'finisher': fQty,
                        };
                        final Map<String, TextEditingController> rateByType = {
                          'starter': starterRateCtrl,
                          'grower': growerRateCtrl,
                          'finisher': finisherRateCtrl,
                        };
                        final Map<String, TextEditingController> kgCtrlByType =
                            {
                              'starter': starterKgPerBagCtrl,
                              'grower': growerKgPerBagCtrl,
                              'finisher': finisherKgPerBagCtrl,
                            };
                        for (final id in kFeedTypeIds) {
                          final qty = qtyByType[id] ?? 0.0;
                          if (qty <= 0) continue;
                          final idx = stock.indexWhere((s) => s['id'] == id);
                          if (idx == -1) continue;
                          final allocs =
                              (stock[idx]['allocations'] as List?) ?? [];
                          allocs.add({
                            'id': '$groupId-$id',
                            'groupId': groupId,
                            'farmerName': farmerName,
                            'farmerId': selectedFarmerId,
                            'batchId': linkedBatchId,
                            'qty': qty,
                            'kgPerBag':
                                double.tryParse(
                                  kgCtrlByType[id]!.text.trim(),
                                ) ??
                                50.0,
                            'rate':
                                double.tryParse(rateByType[id]!.text) ?? 0.0,
                            'costAtAllocation':
                                (stock[idx]['weightedAvgCost'] as num?)
                                    ?.toDouble() ??
                                0.0,
                            'allocatedOn': allocDate,
                            'allocatedByName': allocatedByName,
                            'allocatedByRole': allocatedByRole,
                          });
                          stock[idx]['allocations'] = allocs;
                        }
                        // ✅ NEW: Return feed (khula KG) allocation — alag list
                        final Map<String, double> retByType = {
                          'starter': rS,
                          'grower': rG,
                          'finisher': rF,
                        };
                        for (final id in kFeedTypeIds) {
                          final rk = retByType[id] ?? 0.0;
                          if (rk <= 0) continue;
                          final idx = stock.indexWhere((s) => s['id'] == id);
                          if (idx == -1) continue;
                          final double kgBag =
                              double.tryParse(kgCtrlByType[id]!.text.trim()) ??
                              50.0;
                          final double ratePerKg =
                              (double.tryParse(rateByType[id]!.text) ?? 0.0) /
                              (kgBag > 0 ? kgBag : 50.0);
                          final ra =
                              (stock[idx]['returnAllocations'] as List?) ?? [];
                          ra.add({
                            'id': '$groupId-$id-ret',
                            'groupId': groupId,
                            'farmerName': farmerName,
                            'farmerId': selectedFarmerId,
                            'batchId': linkedBatchId,
                            'kg': rk,
                            'ratePerKg': ratePerKg,
                            'costPerKg': feedCostPerKg(stock[idx]),
                            'allocatedOn': allocDate,
                            'allocatedByName': allocatedByName,
                            'allocatedByRole': allocatedByRole,
                          });
                          stock[idx]['returnAllocations'] = ra;
                        }
                        await CompanyStore.instance.saveJsonList(
                          'feedStockList',
                          stock,
                        );
                        // NAYA CODE: Activity Logger
                        ActivityLogger.log(
                          actionType: 'ALLOCATE',
                          module: 'Feed',
                          message:
                              'Farmer "$farmerName" ko feed allocate hua: Starter($sQty), Grower($gQty), Finisher($fQty)',
                        );

                        if (!context.mounted) return;
                        Navigator.pop(context, true);
                        Get.snackbar(
                          'Saved ✅',
                          'Feed allocate ho gaya!',
                          backgroundColor: Colors.green,
                          colorText: Colors.white,
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.orange.shade800,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const Text(
                        'Save Allocation',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

// ✅ SAFE VERSION — Error-Free _feedAllocInput (with kgPerBagCtrl)
Widget _feedAllocInput(
  String title,
  TextEditingController qtyCtrl,
  TextEditingController rateCtrl,
  TextEditingController kgPerBagCtrl, // ✅ FIX: added
  double avail,
  double purchaseRatePerBag,
  StateSetter setModalState, {
  FeedSizeStock? sizeStock,
  TextEditingController? retKgCtrl,
  double retAvail = 0.0,
  double retCostPerKg = 0.0,
}) {
  double qty = double.tryParse(qtyCtrl.text) ?? 0.0;
  double billingRate = double.tryParse(rateCtrl.text) ?? 0.0;
  bool isOver = qty > avail;
  final double kgV = double.tryParse(kgPerBagCtrl.text.trim()) ?? 0.0;
  final bool sizeAware = sizeStock != null && sizeStock.sized.isNotEmpty;
  final double sizeAvail = sizeAware ? sizeStock!.availFor(kgV) : 0.0;
  final bool sizeOver = sizeAware && qty > 0 && qty <= avail && qty > sizeAvail;
  final double retKgV = double.tryParse(retKgCtrl?.text.trim() ?? '') ?? 0.0;
  final bool retOver = retKgV > retAvail;
  final double retRatePerKg = billingRate / (kgV > 0 ? kgV : 50.0);
  final double retProfit = retKgV * (retRatePerKg - retCostPerKg);
  double totalCost = qty * purchaseRatePerBag;
  double totalBilling = qty * billingRate;
  double profit = totalBilling - totalCost;
  bool hasCalc = qty > 0 && billingRate > 0;

  return Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: isOver ? Colors.red.shade50 : Colors.white,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        color: isOver ? Colors.red.shade300 : Colors.grey.shade300,
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header row
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '🌾 $title',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 14,
                color: Colors.blue.shade900,
              ),
            ),
            Text(
              'Bacha: ${avail.toStringAsFixed(0)} Bag',
              style: TextStyle(
                fontSize: 11,
                color: isOver ? Colors.red.shade700 : Colors.green.shade700,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        // Purchase rate info (readonly)
        if (purchaseRatePerBag > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Text(
              'Auto Cost: ₹${purchaseRatePerBag.toStringAsFixed(2)} / Bag',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
          ),
        const SizedBox(height: 6),
        // Qty + Billing Rate
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => setModalState(() {}),
                decoration: InputDecoration(
                  labelText: 'Qty (Bag)',
                  isDense: true,
                  errorText: isOver ? 'Max ${avail.toStringAsFixed(0)}' : null,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: rateCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => setModalState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Billing Rate (₹/Bag)',
                  isDense: true,
                ),
              ),
            ),
          ],
        ),
        // ✅ FIX: new field — bag weight in KG
        const SizedBox(height: 8),
        TextField(
          controller: kgPerBagCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => setModalState(() {}),
          decoration: const InputDecoration(
            labelText: 'Is Bag Ka Actual Weight (KG)',
            hintText: 'e.g. 50.0',
            isDense: true,
          ),
        ),
        if (sizeAware) ...[
          const SizedBox(height: 6),
          Text(
            'Size-wise bacha: ${sizeStock!.describe()}',
            style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
          ),
          if (sizeOver)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                '⛔ ${feedFmtQty(kgV)} kg size ke sirf ${feedFmtQty(sizeAvail)} bag bache hain.',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Colors.red.shade700,
                ),
              ),
            ),
        ],
        if (retAvail > 0 && retKgCtrl != null) ...[
          const SizedBox(height: 10),
          TextField(
            controller: retKgCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setModalState(() {}),
            decoration: InputDecoration(
              labelText: '↩️ Return Feed se (KG)',
              hintText: 'Available: ${feedFmtQty(retAvail)} kg',
              helperText: 'Return feed bacha hai: ${feedFmtQty(retAvail)} kg',
              isDense: true,
              errorText: retOver ? 'Max ${feedFmtQty(retAvail)} kg' : null,
            ),
          ),
          if (retKgV > 0 && !retOver)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Rate ₹${retRatePerKg.toStringAsFixed(2)}/kg • Cost ₹${retCostPerKg.toStringAsFixed(2)}/kg • Profit ₹${retProfit.toStringAsFixed(0)} (sirf is allocation me gina jayega)',
                style: TextStyle(fontSize: 11, color: Colors.teal.shade800),
              ),
            ),
        ],
        // Profit / Loss mini widget (only if hasCalc)
        if (hasCalc) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: profit >= 0 ? Colors.blue.shade50 : Colors.orange.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: profit >= 0
                    ? Colors.blue.shade200
                    : Colors.orange.shade200,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Cost: ₹${totalCost.toStringAsFixed(0)}',
                  style: const TextStyle(fontSize: 11, color: Colors.black54),
                ),
                Text(
                  'Bill: ₹${totalBilling.toStringAsFixed(0)}',
                  style: const TextStyle(fontSize: 11, color: Colors.black54),
                ),
                Text(
                  profit >= 0
                      ? '📈 +₹${profit.toStringAsFixed(0)}'
                      : '📉 -₹${profit.abs().toStringAsFixed(0)}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: profit >= 0
                        ? Colors.blue.shade800
                        : Colors.orange.shade800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 📜 FEED PURCHASE HISTORY SCREEN (per type)
// ═══════════════════════════════════════════════════════════════════════════
class FeedPurchaseHistoryScreen extends StatefulWidget {
  final String feedTypeId;
  const FeedPurchaseHistoryScreen({super.key, required this.feedTypeId});

  @override
  State<FeedPurchaseHistoryScreen> createState() =>
      _FeedPurchaseHistoryScreenState();
}

class _FeedPurchaseHistoryScreenState extends State<FeedPurchaseHistoryScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _history = [];
  String _name = '';
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final stock = await ensureFeedStockMigrated();
    final entry = stock.firstWhere(
      (s) => s['id'] == widget.feedTypeId,
      orElse: () => {},
    );
    // ✅ NEW: storage ka asli index '_idx' (sorted list se edit ke liye)
    final List<Map<String, dynamic>> hist = [];
    final rawHist = (entry['purchaseHistory'] as List?) ?? [];
    for (int hi = 0; hi < rawHist.length; hi++) {
      final m = Map<String, dynamic>.from(rawHist[hi] as Map);
      m['_idx'] = hi;
      hist.add(m);
    }
    hist.sort(
      (a, b) =>
          (b['date'] ?? '').toString().compareTo((a['date'] ?? '').toString()),
    );
    if (mounted) {
      setState(() {
        _history = hist;
        _name =
            entry['name']?.toString() ??
            kFeedTypeNames[widget.feedTypeId] ??
            '';
        _isLoading = false;
      });
    }
  }

  // ✅ NEW: Feed purchase edit — full-screen form (Company, Date, Bags, Rate).
  // Save par is type ka totalBags aur weightedAvgCost dobara nikalte hain.
  Future<void> _showEditPurchase(Map<String, dynamic> h) async {
    final int srcIdx = (h['_idx'] as int?) ?? -1;
    final stock0 = await ensureFeedStockMigrated();
    final int tIdx0 = stock0.indexWhere((s) => s['id'] == widget.feedTypeId);
    if (tIdx0 == -1) return;
    final entry0 = stock0[tIdx0];
    final purchases0 = (entry0['purchaseHistory'] as List?) ?? [];
    if (srcIdx < 0 || srcIdx >= purchases0.length) {
      Get.snackbar(
        'Error ⚠️',
        'Ye purchase nahi mila. Screen refresh karke dobara try karo.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    final Map raw = purchases0[srcIdx] as Map;
    final double oldBags = stockNum(raw['bags']);
    final double oldPrice = stockNum(raw['perBagPrice']);
    final String rawId = raw['id']?.toString() ?? '';
    final DateTime? originalDate = parseFlexibleDate(raw['date']?.toString());

    // Is type ka allocate + private sale — total isse kam nahi ho sakta
    double usedBags = 0.0;
    for (final a in ((entry0['allocations'] as List?) ?? [])) {
      usedBags += stockNum((a as Map)['qty']);
    }
    for (final sale in ((entry0['privateSales'] as List?) ?? [])) {
      usedBags += stockNum((sale as Map)['qty']);
    }
    final double otherBags = stockNum(entry0['totalBags']) - oldBags;
    final double minBags = (usedBags - otherBags) > 0
        ? (usedBags - otherBags)
        : 0.0;
    final String typeName =
        kFeedTypeNames[widget.feedTypeId] ?? widget.feedTypeId;
    final String typeEmoji = kFeedTypeEmoji[widget.feedTypeId] ?? '🌾';

    final companyCtrl = TextEditingController(
      text: raw['company']?.toString() ?? '',
    );
    final group = FeedSizeGroup.fromHistory(raw);
    final bool hadSizes =
        raw['sizes'] is List && (raw['sizes'] as List).isNotEmpty;
    DateTime pickedDate = originalDate ?? DateTime.now();
    bool dateTouched = false;

    final bool? saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => Dialog.fullscreen(
        child: StatefulBuilder(
          builder: (dialogCtx, setModalState) {
            final double bags = group.totalBags;
            final double total = group.totalAmount;
            final double price = bags > 0 ? total / bags : 0.0;
            final bool belowMin = bags < minBags;

            // Live: naya date/bags se stock kam padega?
            final Map<String, dynamic> newP = {
              'date': mergePickedDate(
                pickedDate,
                originalDate,
              ).toIso8601String(),
              'bags': bags,
            };
            final before = findStockShortage(buildFeedEvents(entry0));
            final after = findStockShortage(
              buildFeedEvents(
                entry0,
                replacePurchaseIndex: srcIdx,
                newPurchase: newP,
              ),
            );
            final bool worse = isWorseShortage(before, after);

            return Scaffold(
              backgroundColor: const Color(0xFFF9FBF9),
              appBar: AppBar(
                backgroundColor: Colors.blue.shade700,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(dialogCtx, false),
                ),
                title: Text(
                  '✏️ Edit $typeName Purchase',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (usedBags > 0) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: belowMin
                              ? Colors.red.shade50
                              : Colors.blue.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: belowMin
                                ? Colors.red.shade300
                                : Colors.blue.shade200,
                          ),
                        ),
                        child: Text(
                          '${belowMin ? "⛔" : "ℹ️"} Is type ke ${usedBags.toStringAsFixed(0)} bag allocate/sale ho chuke hain. Is purchase ke bags kam se kam ${minBags.toStringAsFixed(0)} hone chahiye.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: belowMin
                                ? Colors.red.shade800
                                : Colors.blue.shade900,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    TextField(
                      controller: companyCtrl,
                      decoration: InputDecoration(
                        labelText: 'Company Ka Naam *',
                        prefixIcon: const Icon(Icons.business_rounded),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    buildDatePickerField(
                      context: dialogCtx,
                      selectedDate: pickedDate,
                      label: 'Purchase Date',
                      onChanged: (d) => setModalState(() {
                        pickedDate = d;
                        dateTouched = true;
                      }),
                    ),
                    if (worse)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '⛔ Is badlav se ${formatDMY(after!.date)} ko ${after.shortage.toStringAsFixed(0)} bag kam padega (us din allocation/sale ho chuki hai)!',
                          style: TextStyle(
                            color: Colors.red.shade800,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    const SizedBox(height: 20),
                    FeedSizeSection(
                      emoji: typeEmoji,
                      label: '$typeName Feed',
                      color: Colors.blue,
                      group: group,
                      onChanged: () => setModalState(() {}),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade700,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            '💰 Total',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            '₹${total.toStringAsFixed(2)}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 30),
                  ],
                ),
              ),
              bottomNavigationBar: Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                color: Colors.white,
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () async {
                      if (companyCtrl.text.trim().isEmpty ||
                          bags <= 0 ||
                          price < 0) {
                        Get.snackbar(
                          'Sahi Value Daalein ⚠️',
                          'Company ka naam aur bags (0 se zyada) bharna zaroori hai.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                          snackPosition: SnackPosition.BOTTOM,
                          margin: const EdgeInsets.all(15),
                        );
                        return;
                      }
                      final String? sizeErr = group.validate(
                        requireKg: hadSizes,
                      );
                      if (sizeErr != null) {
                        Get.snackbar(
                          'Bag Size Check Karo ⚠️',
                          sizeErr,
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                          snackPosition: SnackPosition.BOTTOM,
                          margin: const EdgeInsets.all(15),
                        );
                        return;
                      }
                      if (belowMin) {
                        Get.snackbar(
                          'Galti ⚠️',
                          'Bags ${minBags.toStringAsFixed(0)} se kam nahi ho sakte — itna maal allocate/sale ho chuka hai.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                          snackPosition: SnackPosition.BOTTOM,
                          margin: const EdgeInsets.all(15),
                        );
                        return;
                      }
                      if (worse && after != null) {
                        final bool ok = await confirmStockShortage(
                          context: dialogCtx,
                          lines: [
                            '$typeName: ${formatDMY(after.date)} ko ${after.shortage.toStringAsFixed(0)} bag kam padega — us din allocation/sale ho chuki hai, lekin maal tab tak aaya hi nahi dikhega.',
                          ],
                        );
                        if (!ok) return;
                      }

                      // Fresh read + wahi record (index + id) confirm karo
                      final stock1 = await ensureFeedStockMigrated();
                      final int tIdx = stock1.indexWhere(
                        (s) => s['id'] == widget.feedTypeId,
                      );
                      if (tIdx == -1) return;
                      final entry = stock1[tIdx];
                      final purchases =
                          (entry['purchaseHistory'] as List?) ?? [];
                      if (srcIdx >= purchases.length ||
                          (rawId.isNotEmpty &&
                              (purchases[srcIdx] as Map)['id']?.toString() !=
                                  rawId)) {
                        Get.snackbar(
                          'Error ⚠️',
                          'Data beech mein badal gaya. Screen refresh karke dobara try karo.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                        );
                        return;
                      }
                      final Map p = purchases[srcIdx] as Map;
                      final double curTotal = stockNum(entry['totalBags']);
                      final double curAvg = stockNum(entry['weightedAvgCost']);
                      final double oldB = stockNum(p['bags']);
                      final double oldP = stockNum(p['perBagPrice']);
                      final double newTotal = curTotal - oldB + bags;
                      final double newValue =
                          (curTotal * curAvg) - (oldB * oldP) + (bags * price);
                      entry['totalBags'] = newTotal;
                      entry['weightedAvgCost'] = (newTotal > 0 && newValue > 0)
                          ? newValue / newTotal
                          : 0.0;
                      p['company'] = companyCtrl.text.trim();
                      p['bags'] = bags;
                      p['perBagPrice'] = price;
                      final newSizes = group.toSizes();
                      if (newSizes.isNotEmpty &&
                          newSizes.every((z) => stockNum(z['kgPerBag']) > 0)) {
                        p['sizes'] = newSizes;
                      } else {
                        p.remove('sizes');
                      }
                      if (dateTouched) {
                        p['date'] = mergePickedDate(
                          pickedDate,
                          originalDate,
                        ).toIso8601String();
                      }
                      p['editedOn'] = DateTime.now().toIso8601String();
                      await CompanyStore.instance.saveJsonList(
                        'feedStockList',
                        stock1,
                      );
                      ActivityLogger.log(
                        actionType: 'EDIT',
                        module: 'Feed',
                        message:
                            '$typeName purchase edit hua: ${bags.toStringAsFixed(0)} bag @ ₹${price.toStringAsFixed(2)} "${companyCtrl.text.trim()}"'
                            '${dateTouched ? " (date: ${formatDMY(pickedDate)})" : ""}',
                      );
                      if (!dialogCtx.mounted) return;
                      Navigator.pop(dialogCtx, true);
                    },
                    child: const Text(
                      'Save Changes',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    companyCtrl.dispose();
    group.dispose();
    if (saved != true) return;
    await _load();
    Get.snackbar(
      'Saved ✅',
      'Feed purchase update ho gaya!',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.blue.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: Text(
          '📜 $_name — Purchase History',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 15,
          ),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _history.isEmpty
          ? const Center(child: Text('Koi purchase record nahi.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _history.length,
              itemBuilder: (context, i) {
                final h = _history[i];
                final double bags = (h['bags'] as num?)?.toDouble() ?? 0.0;
                final double perBag =
                    (h['perBagPrice'] as num?)?.toDouble() ?? 0.0;
                final List sizes = (h['sizes'] is List)
                    ? (h['sizes'] as List)
                    : const [];
                double totalKgAll = 0.0;
                for (final z in sizes) {
                  totalKgAll +=
                      stockNum((z as Map)['bags']) * stockNum(z['kgPerBag']);
                }
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.blue.shade100),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            h['company']?.toString() ?? '-',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '₹${(bags * perBag).toStringAsFixed(2)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.blue.shade800,
                                ),
                              ),
                              // ✅ NEW: Purchase edit (date bhi)
                              PermissionGate(
                                moduleId: 'feedPurchaseEntry',
                                action: 'edit',
                                child: IconButton(
                                  icon: Icon(
                                    Icons.edit_rounded,
                                    size: 20,
                                    color: Colors.blue.shade700,
                                  ),
                                  tooltip: 'Purchase edit karo',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _showEditPurchase(h),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      if (sizes.isNotEmpty) ...[
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final z in sizes)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.blue.shade50,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '${feedFmtQty(stockNum((z as Map)['bags']))} bags × ${feedFmtQty(stockNum(z['kgPerBag']))} kg @ ₹${feedFmtQty(stockNum(z['rate']))}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.blue.shade900,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Total: ${feedFmtQty(bags)} bags • ${feedFmtQty(totalKgAll)} kg  |  Avg: ₹${perBag.toStringAsFixed(2)}/bag'
                          '${totalKgAll > 0 ? "  |  ₹${((bags * perBag) / totalKgAll).toStringAsFixed(2)}/kg" : ""}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.black54,
                          ),
                        ),
                      ] else
                        Text(
                          '${bags.toStringAsFixed(0)} bag @ ₹${perBag.toStringAsFixed(2)}/bag',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.black54,
                          ),
                        ),
                      if ((h['addedByName']?.toString() ?? '').isNotEmpty)
                        Text(
                          '👤 ${h['addedByRole'] ?? ''}: ${h['addedByName']}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black54,
                          ),
                        ),
                      if ((h['date']?.toString() ?? '').isNotEmpty)
                        Text(
                          '🕒 ${formatHistoryDateTime(h['date'].toString())}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black45,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🧑 FEED FARMER ALLOCATIONS LIST SCREEN (per type)
// ═══════════════════════════════════════════════════════════════════════════
class FeedFarmerAllocationsListScreen extends StatefulWidget {
  final String feedTypeId;
  const FeedFarmerAllocationsListScreen({super.key, required this.feedTypeId});

  @override
  State<FeedFarmerAllocationsListScreen> createState() =>
      _FeedFarmerAllocationsListScreenState();
}

class _FeedFarmerAllocationsListScreenState
    extends State<FeedFarmerAllocationsListScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _allocs = [];
  String _name = '';
  bool _isLoading = true;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final stock = await ensureFeedStockMigrated();
    final entry = stock.firstWhere(
      (s) => s['id'] == widget.feedTypeId,
      orElse: () => {},
    );
    // ✅ FIX: Storage ka asli index '_idx' mein rakho — list newest-first sort
    // hoti hai, isliye sorted index se detail kholne par galat allocation
    // khul/edit/delete ho sakta tha.
    final List<Map<String, dynamic>> allocs = [];
    final rawAllocs = (entry['allocations'] as List?) ?? [];
    for (int ai = 0; ai < rawAllocs.length; ai++) {
      final m = Map<String, dynamic>.from(rawAllocs[ai] as Map);
      m['_idx'] = ai;
      allocs.add(m);
    }
    allocs.sort(
      (a, b) => (b['allocatedOn'] ?? '').toString().compareTo(
        (a['allocatedOn'] ?? '').toString(),
      ),
    );
    if (mounted) {
      setState(() {
        _allocs = allocs;
        _name =
            entry['name']?.toString() ??
            kFeedTypeNames[widget.feedTypeId] ??
            '';
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Get.back(result: _changed);
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: Colors.blue.shade700,
          leading: IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
            ),
            onPressed: () => Get.back(result: _changed),
          ),
          title: Text(
            '🧑 $_name — Farmer Allocations',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _allocs.isEmpty
            ? const Center(child: Text('Koi allocation nahi.'))
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: _allocs.length,
                itemBuilder: (context, i) {
                  final a = _allocs[i];
                  final String date = formatHistoryDateTime(
                    a['allocatedOn']?.toString(),
                  );
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () async {
                      final result = await Get.to(
                        () => FeedAllocationDetailScreen(
                          feedTypeId: widget.feedTypeId,
                          allocIndex: (a['_idx'] as int?) ?? i,
                        ),
                      );
                      if (result == true) {
                        _changed = true;
                        _load();
                      }
                    },
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.blue.shade100),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '🧑 ${a['farmerName'] ?? '-'}',
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                if (a['batchId']?.toString().isNotEmpty ??
                                    false)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      '🏷️ Batch: ${a['batchId']}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.purple.shade700,
                                      ),
                                    ),
                                  ),
                                if (date.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      date,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey.shade500,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Text(
                            '${((a['qty'] as num?) ?? 0).toStringAsFixed(0)} bag',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: Colors.grey.shade500,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🛒 FEED PRIVATE BUYERS LIST SCREEN (per type) — Read-only, koi edit/delete
// nahi (jaisa Gopi ne maanga: "purchase mein bas wahan data dekhe").
// ═══════════════════════════════════════════════════════════════════════════
class FeedPrivateBuyersListScreen extends StatefulWidget {
  final String feedTypeId;
  const FeedPrivateBuyersListScreen({super.key, required this.feedTypeId});

  @override
  State<FeedPrivateBuyersListScreen> createState() =>
      _FeedPrivateBuyersListScreenState();
}

class _FeedPrivateBuyersListScreenState
    extends State<FeedPrivateBuyersListScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _sales = [];
  String _name = '';
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final stock = await ensureFeedStockMigrated();
    final entry = stock.firstWhere(
      (s) => s['id'] == widget.feedTypeId,
      orElse: () => {},
    );
    final sales = List<Map<String, dynamic>>.from(
      ((entry['privateSales'] as List?) ?? []).map(
        (e) => Map<String, dynamic>.from(e as Map),
      ),
    );
    sales.sort(
      (a, b) =>
          (b['date'] ?? '').toString().compareTo((a['date'] ?? '').toString()),
    );
    if (mounted) {
      setState(() {
        _sales = sales;
        _name =
            entry['name']?.toString() ??
            kFeedTypeNames[widget.feedTypeId] ??
            '';
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.blue.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: Text(
          '🛒 $_name — Private Buyers',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _sales.isEmpty
          ? const Center(child: Text('Koi private buyer nahi.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _sales.length,
              itemBuilder: (context, i) {
                final s = _sales[i];
                final double qty = (s['qty'] as num?)?.toDouble() ?? 0.0;
                final double rate = (s['rate'] as num?)?.toDouble() ?? 0.0;
                final double paid =
                    (s['paidAmount'] as num?)?.toDouble() ?? 0.0;
                final double total = qty * rate;
                final double due = (total - paid).clamp(0.0, double.infinity);
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.blue.shade100),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '🛒 ${s['buyerName'] ?? '-'}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          Text(
                            '₹${total.toStringAsFixed(2)}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Colors.blue.shade800,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${qty.toStringAsFixed(0)} bag @ ₹${rate.toStringAsFixed(2)}/bag',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black54,
                        ),
                      ),
                      if ((s['mobile']?.toString() ?? '').isNotEmpty)
                        Text(
                          '📞 ${s['mobile']}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black54,
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: due > 0
                                ? Colors.red.shade50
                                : Colors.green.shade50,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            due > 0
                                ? 'Due: ₹${due.toStringAsFixed(0)}'
                                : '✅ Paid',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: due > 0
                                  ? Colors.red.shade800
                                  : Colors.green.shade800,
                            ),
                          ),
                        ),
                      ),
                      if ((s['addedByName']?.toString() ?? '').isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '👤 ${s['addedByRole'] ?? ''}: ${s['addedByName']}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black54,
                            ),
                          ),
                        ),
                      if ((s['date']?.toString() ?? '').isNotEmpty)
                        Text(
                          '🕒 ${formatHistoryDateTime(s['date'].toString())}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black45,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// ✏️ FEED ALLOCATION DETAIL SCREEN (per type, single farmer record) — Edit/Delete
// ═══════════════════════════════════════════════════════════════════════════
class FeedAllocationDetailScreen extends StatefulWidget {
  final String feedTypeId;
  final int allocIndex;
  const FeedAllocationDetailScreen({
    super.key,
    required this.feedTypeId,
    required this.allocIndex,
  });

  @override
  State<FeedAllocationDetailScreen> createState() =>
      _FeedAllocationDetailScreenState();
}

class _FeedAllocationDetailScreenState
    extends State<FeedAllocationDetailScreen> {
  Map<String, dynamic>? _feedType;
  Map<String, dynamic>? _alloc;
  bool _isEditMode = false;
  bool _isLoading = true;

  // ✅ NEW: allocation date edit
  DateTime _allocDate = DateTime.now();
  DateTime? _origAllocDate;
  bool _dateTouched = false;

  final _nameCtrl = TextEditingController();
  final _qtyCtrl = TextEditingController();
  final _rateCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final stock = await ensureFeedStockMigrated();
    final entry = stock.firstWhere(
      (s) => s['id'] == widget.feedTypeId,
      orElse: () => {},
    );
    final allocs = (entry['allocations'] as List?) ?? [];
    if (widget.allocIndex < allocs.length) {
      final alloc = Map<String, dynamic>.from(allocs[widget.allocIndex] as Map);
      _nameCtrl.text = alloc['farmerName']?.toString() ?? '';
      _qtyCtrl.text = ((alloc['qty'] as num?) ?? 0).toString();
      _rateCtrl.text = ((alloc['rate'] as num?) ?? 0).toString();
      _origAllocDate = parseFlexibleDate(alloc['allocatedOn']?.toString());
      _allocDate = _origAllocDate ?? DateTime.now();
      _dateTouched = false;
      if (mounted) {
        setState(() {
          _feedType = entry;
          _alloc = alloc;
          _isLoading = false;
        });
      }
    } else {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  double _availForEdit() {
    if (_feedType == null || _alloc == null) return 0.0;
    final double remaining = computeFeedRemaining(_feedType!);
    final double currentQty = (_alloc!['qty'] as num?)?.toDouble() ?? 0.0;
    return remaining + currentQty;
  }

  Future<void> _save() async {
    final double qty = double.tryParse(_qtyCtrl.text) ?? 0.0;
    if (qty <= 0) {
      Get.snackbar(
        'Error',
        'Sahi quantity daalein',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    if (qty > _availForEdit()) {
      Get.snackbar(
        'Error',
        'Sirf ${_availForEdit().toStringAsFixed(0)} bag available hai',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    List<Map<String, dynamic>> stock = await ensureFeedStockMigrated();
    final idx = stock.indexWhere((s) => s['id'] == widget.feedTypeId);
    if (idx == -1) return;
    final allocs = (stock[idx]['allocations'] as List?) ?? [];
    if (widget.allocIndex >= allocs.length) return;

    final Map target = allocs[widget.allocIndex] as Map;
    final String oldAllocatedOn = target['allocatedOn']?.toString() ?? '';
    final String newAllocatedOn = _dateTouched
        ? mergePickedDate(_allocDate, _origAllocDate).toIso8601String()
        : oldAllocatedOn;

    // Ek hi saath (same groupId) allocate hue baaki feed types — date badli
    // to wo bhi saath badlenge (batch mein wo ek hi entry hai).
    final String groupId = target['groupId']?.toString() ?? '';
    final String farmerId = target['farmerId']?.toString() ?? '';
    final List<List<int>> peers = []; // [typeIdx, allocIdx]
    if (_dateTouched) {
      for (int ti = 0; ti < stock.length; ti++) {
        final list = (stock[ti]['allocations'] as List?) ?? [];
        for (int ai = 0; ai < list.length; ai++) {
          if (ti == idx && ai == widget.allocIndex) continue;
          final Map a = list[ai] as Map;
          final bool same = groupId.isNotEmpty
              ? a['groupId']?.toString() == groupId
              : (farmerId.isNotEmpty &&
                    oldAllocatedOn.isNotEmpty &&
                    a['farmerId']?.toString() == farmerId &&
                    (a['allocatedOn']?.toString() ?? '') == oldAllocatedOn);
          if (same) peers.add([ti, ai]);
        }
      }
    }

    // ✅ Date-wise stock check (is allocation + saath ke peers)
    final List<String> shortLines = [];
    {
      final Map<String, dynamic> selfNew = Map<String, dynamic>.from(target);
      selfNew['qty'] = qty;
      selfNew['allocatedOn'] = newAllocatedOn;
      final before = findStockShortage(buildFeedEvents(stock[idx]));
      final after = findStockShortage(
        buildFeedEvents(
          stock[idx],
          replaceAllocIndex: widget.allocIndex,
          newAlloc: selfNew,
        ),
      );
      if (isWorseShortage(before, after)) {
        shortLines.add(
          '${kFeedTypeNames[widget.feedTypeId] ?? widget.feedTypeId}: ${formatDMY(after!.date)} ko ${after.shortage.toStringAsFixed(0)} bag kam padega — us din tak itna maal aaya hi nahi tha.',
        );
      }
      for (final pr in peers) {
        final entry = stock[pr[0]];
        final Map orig = (entry['allocations'] as List)[pr[1]] as Map;
        final Map<String, dynamic> peerNew = Map<String, dynamic>.from(orig);
        peerNew['allocatedOn'] = newAllocatedOn;
        final b = findStockShortage(buildFeedEvents(entry));
        final a = findStockShortage(
          buildFeedEvents(entry, replaceAllocIndex: pr[1], newAlloc: peerNew),
        );
        if (isWorseShortage(b, a)) {
          shortLines.add(
            '${kFeedTypeNames[entry['id']] ?? entry['id']}: ${formatDMY(a!.date)} ko ${a.shortage.toStringAsFixed(0)} bag kam padega — us din tak itna maal aaya hi nahi tha.',
          );
        }
      }
    }
    if (shortLines.isNotEmpty) {
      if (!mounted) return;
      final bool goAhead = await confirmStockShortage(
        context: context,
        lines: shortLines,
      );
      if (!goAhead) return;
    }

    target['farmerName'] = _nameCtrl.text.trim();
    target['qty'] = qty;
    target['rate'] = double.tryParse(_rateCtrl.text) ?? 0.0;
    if (_dateTouched) {
      target['allocatedOn'] = newAllocatedOn;
      for (final pr in peers) {
        final Map a = (stock[pr[0]]['allocations'] as List)[pr[1]] as Map;
        a['allocatedOn'] = newAllocatedOn;
      }
    }
    stock[idx]['allocations'] = allocs;
    await CompanyStore.instance.saveJsonList('feedStockList', stock);

    // ✅ Date badli aur farmer ke batch se linked hai → batch ki us din ki
    // feed entry (source = feedAllocation) ki date bhi sync karo.
    final String batchId = target['batchId']?.toString() ?? '';
    if (_dateTouched && batchId.isNotEmpty && oldAllocatedOn.isNotEmpty) {
      try {
        final farmers = await CompanyStore.instance.getJsonList(
          'companyFarmers',
        );
        bool farmersChanged = false;
        for (final f in farmers) {
          final bl = f['batches'];
          if (bl is! List) continue;
          for (final b in bl) {
            if (b is! Map || b['batchId']?.toString() != batchId) continue;
            final de = b['dailyEntries'];
            if (de is! List) continue;
            for (final e in de) {
              if (e is Map &&
                  e['source'] == 'feedAllocation' &&
                  e['timestamp']?.toString() == oldAllocatedOn) {
                e['date'] = formatDateForBatch(newAllocatedOn);
                e['timestamp'] = newAllocatedOn;
                farmersChanged = true;
              }
            }
          }
        }
        if (farmersChanged) {
          await CompanyStore.instance.saveJsonList('companyFarmers', farmers);
        }
      } catch (e) {
        debugPrint('Feed batch entry date sync fail: $e');
      }
    }
    if (!mounted) return;
    Get.back(result: true);
    Get.snackbar(
      'Updated ✅',
      'Allocation update ho gayi',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
  }

  Future<void> _delete() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Karein?'),
        content: const Text(
          'Ye allocation delete karna chahte hain? Ye undo nahi hoga.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('No'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Yes, Delete',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    List<Map<String, dynamic>> stock = await CompanyStore.instance.getJsonList(
      'feedStockList',
    );
    final idx = stock.indexWhere((s) => s['id'] == widget.feedTypeId);
    if (idx == -1) return;
    final allocs = (stock[idx]['allocations'] as List?) ?? [];
    if (widget.allocIndex < allocs.length) {
      allocs.removeAt(widget.allocIndex);
    }
    stock[idx]['allocations'] = allocs;
    await CompanyStore.instance.saveJsonList('feedStockList', stock);
    if (!mounted) return;
    Get.back(result: true);
    Get.snackbar(
      'Deleted ✅',
      'Allocation delete ho gayi',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_alloc == null) {
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_rounded),
            onPressed: () => Get.back(),
          ),
        ),
        body: const Center(child: Text('Allocation nahi mila.')),
      );
    }

    final double qty = double.tryParse(_qtyCtrl.text) ?? 0.0;
    final double rate = double.tryParse(_rateCtrl.text) ?? 0.0;
    final double avgCost =
        (_feedType!['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
    final double cost = qty * avgCost;
    final double billing = qty * rate;
    final double profit = billing - cost;
    final String feedName =
        _feedType!['name']?.toString() ??
        kFeedTypeNames[widget.feedTypeId] ??
        '';

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.blue.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: Text(
          _isEditMode ? 'Edit Allocation' : 'Farmer Allocation',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        actions: [
          PermissionGate(
            moduleId: 'feedAllocation',
            action: 'edit',
            child: IconButton(
              icon: Icon(
                _isEditMode ? Icons.close_rounded : Icons.edit_rounded,
                color: Colors.white,
              ),
              onPressed: () => setState(() => _isEditMode = !_isEditMode),
            ),
          ),
          PermissionGate(
            moduleId: 'feedAllocation',
            action: 'delete',
            child: IconButton(
              icon: const Icon(Icons.delete_rounded, color: Colors.white),
              onPressed: _delete,
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.blue.shade100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '🌾 $feedName',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.blue.shade900,
                ),
              ),
            ),
            if (_alloc!['batchId']?.toString().isNotEmpty ?? false) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.purple.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.purple.shade200),
                ),
                child: Text(
                  '🏷️ Batch: ${_alloc!['batchId']}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.purple.shade800,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            // ✅ NEW: Allocation Date (edit mode mein badal sakte hain)
            buildDatePickerField(
              context: context,
              selectedDate: _allocDate,
              label: 'Allocation Date',
              enabled: _isEditMode,
              onChanged: (d) => setState(() {
                _allocDate = d;
                _dateTouched = true;
              }),
            ),
            if (_isEditMode && _dateTouched && _feedType != null)
              Builder(
                builder: (_) {
                  final Map<String, dynamic> selfNew =
                      Map<String, dynamic>.from(_alloc!);
                  selfNew['qty'] = qty;
                  selfNew['allocatedOn'] = mergePickedDate(
                    _allocDate,
                    _origAllocDate,
                  ).toIso8601String();
                  final before = findStockShortage(buildFeedEvents(_feedType!));
                  final after = findStockShortage(
                    buildFeedEvents(
                      _feedType!,
                      replaceAllocIndex: widget.allocIndex,
                      newAlloc: selfNew,
                    ),
                  );
                  if (!isWorseShortage(before, after)) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '⛔ ${formatDMY(after!.date)} ko ${after.shortage.toStringAsFixed(0)} bag kam padega — us din tak itna maal aaya hi nahi tha!',
                      style: TextStyle(
                        color: Colors.red.shade800,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  );
                },
              ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameCtrl,
              enabled: _isEditMode,
              decoration: InputDecoration(
                labelText: 'Farmer Ka Naam',
                prefixIcon: const Icon(Icons.person_rounded),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _qtyCtrl,
                    enabled: _isEditMode,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: 'Quantity (Bag)',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _rateCtrl,
                    enabled: _isEditMode,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: 'Billing Rate (₹/Bag)',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Purchase Cost'),
                      Text(
                        '₹${cost.toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Billing/Sale Value'),
                      Text(
                        '₹${billing.toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const Divider(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        '📈 Margin / Profit',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      Text(
                        '₹${profit.toStringAsFixed(2)}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: profit >= 0
                              ? Colors.blue.shade800
                              : Colors.orange.shade800,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (_alloc!['allocatedByName'] != null &&
                (_alloc!['allocatedByName'] as String).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '👤 ${_alloc!['allocatedByRole'] ?? ''}: ${_alloc!['allocatedByName']}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ),
            if (_alloc!['allocatedOn'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '🕒 ${formatHistoryDateTime(_alloc!['allocatedOn']?.toString())}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ),
            if (_isEditMode) ...[
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: PurchaseExpenseScreen.primaryGreen,
                  ),
                  child: const Text(
                    'Save Changes',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 📋 CATEGORY HISTORY SCREEN (Feed, Medicine, Labour, Other ke liye)
// ═══════════════════════════════════════════════════════════════════════════
class CategoryHistoryScreen extends StatefulWidget {
  final String title;
  final String emoji;
  final Color themeColor;
  final String historyPrefsKey;
  final String dateKey;
  final Future<void> Function() onAddTap;
  final String addButtonLabel;
  final String emptyMessage;
  final bool canAdd; // ✅ EDIT 3: added
  final Widget Function(BuildContext context, Map<String, dynamic> entry)
  itemBuilder;
  final List<Widget> Function(Map<String, dynamic> entry)? actionsBuilder;

  const CategoryHistoryScreen({
    super.key,
    required this.title,
    required this.emoji,
    required this.themeColor,
    required this.historyPrefsKey,
    required this.dateKey,
    required this.onAddTap,
    required this.addButtonLabel,
    required this.emptyMessage,
    required this.itemBuilder,
    this.canAdd = true, // ✅ EDIT 3: default true
    this.actionsBuilder,
  });

  @override
  State<CategoryHistoryScreen> createState() => _CategoryHistoryScreenState();
}

class _CategoryHistoryScreenState extends State<CategoryHistoryScreen>
    with CloudSyncMixin {
  List<dynamic> _entries = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _loadHistory();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _loadHistory() async {
    setState(() => _isLoading = true);
    final String? jsonStr = await CompanyStore.instance.getString(
      widget.historyPrefsKey,
    );
    if (jsonStr != null) {
      try {
        _entries = json.decode(jsonStr);
      } catch (_) {}
    }
    if (mounted) setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: widget.themeColor,
        title: Text(widget.title),
      ),
      body: Column(
        children: [
          if (widget.canAdd) // ✅ EDIT 3: conditionally show button
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: () async {
                    await widget.onAddTap();
                    _loadHistory();
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: widget.themeColor,
                  ),
                  icon: const Icon(Icons.add, color: Colors.white),
                  label: Text(
                    widget.addButtonLabel,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _entries.length,
                    itemBuilder: (context, index) {
                      final entry = Map<String, dynamic>.from(_entries[index]);
                      return Column(
                        children: [
                          widget.itemBuilder(context, entry),
                          if (widget.actionsBuilder != null) ...[
                            Row(children: widget.actionsBuilder!(entry)),
                            const SizedBox(height: 10),
                          ],
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🧾 HELPERS
// ═══════════════════════════════════════════════════════════════════════════
String formatHistoryDateTime(String? isoStr) {
  if (isoStr == null) return '-';
  try {
    DateTime dt = DateTime.parse(isoStr);
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}, ${dt.hour}:${dt.minute}';
  } catch (_) {
    return '-';
  }
}

Widget historyEntryCard({
  required String title,
  required String subtitle,
  required String amountLabel,
  required Map<String, dynamic> entry,
  required String dateKey,
  required Color color,
}) {
  String addedByLabel = (entry['addedByName'] ?? '').toString();
  String dateTimeLabel = formatHistoryDateTime(entry[dateKey]?.toString());

  return Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: color.withOpacity(0.25)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: color,
                ),
              ),
            ),
            Text(
              amountLabel,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          subtitle,
          style: const TextStyle(fontSize: 12, color: Colors.black54),
        ),
        const SizedBox(height: 10),
        Divider(height: 1, color: color.withOpacity(0.12)),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '👤 $addedByLabel',
              style: const TextStyle(fontSize: 11, color: Colors.black54),
            ),
            Text(
              '🕒 $dateTimeLabel',
              style: const TextStyle(fontSize: 11, color: Colors.black54),
            ),
          ],
        ),
      ],
    ),
  );
}

class _PurchaseCategoryCard extends StatelessWidget {
  final String emoji, label, subtitle, badgeText;
  final Color bgColor, borderColor, iconBg, textColor;
  final VoidCallback onTap;

  const _PurchaseCategoryCard({
    required this.emoji,
    required this.label,
    required this.subtitle,
    required this.bgColor,
    required this.borderColor,
    required this.iconBg,
    required this.textColor,
    required this.badgeText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: borderColor, width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Center(
                child: Text(emoji, style: const TextStyle(fontSize: 26)),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: textColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(fontSize: 10, color: textColor.withOpacity(0.7)),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                badgeText,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: textColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 UNIT CONVERSION HELPERS
// ═══════════════════════════════════════════════════════════════════════════

// Base unit groups — sirf liquid units convertible hain
const Map<String, double> _unitToMl = {'ml': 1.0, 'liter': 1000.0};
const Map<String, double> _unitToGram = {'gram': 1.0, 'kg': 1000.0};

/// kisi bhi qty ko base unit mein convert karo
/// Returns null if conversion not possible (different groups)
double? convertToBase(double qty, String fromUnit, String baseUnit) {
  final String f = fromUnit.toLowerCase().trim();
  final String b = baseUnit.toLowerCase().trim();
  if (f == b) return qty;

  // Liquid group
  if (_unitToMl.containsKey(f) && _unitToMl.containsKey(b)) {
    final double inMl = qty * _unitToMl[f]!;
    return inMl / _unitToMl[b]!;
  }
  // Weight group
  if (_unitToGram.containsKey(f) && _unitToGram.containsKey(b)) {
    final double inGram = qty * _unitToGram[f]!;
    return inGram / _unitToGram[b]!;
  }
  // packet / dabba — no conversion possible
  return null;
}

/// Base unit se display unit mein convert karo
double? convertFromBase(double qtyInBase, String baseUnit, String toUnit) {
  return convertToBase(qtyInBase, baseUnit, toUnit);
}

/// Available unit options list
const List<String> kMedicineUnits = [
  'ml',
  'liter',
  'gram',
  'kg',
  'packet',
  'dabba',
];

/// Units jo ek doosre mein convert ho sakti hain
bool canConvert(String unit1, String unit2) {
  final String u1 = unit1.toLowerCase().trim();
  final String u2 = unit2.toLowerCase().trim();
  if (u1 == u2) return true;
  if (_unitToMl.containsKey(u1) && _unitToMl.containsKey(u2)) return true;
  if (_unitToGram.containsKey(u1) && _unitToGram.containsKey(u2)) return true;
  return false;
}

/// Rs/base → Rs/target  e.g. Rs2000/liter → Rs2/ml  (DIVIDE)
double? pricePerUnit(double pricePerBase, String base, String target) {
  final b = base.toLowerCase().trim(), t = target.toLowerCase().trim();
  if (b == t) return pricePerBase;
  if (_unitToMl.containsKey(b) && _unitToMl.containsKey(t))
    return pricePerBase * _unitToMl[t]! / _unitToMl[b]!;
  if (_unitToGram.containsKey(b) && _unitToGram.containsKey(t))
    return pricePerBase * _unitToGram[t]! / _unitToGram[b]!;
  return null;
}

/// Rs/target → Rs/base  e.g. Rs2/ml → Rs2000/liter
double? priceToBase(double pricePerTarget, String target, String base) =>
    pricePerUnit(pricePerTarget, target, base);

// ═══════════════════════════════════════════════════════════════════════════
// 💊 SHARED MEDICINE PURCHASE LOGIC
// Ye 2 functions hi "Naya Medicine Add Karo" aur "Add Stock" dono jagah se
// use hote hain — taaki dono jagah SAME rule follow ho (koi mismatch na ho).
// ═══════════════════════════════════════════════════════════════════════════

/// Ek medicine ka abhi "bacha hua" (remaining) base qty nikalta hai:
/// total purchase − farmer allocations − private sales
Future<double> computeMedicineRemainingBaseQty(Map<String, dynamic> med) async {
  final String mId = med['id']?.toString() ?? '';
  final double totalBase = (med['totalBaseQty'] as num?)?.toDouble() ?? 0.0;

  double allocBase = 0;
  for (final a in (med['allocations'] as List<dynamic>? ?? [])) {
    allocBase +=
        (a['qtyInBaseUnit'] as num?)?.toDouble() ??
        (a['qty'] as num?)?.toDouble() ??
        0.0;
  }

  double soldBase = 0;
  final String? salesJson = await CompanyStore.instance.getString(
    'medicineSalesHistory',
  );
  if (salesJson != null) {
    try {
      final List<dynamic> rawSales = json.decode(salesJson);
      for (final sale in rawSales) {
        final List<dynamic> items = sale['items'] as List<dynamic>? ?? [];
        for (final item in items) {
          if (item['medicineId']?.toString() != mId) continue;
          soldBase +=
              (item['qtyInBaseUnit'] as num?)?.toDouble() ??
              (item['qty'] as num?)?.toDouble() ??
              0.0;
        }
      }
    } catch (_) {}
  }

  return (totalBase - allocBase - soldBase).clamp(0.0, double.infinity);
}

/// Medicine purchase add karo (naya lot ho ya purane mein aur stock jode).
///
/// RULE (Gopi ke confirm kiye hue anusaar):
/// - Agar ye medicine PEHLI BAAR add ho rahi hai → seedha naya record banega
///   (avg cost / farmer rate = isi purchase ke values, kyunki bacha hua = 0).
/// - Agar SAME NAAM ki medicine PEHLE SE hai → purane "BACHE HUE" stock ka
///   cost/rate aur is naye purchase ka cost/rate — dono ko unki quantity ke
///   weight se AVERAGE kiya jayega (na ki ab tak total kharide hue ke hisaab se).
Future<void> addOrUpdateMedicinePurchase({
  required String name,
  required double qty,
  required String unit,
  required double actualPrice,
  required double farmerPrice,
  String nickName = '',
  String addedByName = '',
  String addedByRole = '',
  DateTime? purchaseDate, // ✅ NEW
}) async {
  final DateTime effectiveDate = purchaseDate ?? DateTime.now(); // ✅ NEW
  final String? stockJson = await CompanyStore.instance.getString(
    'medicineStockList',
  );
  List<dynamic> all = [];
  if (stockJson != null) {
    try {
      all = json.decode(stockJson);
    } catch (_) {}
  }

  final int idx = all.indexWhere(
    (m) =>
        m['name']?.toString().toLowerCase().trim() == name.toLowerCase().trim(),
  );

  final String newHistId = DateTime.now().millisecondsSinceEpoch.toString();

  if (idx == -1) {
    // ── PEHLI BAAR — naya medicine lot banao ──
    final double qtyBase = qty; // base unit = jo unit select kiya
    final double perBaseActual = qtyBase > 0 ? actualPrice / qtyBase : 0;
    final double perBaseFarmer = qtyBase > 0 ? farmerPrice / qtyBase : 0;

    final Map<String, dynamic> newMed = {
      'id': newHistId,
      'name': name,
      'nickName': nickName,
      'unit': unit,
      'totalBaseQty': qtyBase,
      'weightedAvgCost': perBaseActual,
      'currentFarmerRate': perBaseFarmer,
      'addedByName': addedByName,
      'addedByRole': addedByRole,
      'createdOn': DateTime.now().toIso8601String(),
      'allocations': [],
      'purchaseHistory': [
        {
          'id': newHistId,
          'qty': qty,
          'unit': unit,
          'qtyInBaseUnit': qtyBase,
          'actualPrice': actualPrice,
          'farmerPrice': farmerPrice,
          'perBaseActualCost': perBaseActual,
          'perBaseFarmerRate': perBaseFarmer,
          'date': effectiveDate.toIso8601String(), // ✅ NEW: use selected date
          'addedByName': addedByName,
          'addedByRole': addedByRole,
        },
      ],
    };
    all.insert(0, newMed);
  } else {
    // ── SAME medicine pehle se hai — bache hue stock ke saath average karo ──
    final Map<String, dynamic> med = Map<String, dynamic>.from(all[idx] as Map);
    final String baseUnit = med['unit']?.toString() ?? unit;

    final double remainingBase = await computeMedicineRemainingBaseQty(med);
    final double oldAvgCost =
        (med['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
    final double oldFarmerRate =
        (med['currentFarmerRate'] as num?)?.toDouble() ?? 0.0;
    final double oldTotalBase =
        (med['totalBaseQty'] as num?)?.toDouble() ?? 0.0;

    final double qtyBase = convertToBase(qty, unit, baseUnit) ?? qty;
    final double perBaseActual = qtyBase > 0 ? actualPrice / qtyBase : 0;
    final double perBaseFarmer = qtyBase > 0 ? farmerPrice / qtyBase : 0;

    final double newRemainingTotal = remainingBase + qtyBase;
    final double newAvgCost = newRemainingTotal > 0
        ? ((remainingBase * oldAvgCost) + (qtyBase * perBaseActual)) /
              newRemainingTotal
        : perBaseActual;
    final double newFarmerRate = newRemainingTotal > 0
        ? ((remainingBase * oldFarmerRate) + (qtyBase * perBaseFarmer)) /
              newRemainingTotal
        : perBaseFarmer;

    med['totalBaseQty'] = oldTotalBase + qtyBase; // record ke liye cumulative
    med['weightedAvgCost'] = newAvgCost; // bache hue ke hisaab se average
    med['currentFarmerRate'] = newFarmerRate; // bache hue ke hisaab se average

    final List<dynamic> hist = med['purchaseHistory'] as List<dynamic>? ?? [];
    hist.add({
      'id': newHistId,
      'qty': qty,
      'unit': unit,
      'qtyInBaseUnit': qtyBase,
      'actualPrice': actualPrice,
      'farmerPrice': farmerPrice,
      'perBaseActualCost': perBaseActual,
      'perBaseFarmerRate': perBaseFarmer,
      'date': effectiveDate.toIso8601String(), // ✅ NEW: use selected date
      'addedByName': addedByName,
      'addedByRole': addedByRole,
    });
    med['purchaseHistory'] = hist;

    all[idx] = med;
  }

  await CompanyStore.instance.setString('medicineStockList', json.encode(all));
  // NAYA CODE: Activity Logger
  ActivityLogger.log(
    actionType: 'ADD',
    module: 'Medicine',
    message: 'Medicine "$name" kharidi gayi: $qty $unit @ ₹$actualPrice',
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 MEDICINE HISTORY SCREEN — Running lot per medicine type
// ═══════════════════════════════════════════════════════════════════════════
class MedicineHistoryScreen extends StatefulWidget {
  final Future<void> Function() onMedicineTap;
  const MedicineHistoryScreen({super.key, required this.onMedicineTap});

  @override
  State<MedicineHistoryScreen> createState() => _MedicineHistoryScreenState();
}

class _MedicineHistoryScreenState extends State<MedicineHistoryScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _medicines = [];
  Map<String, double> _soldBaseQty = {};
  Map<String, double> _availBaseQty = {}; // mId → available base qty
  // mId → list of {buyerName, qty, unit, saleId, mobile, date}
  Map<String, List<Map<String, dynamic>>> _privateSalesByMed = {};
  bool _isLoading = true;
  // ✅ EDIT 6: permission flags
  bool _canAddPurchase = false;
  bool _canAllocate = false;

  @override
  void initState() {
    super.initState();
    _loadData();
    _loadPermissions();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _loadData();
    _loadPermissions(); // ✅ FIX — permission live-refresh
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _loadPermissions() async {
    final addPerm = await PermissionService.can('medicinePurchaseEntry', 'add');
    final allocPerm = await PermissionService.can('medicineAllocation2', 'add');
    if (!mounted) return;
    setState(() {
      _canAddPurchase = addPerm;
      _canAllocate = allocPerm;
    });
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    // 1. Medicine stock
    final String? stockJson = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    List<Map<String, dynamic>> meds = [];
    if (stockJson != null) {
      try {
        final List<dynamic> raw = json.decode(stockJson);
        meds = raw.map((e) => Map<String, dynamic>.from(e)).toList();
      } catch (_) {}
    }

    // 2. Private sales — sold qty per medicine + buyer-wise breakdown
    final String? salesJson = await CompanyStore.instance.getString(
      'medicineSalesHistory',
    );
    Map<String, double> soldMap = {};
    Map<String, List<Map<String, dynamic>>> privateSalesMap = {};
    if (salesJson != null) {
      try {
        final List<dynamic> rawSales = json.decode(salesJson);
        for (final sale in rawSales) {
          final List<dynamic> items = sale['items'] as List<dynamic>? ?? [];
          for (final item in items) {
            final String mId = item['medicineId']?.toString() ?? '';
            if (mId.isEmpty) continue;
            final double qBase =
                (item['qtyInBaseUnit'] as num?)?.toDouble() ??
                (item['qty'] as num?)?.toDouble() ??
                0.0;
            soldMap[mId] = (soldMap[mId] ?? 0.0) + qBase;

            (privateSalesMap[mId] ??= []).add({
              'saleId': sale['id']?.toString() ?? '',
              'buyerName': sale['buyerName']?.toString() ?? '-',
              'mobile': sale['mobile']?.toString() ?? '',
              'qty': (item['qty'] as num?)?.toDouble() ?? 0.0,
              'unit':
                  item['saleUnit']?.toString() ??
                  item['unit']?.toString() ??
                  '',
              'date': sale['date']?.toString() ?? '',
            });
          }
        }
      } catch (_) {}
    }

    // 3. Available = total − allocated − sold
    Map<String, double> availMap = {};
    for (final med in meds) {
      final String mId = med['id']?.toString() ?? '';
      if (mId.isEmpty) continue;
      final double total = (med['totalBaseQty'] as num?)?.toDouble() ?? 0.0;
      double allocBase = 0;
      for (final a in (med['allocations'] as List<dynamic>? ?? [])) {
        allocBase +=
            (a['qtyInBaseUnit'] as num?)?.toDouble() ??
            (a['qty'] as num?)?.toDouble() ??
            0.0;
      }
      availMap[mId] = (total - allocBase - (soldMap[mId] ?? 0.0)).clamp(
        0.0,
        double.infinity,
      );
    }

    if (mounted) {
      setState(() {
        _medicines = meds;
        _soldBaseQty = soldMap;
        _availBaseQty = availMap;
        _privateSalesByMed = privateSalesMap;
        _isLoading = false;
      });
    }
  }

  /// Farmer allocations ka total base qty
  double _allocatedBaseQty(Map<String, dynamic> med) {
    final allocs = List<Map<String, dynamic>>.from(
      (med['allocations'] as List<dynamic>?)?.map(
            (e) => Map<String, dynamic>.from(e as Map),
          ) ??
          [],
    );
    double total = 0;
    for (final a in allocs) {
      total +=
          (a['qtyInBaseUnit'] as num?)?.toDouble() ??
          (a['qty'] as num?)?.toDouble() ??
          0.0;
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    // ✅ FIX — 'medicinePurchase' ke 'view' se gated, aur canNested() ke
    // through grandparent 'purchaseExpense' bhi automatically cascade
    // hota hai.
    return PermissionScreenGate(
      moduleId: 'medicinePurchase',
      action: 'view',
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: Colors.teal.shade700,
          leading: IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
            ),
            onPressed: () => Get.back(),
          ),
          title: const Row(
            children: [
              Text('💊', style: TextStyle(fontSize: 18)),
              SizedBox(width: 8),
              Text(
                'Medicine Purchase',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        body: Column(
          children: [
            PermissionGate(
              moduleId: 'medicinePurchaseEntry',
              action: 'add',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      await widget.onMedicineTap();
                      _loadData();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.teal.shade700,
                    ),
                    icon: const Icon(Icons.add, color: Colors.white),
                    label: const Text(
                      'Naya Medicine Add Karo',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
            // ── Allocate to Farmer button ──
            PermissionGate(
              moduleId: 'medicineAllocation2',
              action: 'add',
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    onPressed: _medicines.isEmpty
                        ? null
                        : () async {
                            await Get.to(
                              () => AllocateMedicineToFarmerScreen(
                                medicines: _medicines,
                                availBaseQty: _availBaseQty,
                              ),
                            );
                            _loadData();
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange.shade700,
                      disabledBackgroundColor: Colors.grey.shade300,
                    ),
                    icon: const Icon(
                      Icons.person_add_rounded,
                      color: Colors.white,
                    ),
                    label: const Text(
                      'Allocate to Farmer',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : _medicines.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text('💊', style: TextStyle(fontSize: 52)),
                          const SizedBox(height: 12),
                          Text(
                            'Koi medicine record nahi.',
                            style: TextStyle(
                              color: Colors.grey.shade600,
                              fontSize: 14,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: _medicines.length,
                      itemBuilder: (ctx, index) {
                        final med = _medicines[index];
                        final String mId = med['id']?.toString() ?? '';
                        return _MedicineRunningLotCard(
                          med: med,
                          soldBaseQty: _soldBaseQty[mId] ?? 0.0,
                          allocatedBaseQty: _allocatedBaseQty(med),
                          privateSales: _privateSalesByMed[mId] ?? const [],
                          onRefresh: _loadData,
                        );
                      },
                    ),
            ),
          ],
        ),
      ), // Scaffold
    ); // PermissionScreenGate
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 MEDICINE RUNNING LOT CARD
// ═══════════════════════════════════════════════════════════════════════════
class _MedicineRunningLotCard extends StatelessWidget {
  final Map<String, dynamic> med;
  final double soldBaseQty;
  final double allocatedBaseQty;
  final List<Map<String, dynamic>> privateSales;
  final VoidCallback onRefresh;

  const _MedicineRunningLotCard({
    required this.med,
    required this.soldBaseQty,
    required this.allocatedBaseQty,
    this.privateSales = const [],
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final String mId = med['id']?.toString() ?? '';
    final String name = med['name']?.toString() ?? '-';
    final String nickName = med['nickName']?.toString() ?? '';
    final String unit = med['unit']?.toString() ?? '';
    final double totalBaseQty =
        (med['totalBaseQty'] as num?)?.toDouble() ?? 0.0;
    final double weightedAvgCost =
        (med['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
    final double currentFarmerRate =
        (med['currentFarmerRate'] as num?)?.toDouble() ?? 0.0;
    final double leftBaseQty = (totalBaseQty - allocatedBaseQty - soldBaseQty)
        .clamp(0.0, double.infinity);
    final bool anyLeft = leftBaseQty > 0;

    final List<Map<String, dynamic>> purchaseHistory =
        List<Map<String, dynamic>>.from(
          (med['purchaseHistory'] as List<dynamic>?)?.map(
                (e) => Map<String, dynamic>.from(e as Map),
              ) ??
              [],
        );
    final List<Map<String, dynamic>> allocs = List<Map<String, dynamic>>.from(
      (med['allocations'] as List<dynamic>?)?.map(
            (e) => Map<String, dynamic>.from(e as Map),
          ) ??
          [],
    );

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.teal.shade200, width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── HEADER ──
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.teal.shade50,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(14),
                topRight: Radius.circular(14),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '💊 $name',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              color: Colors.teal.shade900,
                            ),
                          ),
                          if (nickName.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.teal.shade100,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '"$nickName"',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.teal.shade800,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Total Kharida: ${totalBaseQty.toStringAsFixed(2)} $unit',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black54,
                        ),
                      ),
                      Text(
                        'Bacha: ${leftBaseQty.toStringAsFixed(2)} $unit',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: anyLeft ? Colors.green.shade700 : Colors.grey,
                        ),
                      ),
                      if (weightedAvgCost > 0)
                        Text(
                          'Avg Cost: ₹${weightedAvgCost.toStringAsFixed(2)} / $unit',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      if (currentFarmerRate > 0)
                        Text(
                          'Farmer Rate: ₹${currentFarmerRate.toStringAsFixed(2)} / $unit',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.teal.shade700,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
                // Add + Delete lot buttons
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Add more stock
                    PermissionGate(
                      moduleId: 'medicinePurchase',
                      action: 'add',
                      child: GestureDetector(
                        onTap: () async {
                          await _showAddMoreStockDialog(context, med);
                          onRefresh();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.teal.shade700,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.add, color: Colors.white, size: 14),
                              SizedBox(width: 4),
                              Text(
                                'Add',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Delete entire lot
                    PermissionGate(
                      moduleId: 'medicinePurchase',
                      action: 'delete',
                      child: GestureDetector(
                        onTap: () async {
                          final bool? confirm = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Pura Lot Delete Karein?'),
                              content: Text(
                                'Kya aap "$name" ka poora lot delete karna '
                                'chahte hain?\n\n'
                                '⚠️ Isse is medicine ki saari purchase '
                                'history aur allocations bhi delete ho '
                                'jayenge. Yeh permanent hai.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('Cancel'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  style: TextButton.styleFrom(
                                    foregroundColor: Colors.red,
                                  ),
                                  child: const Text('Yes, Delete Lot'),
                                ),
                              ],
                            ),
                          );
                          if (confirm != true) return;
                          final String? sj = await CompanyStore.instance
                              .getString('medicineStockList');
                          if (sj == null) return;
                          List<dynamic> all = json.decode(sj);
                          all.removeWhere((m) => m['id']?.toString() == mId);
                          await CompanyStore.instance.setString(
                            'medicineStockList',
                            json.encode(all),
                          );
                          Get.snackbar(
                            'Deleted 🗑️',
                            '"$name" lot delete ho gaya',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          onRefresh();
                        },
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.red.shade300),
                          ),
                          child: Icon(
                            Icons.delete_rounded,
                            color: Colors.red.shade700,
                            size: 16,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // ── PURCHASE HISTORY BUTTON ──
          if (purchaseHistory.isNotEmpty)
            InkWell(
              onTap: () => Get.to(
                () => MedicinePurchaseHistoryScreen(
                  medicineId: mId,
                  medicineName: name,
                  unit: unit,
                ),
              ),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.teal.shade200),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.history_rounded,
                          size: 15,
                          color: Colors.teal.shade700,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Purchase History (${purchaseHistory.length} baar kharida)',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.teal.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: Colors.teal.shade700,
                    ),
                  ],
                ),
              ),
            ),

          // ── FARMER ALLOCATIONS BUTTON ──
          if (allocs.isNotEmpty)
            InkWell(
              onTap: () async {
                final result = await Get.to(
                  () => MedicineFarmerAllocationsListScreen(
                    medicineId: mId,
                    medicineName: name,
                    unit: unit,
                  ),
                );
                if (result == true) onRefresh();
              },
              child: Container(
                margin: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.teal.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.teal.shade200),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.people_alt_rounded,
                          size: 15,
                          color: Colors.teal.shade700,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Farmer Allocations (${allocs.length})',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.teal.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: Colors.teal.shade700,
                    ),
                  ],
                ),
              ),
            ),

          // ── PRIVATE BUYERS BUTTON (medicine sold directly, not via farmer) ──
          if (privateSales.isNotEmpty)
            InkWell(
              onTap: () => Get.to(
                () => MedicinePrivateBuyersListScreen(
                  medicineId: mId,
                  medicineName: name,
                  unit: unit,
                ),
              ),
              child: Container(
                margin: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.blue.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.blue.shade200),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.shopping_cart_rounded,
                          size: 15,
                          color: Colors.blue.shade700,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Private Buyers (${privateSales.length})',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.blue.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: Colors.blue.shade700,
                    ),
                  ],
                ),
              ),
            ),

          // ── Stock status indicator (no per-lot allocate button) ──
          if (!anyLeft)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Text(
                  '✅ Fully Used / Sold',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: 14),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🧑 FARMER ALLOCATIONS — LIST SCREEN (medicine ke saare farmer allocation)
// Tap on any farmer -> MedicineAllocationDetailScreen (edit/delete already hai)
// ═══════════════════════════════════════════════════════════════════════════
class MedicineFarmerAllocationsListScreen extends StatefulWidget {
  final String medicineId;
  final String medicineName;
  final String unit;

  const MedicineFarmerAllocationsListScreen({
    super.key,
    required this.medicineId,
    required this.medicineName,
    required this.unit,
  });

  @override
  State<MedicineFarmerAllocationsListScreen> createState() =>
      _MedicineFarmerAllocationsListScreenState();
}

class _MedicineFarmerAllocationsListScreenState
    extends State<MedicineFarmerAllocationsListScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _allocs = [];
  bool _isLoading = true;
  bool _changed = false; // detail screen se koi edit/delete hua ho to

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final String? stockJson = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    List<Map<String, dynamic>> allocs = [];
    if (stockJson != null) {
      try {
        final List<dynamic> all = json.decode(stockJson);
        for (final m in all) {
          if (m['id']?.toString() == widget.medicineId) {
            final List<dynamic> raw = m['allocations'] as List<dynamic>? ?? [];
            allocs = raw
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();
            break;
          }
        }
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _allocs = allocs;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return WillPopScope(
      onWillPop: () async {
        Navigator.pop(context, _changed);
        return false;
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: Colors.teal.shade700,
          leading: IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              color: Colors.white,
            ),
            onPressed: () => Navigator.pop(context, _changed),
          ),
          title: Text(
            '🧑 ${widget.medicineName} — Farmer Allocations',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _allocs.isEmpty
            ? const Center(child: Text('Koi farmer allocation nahi.'))
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: _allocs.length,
                itemBuilder: (ctx, i) {
                  final a = _allocs[i];
                  final double aBaseQty =
                      (a['qtyInBaseUnit'] as num?)?.toDouble() ??
                      (a['qty'] as num?)?.toDouble() ??
                      0.0;
                  final String aDisplayUnit =
                      a['unit']?.toString() ?? widget.unit;
                  final double aDisplayQty =
                      convertFromBase(aBaseQty, widget.unit, aDisplayUnit) ??
                      aBaseQty;
                  final String date = formatHistoryDateTime(
                    (a['allocatedOn'] ?? a['date'])?.toString(),
                  );
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () async {
                      final result = await Get.to(
                        () => MedicineAllocationDetailScreen(
                          medicineId: widget.medicineId,
                          allocIndex: i,
                        ),
                      );
                      if (result == true) {
                        _changed = true;
                        _load();
                      }
                    },
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.teal.shade100),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '🧑 ${a['farmerName'] ?? '-'}',
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                // ✅ NEW: Batch ID
                                if (a['batchId']?.toString().isNotEmpty ??
                                    false)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      '🏷️ Batch: ${a['batchId']}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.purple.shade700,
                                      ),
                                    ),
                                  ),
                                if (date.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Text(
                                      date,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey.shade500,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Text(
                            '${aDisplayQty.toStringAsFixed(2)} $aDisplayUnit',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: Colors.grey.shade500,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🛒 PRIVATE BUYERS — LIST SCREEN (medicine ke saare private sale buyers)
// Tap on any buyer -> MedicinePrivateSaleDetailScreen (read-only, no edit/delete
// — wo Sales section mein already available hai)
// ═══════════════════════════════════════════════════════════════════════════
class MedicinePrivateBuyersListScreen extends StatefulWidget {
  final String medicineId;
  final String medicineName;
  final String unit;

  const MedicinePrivateBuyersListScreen({
    super.key,
    required this.medicineId,
    required this.medicineName,
    required this.unit,
  });

  @override
  State<MedicinePrivateBuyersListScreen> createState() =>
      _MedicinePrivateBuyersListScreenState();
}

class _MedicinePrivateBuyersListScreenState
    extends State<MedicinePrivateBuyersListScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _rows =
      []; // {saleId, buyerName, mobile, date, qty, unit, rate}
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final String? salesJson = await CompanyStore.instance.getString(
      'medicineSalesHistory',
    );
    List<Map<String, dynamic>> rows = [];
    if (salesJson != null) {
      try {
        final List<dynamic> rawSales = json.decode(salesJson);
        for (final sale in rawSales) {
          final List<dynamic> items = sale['items'] as List<dynamic>? ?? [];
          for (final item in items) {
            if (item['medicineId']?.toString() != widget.medicineId) continue;
            rows.add({
              'saleId': sale['id']?.toString() ?? '',
              'buyerName': sale['buyerName']?.toString() ?? '-',
              'mobile': sale['mobile']?.toString() ?? '',
              'date': sale['date']?.toString() ?? '',
              'qty': (item['qty'] as num?)?.toDouble() ?? 0.0,
              'unit':
                  item['saleUnit']?.toString() ??
                  item['unit']?.toString() ??
                  widget.unit,
            });
          }
        }
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _rows = rows;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.teal.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: Text(
          '🛒 ${widget.medicineName} — Private Buyers',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _rows.isEmpty
          ? const Center(child: Text('Koi private buyer nahi.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _rows.length,
              itemBuilder: (ctx, i) {
                final r = _rows[i];
                final double qty = (r['qty'] as num?)?.toDouble() ?? 0.0;
                final String unit = r['unit']?.toString() ?? widget.unit;
                final String date = formatHistoryDateTime(
                  r['date']?.toString(),
                );
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => Get.to(
                    () => MedicinePrivateSaleDetailScreen(
                      saleId: r['saleId']?.toString() ?? '',
                      medicineId: widget.medicineId,
                    ),
                  ),
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.blue.shade100),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '🛒 ${r['buyerName'] ?? '-'}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (date.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(
                                    date,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade500,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Text(
                          '${qty.toStringAsFixed(2)} $unit',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: Colors.grey.shade500,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🛒 PRIVATE SALE — DETAIL SCREEN (READ-ONLY — koi edit/delete nahi)
// Edit/Delete Sales section (Medicine Sales History) mein already available hai
// ═══════════════════════════════════════════════════════════════════════════
class MedicinePrivateSaleDetailScreen extends StatefulWidget {
  final String saleId;
  final String medicineId;

  const MedicinePrivateSaleDetailScreen({
    super.key,
    required this.saleId,
    required this.medicineId,
  });

  @override
  State<MedicinePrivateSaleDetailScreen> createState() =>
      _MedicinePrivateSaleDetailScreenState();
}

class _MedicinePrivateSaleDetailScreenState
    extends State<MedicinePrivateSaleDetailScreen>
    with CloudSyncMixin {
  Map<String, dynamic>? _sale;
  Map<String, dynamic>? _item;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    final String? salesJson = await CompanyStore.instance.getString(
      'medicineSalesHistory',
    );
    Map<String, dynamic>? foundSale;
    Map<String, dynamic>? foundItem;
    if (salesJson != null) {
      try {
        final List<dynamic> rawSales = json.decode(salesJson);
        for (final sale in rawSales) {
          if (sale['id']?.toString() != widget.saleId) continue;
          foundSale = Map<String, dynamic>.from(sale);
          final List<dynamic> items = sale['items'] as List<dynamic>? ?? [];
          for (final item in items) {
            if (item['medicineId']?.toString() == widget.medicineId) {
              foundItem = Map<String, dynamic>.from(item);
              break;
            }
          }
          break;
        }
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _sale = foundSale;
        _item = foundItem;
        _isLoading = false;
      });
    }
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 130,
          child: Text(
            label,
            style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final sale = _sale;
    final item = _item;

    final String buyer = sale?['buyerName']?.toString() ?? '-';
    final String mobile = sale?['mobile']?.toString() ?? '';
    final String date = formatHistoryDateTime(sale?['date']?.toString());
    final String medicineName = item?['medicineName']?.toString() ?? '-';
    final String nickName = item?['nickName']?.toString() ?? '';
    final double qty = (item?['qty'] as num?)?.toDouble() ?? 0.0;
    final String saleUnit = item?['saleUnit']?.toString() ?? '';
    final double saleRate = (item?['saleRate'] as num?)?.toDouble() ?? 0.0;
    final double totalSale = (item?['totalSale'] as num?)?.toDouble() ?? 0.0;
    final double totalCost = (item?['totalCost'] as num?)?.toDouble() ?? 0.0;
    final double profit = totalSale - totalCost;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.blue.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: const Text(
          '🛒 Private Sale Detail',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : (sale == null || item == null)
          ? const Center(child: Text('Sale record nahi mila.'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.blue.shade100),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '🛒 $buyer',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Divider(height: 22),
                    if (mobile.isNotEmpty) _row('📞 Mobile', mobile),
                    _row('🕒 Date', date),
                    _row(
                      '💊 Medicine',
                      nickName.isNotEmpty
                          ? '$medicineName ("$nickName")'
                          : medicineName,
                    ),
                    _row('📦 Quantity', '${qty.toStringAsFixed(2)} $saleUnit'),
                    _row(
                      '💰 Rate',
                      '₹${saleRate.toStringAsFixed(2)} / $saleUnit',
                    ),
                    _row('🧾 Total Sale', '₹${totalSale.toStringAsFixed(2)}'),
                    _row('📊 Profit/Loss', '₹${profit.toStringAsFixed(2)}'),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'ℹ️ Is sale ko edit ya delete karne ke liye Sales → Medicine Sales section mein jaayein.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.blue.shade800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 ADD MORE STOCK DIALOG — Same medicine mein add karo (Running lot)
// ═══════════════════════════════════════════════════════════════════════════
Future<void> _showAddMoreStockDialog(
  BuildContext context,
  Map<String, dynamic> med,
) async {
  final String mId = med['id']?.toString() ?? '';
  final String name = med['name']?.toString() ?? '';
  final String baseUnit = med['unit']?.toString() ?? 'unit';

  final TextEditingController qtyCtrl = TextEditingController();
  String selectedUnit = baseUnit;
  final TextEditingController actualPriceCtrl = TextEditingController();
  final TextEditingController farmerPriceCtrl = TextEditingController();
  DateTime selectedPurchaseDate = DateTime.now(); // ✅ NEW

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx2, setDlg) {
        final double qty = double.tryParse(qtyCtrl.text) ?? 0.0;
        final double qtyInBase =
            convertToBase(qty, selectedUnit, baseUnit) ?? qty;

        return AlertDialog(
          title: Text('💊 $name — Aur Stock Add Karo'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Qty
                TextField(
                  controller: qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: (_) => setDlg(() {}),
                  decoration: InputDecoration(
                    labelText: 'Quantity *',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Unit select
                Text(
                  'Unit Chuno:',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: kMedicineUnits.map((u) {
                    final bool enabled = canConvert(u, baseUnit);
                    return ChoiceChip(
                      label: Text(u),
                      selected: selectedUnit == u,
                      onSelected: enabled
                          ? (v) {
                              if (v) setDlg(() => selectedUnit = u);
                            }
                          : null,
                      selectedColor: Colors.teal.shade700,
                      labelStyle: TextStyle(
                        color: enabled
                            ? (selectedUnit == u
                                  ? Colors.white
                                  : Colors.black87)
                            : Colors.grey,
                      ),
                    );
                  }).toList(),
                ),

                // Conversion preview
                if (qty > 0 && selectedUnit != baseUnit)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '= ${qtyInBase.toStringAsFixed(3)} $baseUnit (base)',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.teal.shade700,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),

                // ✅ NEW: Purchase Date — default aaj
                buildDatePickerField(
                  context: ctx2,
                  selectedDate: selectedPurchaseDate,
                  label: 'Purchase Date',
                  onChanged: (d) => setDlg(() => selectedPurchaseDate = d),
                ),
                const SizedBox(height: 12),

                // Actual price
                TextField(
                  controller: actualPriceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Actual Price (₹) *',
                    helperText: 'Company ne jis rate pe kharida',
                    prefixIcon: const Icon(Icons.store_rounded),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Farmer price
                TextField(
                  controller: farmerPriceCtrl,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Farmer Price (₹) *',
                    helperText: 'Jo rate farmer ko charge hoga',
                    prefixIcon: const Icon(Icons.person_rounded),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                final double qty2 = double.tryParse(qtyCtrl.text) ?? 0.0;
                final double actualPrice =
                    double.tryParse(actualPriceCtrl.text) ?? 0.0;
                final double farmerPrice =
                    double.tryParse(farmerPriceCtrl.text) ?? 0.0;

                if (qty2 <= 0) {
                  Get.snackbar(
                    'Error',
                    'Quantity dalein',
                    backgroundColor: Colors.red,
                    colorText: Colors.white,
                  );
                  return;
                }
                if (actualPrice <= 0) {
                  Get.snackbar(
                    'Error',
                    'Actual price dalein',
                    backgroundColor: Colors.red,
                    colorText: Colors.white,
                  );
                  return;
                }

                if (farmerPrice <= 0) {
                  Get.snackbar(
                    'Error',
                    'Farmer price dalein',
                    backgroundColor: Colors.red,
                    colorText: Colors.white,
                  );
                  return;
                }

                final String addedByName =
                    await SessionService.currentName ?? '';
                final String addedByRole =
                    await SessionService.currentRole ?? '';

                // Shared function — bache hue stock ke saath cost/rate
                // ko weighted-average karega (name se match karke)
                await addOrUpdateMedicinePurchase(
                  name: name,
                  qty: qty2,
                  unit: selectedUnit,
                  actualPrice: actualPrice,
                  farmerPrice: farmerPrice,
                  addedByName: addedByName,
                  addedByRole: addedByRole,
                  purchaseDate: selectedPurchaseDate, // ✅ NEW
                );

                Navigator.pop(ctx);
                Get.snackbar(
                  'Added ✅',
                  '${qty2.toStringAsFixed(2)} $selectedUnit add ho gaya!',
                  backgroundColor: Colors.green,
                  colorText: Colors.white,
                );
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.teal.shade700,
              ),
              child: const Text(
                'Add Stock',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        );
      },
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 MEDICINE FIRST-TIME CREATION — onMedicineTap se call hoga
// home_screen se tap karne par pehli baar naya medicine type banao
// ═══════════════════════════════════════════════════════════════════════════
Future<void> showMedicineAddDialog(BuildContext context) async {
  final nameCtrl = TextEditingController();
  final nickCtrl = TextEditingController();
  final qtyCtrl = TextEditingController();
  final actualPriceCtrl = TextEditingController();
  final farmerPriceCtrl = TextEditingController();
  String selectedUnit = 'ml';
  DateTime selectedPurchaseDate = DateTime.now(); // ✅ NEW

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx2, setDlg) {
        final double qty = double.tryParse(qtyCtrl.text) ?? 0.0;

        return Dialog.fullscreen(
          child: Scaffold(
            backgroundColor: const Color(0xFFF9FBF9),
            appBar: AppBar(
              backgroundColor: Colors.teal.shade700,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.pop(ctx),
              ),
              title: const Text(
                '💊 Medicine Purchase',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Medicine Name
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: 'Medicine Ka Naam *',
                      prefixIcon: const Icon(Icons.medical_services_rounded),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Nick Name
                  TextField(
                    controller: nickCtrl,
                    decoration: InputDecoration(
                      labelText: 'Nick Name (Optional)',
                      helperText:
                          'e.g. "Enro" — Batch entry mein shortcut ke liye',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Qty
                  TextField(
                    controller: qtyCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    onChanged: (_) => setDlg(() {}),
                    decoration: InputDecoration(
                      labelText: 'Total Quantity *',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Unit select
                  const Text(
                    'Unit Chuno *',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: kMedicineUnits.map((u) {
                      return ChoiceChip(
                        label: Text(u),
                        selected: selectedUnit == u,
                        onSelected: (v) {
                          if (v) setDlg(() => selectedUnit = u);
                        },
                        selectedColor: Colors.teal.shade700,
                        labelStyle: TextStyle(
                          color: selectedUnit == u
                              ? Colors.white
                              : Colors.black87,
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),

                  // ✅ NEW: Purchase Date — default aaj
                  buildDatePickerField(
                    context: ctx2,
                    selectedDate: selectedPurchaseDate,
                    label: 'Purchase Date',
                    onChanged: (d) => setDlg(() => selectedPurchaseDate = d),
                  ),
                  const SizedBox(height: 20),

                  // Price section header
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.teal.shade50,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.currency_rupee,
                          color: Colors.teal.shade700,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Price Details',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.teal.shade800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Actual price
                  TextField(
                    controller: actualPriceCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Actual Price (₹) *',
                      helperText: 'Company ne jis rate pe kharida',
                      prefixIcon: const Icon(
                        Icons.store_rounded,
                        color: Colors.blue,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Farmer price
                  TextField(
                    controller: farmerPriceCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Farmer Price (₹) *',
                      helperText: 'Jo rate farmer ko charge hoga',
                      prefixIcon: const Icon(
                        Icons.person_rounded,
                        color: Colors.orange,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),

                  // Save button
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed: () async {
                        final String name = nameCtrl.text.trim();
                        final double qty2 =
                            double.tryParse(qtyCtrl.text) ?? 0.0;
                        final double actualPrice =
                            double.tryParse(actualPriceCtrl.text) ?? 0.0;
                        final double farmerPrice =
                            double.tryParse(farmerPriceCtrl.text) ?? 0.0;

                        if (name.isEmpty) {
                          Get.snackbar(
                            'Error',
                            'Medicine ka naam dalein',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (qty2 <= 0) {
                          Get.snackbar(
                            'Error',
                            'Quantity dalein',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (actualPrice <= 0) {
                          Get.snackbar(
                            'Error',
                            'Actual price dalein',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (farmerPrice <= 0) {
                          Get.snackbar(
                            'Error',
                            'Farmer price dalein',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }

                        final String addedByName =
                            await SessionService.currentName ?? '';
                        final String addedByRole =
                            await SessionService.currentRole ?? '';

                        // Naya ho ya same naam ki medicine pehle se ho —
                        // dono cases isi shared function se handle honge
                        // (agar pehle se hai, to bache hue stock ke saath
                        // average ho jayega; naya hai to seedha save hoga).
                        await addOrUpdateMedicinePurchase(
                          name: name,
                          qty: qty2,
                          unit: selectedUnit,
                          actualPrice: actualPrice,
                          farmerPrice: farmerPrice,
                          nickName: nickCtrl.text.trim(),
                          addedByName: addedByName,
                          addedByRole: addedByRole,
                          purchaseDate: selectedPurchaseDate, // ✅ NEW
                        );

                        Navigator.pop(ctx);
                        Get.snackbar(
                          'Saved ✅',
                          '$name add ho gaya!',
                          backgroundColor: Colors.green,
                          colorText: Colors.white,
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.teal.shade700,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        'Save Karo',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 MEDICINE PURCHASE HISTORY SCREEN — Kab kab kharida
// ═══════════════════════════════════════════════════════════════════════════
class MedicinePurchaseHistoryScreen extends StatefulWidget {
  final String medicineId;
  final String medicineName;
  final String unit;

  const MedicinePurchaseHistoryScreen({
    super.key,
    required this.medicineId,
    required this.medicineName,
    required this.unit,
  });

  @override
  State<MedicinePurchaseHistoryScreen> createState() =>
      _MedicinePurchaseHistoryScreenState();
}

class _MedicinePurchaseHistoryScreenState
    extends State<MedicinePurchaseHistoryScreen>
    with CloudSyncMixin {
  List<Map<String, dynamic>> _history = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync(); // ✅ FIX
  }

  @override
  void onCloudDataChanged() {
    // ✅ FIX
    _load();
  }

  @override
  void dispose() {
    stopCloudSync(); // ✅ FIX
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _isLoading = true);
    final String? stockJson = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    if (stockJson != null) {
      try {
        final List<dynamic> all = json.decode(stockJson);
        for (final m in all) {
          if (m['id']?.toString() == widget.medicineId) {
            final List<dynamic> hist =
                m['purchaseHistory'] as List<dynamic>? ?? [];
            _history = hist.map((e) => Map<String, dynamic>.from(e)).toList();
            break;
          }
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _isLoading = false);
  }

  // ── Recalculate stock totals from remaining history ──
  Future<void> _recalcAndSave(
    List<dynamic> hist,
    List<dynamic> all,
    int medIdx,
  ) async {
    double newTotalBase = 0, newTotalCost = 0;
    double lastFPB = 0;
    for (final h in hist) {
      final double hBase = (h['qtyInBaseUnit'] as num?)?.toDouble() ?? 0;
      final double hAct = (h['actualPrice'] as num?)?.toDouble() ?? 0;
      final double hFPB = (h['perBaseFarmerRate'] as num?)?.toDouble() ?? 0;
      final double hCPB = hBase > 0 ? hAct / hBase : 0;
      newTotalBase += hBase;
      newTotalCost += hBase * hCPB;
      lastFPB = hFPB;
    }
    all[medIdx]['totalBaseQty'] = newTotalBase;
    all[medIdx]['weightedAvgCost'] = newTotalBase > 0
        ? newTotalCost / newTotalBase
        : 0.0;
    if (lastFPB > 0) all[medIdx]['currentFarmerRate'] = lastFPB;
    await CompanyStore.instance.setString(
      'medicineStockList',
      json.encode(all),
    );
  }

  Future<void> _deleteEntry(int index) async {
    final h = _history[index];
    final String hUnit = h['unit']?.toString() ?? widget.unit;
    final double qty = (h['qty'] as num?)?.toDouble() ?? 0;
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Karein?'),
        content: Text(
          'Kya aap "${qty.toStringAsFixed(2)} $hUnit" wali purchase '
          'entry delete karna chahte hain?\n\n'
          '⚠️ Stock quantity bhi update hogi.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Yes, Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final String? sj = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    if (sj == null) return;
    List<dynamic> all = json.decode(sj);
    for (int i = 0; i < all.length; i++) {
      if (all[i]['id']?.toString() == widget.medicineId) {
        List<dynamic> hist = all[i]['purchaseHistory'] ?? [];
        if (index >= 0 && index < hist.length) hist.removeAt(index);
        all[i]['purchaseHistory'] = hist;
        await _recalcAndSave(hist, all, i);
        break;
      }
    }
    Get.snackbar(
      'Deleted 🗑️',
      'Entry delete ho gaya',
      backgroundColor: Colors.red,
      colorText: Colors.white,
    );
    _load();
  }

  // ✅ CHANGED: Purchase edit ab full-screen form hai (add form jaisa) aur
  // Purchase Date bhi edit hoti hai.
  Future<void> _editEntry(int index) async {
    final h = _history[index];
    final String entryUnit = h['unit']?.toString() ?? widget.unit;

    // Fresh medicine record + private sales (date-wise stock check ke liye)
    final String? sj0 = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    if (sj0 == null) return;
    Map<String, dynamic>? med0;
    try {
      for (final m in (json.decode(sj0) as List)) {
        if (m['id']?.toString() == widget.medicineId) {
          med0 = Map<String, dynamic>.from(m as Map);
          break;
        }
      }
    } catch (_) {}
    if (med0 == null) return;
    final Map<String, dynamic> med = med0;
    final saleLines = await loadMedicineSaleLines(widget.medicineId);
    final purchases0 = (med['purchaseHistory'] as List?) ?? [];
    if (index < 0 || index >= purchases0.length) return;
    final Map rawP = purchases0[index] as Map;
    final DateTime? originalDate = parseFlexibleDate(rawP['date']?.toString());

    // Allocate + sale ho chuka base qty — total isse kam nahi ho sakta
    double usedBase = 0.0;
    for (final a in ((med['allocations'] as List?) ?? [])) {
      usedBase += stockNum((a as Map)['qtyInBaseUnit'] ?? a['qty']);
    }
    for (final sl in saleLines) {
      usedBase += stockNum(sl['qty']);
    }
    double othersBase = 0.0;
    for (int pi = 0; pi < purchases0.length; pi++) {
      if (pi == index) continue;
      final Map p = purchases0[pi] as Map;
      othersBase += stockNum(p['qtyInBaseUnit'] ?? p['qty']);
    }
    final double minBase = (usedBase - othersBase) > 0
        ? (usedBase - othersBase)
        : 0.0;
    final double minInEntryUnit =
        convertFromBase(minBase, widget.unit, entryUnit) ?? minBase;

    final qtyCtrl = TextEditingController(
      text: (h['qty'] as num?)?.toStringAsFixed(2) ?? '',
    );
    final aCtrl = TextEditingController(
      text: (h['actualPrice'] as num?)?.toStringAsFixed(2) ?? '',
    );
    final fCtrl = TextEditingController(
      text: (h['farmerPrice'] as num?)?.toStringAsFixed(2) ?? '',
    );
    DateTime pickedDate = originalDate ?? DateTime.now();
    bool dateTouched = false;

    final bool? saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => Dialog.fullscreen(
        child: StatefulBuilder(
          builder: (dialogCtx, setModalState) {
            final double q = double.tryParse(qtyCtrl.text.trim()) ?? 0.0;
            final double act = double.tryParse(aCtrl.text.trim()) ?? 0.0;
            final double frm = double.tryParse(fCtrl.text.trim()) ?? 0.0;
            final double qBase = convertToBase(q, entryUnit, widget.unit) ?? q;
            final bool belowMin = qBase + 0.000001 < minBase;

            final String? shortMsg = medicineShortageMessage(
              med,
              saleLines,
              replacePurchaseIndex: index,
              newPurchase: {
                'date': mergePickedDate(
                  pickedDate,
                  originalDate,
                ).toIso8601String(),
                'qtyInBaseUnit': qBase,
              },
              suffix:
                  'us din allocation/sale ho chuki hai, lekin maal tab tak aaya hi nahi dikhega.',
            );

            return Scaffold(
              backgroundColor: const Color(0xFFF9FBF9),
              appBar: AppBar(
                backgroundColor: Colors.teal.shade700,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(dialogCtx, false),
                ),
                title: Text(
                  '✏️ Edit ${widget.medicineName} Purchase',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (usedBase > 0) ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: belowMin
                              ? Colors.red.shade50
                              : Colors.teal.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: belowMin
                                ? Colors.red.shade300
                                : Colors.teal.shade200,
                          ),
                        ),
                        child: Text(
                          '${belowMin ? "⛔" : "ℹ️"} Is medicine ka ${usedBase.toStringAsFixed(2)} ${widget.unit} allocate/sale ho chuka hai. Is purchase ki quantity kam se kam ${minInEntryUnit.toStringAsFixed(2)} $entryUnit honi chahiye.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: belowMin
                                ? Colors.red.shade800
                                : Colors.teal.shade900,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    buildDatePickerField(
                      context: dialogCtx,
                      selectedDate: pickedDate,
                      label: 'Purchase Date',
                      onChanged: (d) => setModalState(() {
                        pickedDate = d;
                        dateTouched = true;
                      }),
                    ),
                    if (shortMsg != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '⛔ $shortMsg',
                          style: TextStyle(
                            color: Colors.red.shade800,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Text(
                      'Unit: $entryUnit',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: qtyCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setModalState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Quantity ($entryUnit) *',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: aCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setModalState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Actual Price (₹ total) *',
                        helperText: 'Company ne jis rate pe kharida',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: fCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setModalState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Farmer Price (₹ total)',
                        helperText: 'Jo rate farmer ko charge hoga',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.teal.shade700,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '📊 Purchase Summary',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Per ${widget.unit} cost',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '₹${(qBase > 0 ? act / qBase : 0.0).toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Per ${widget.unit} farmer rate',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                '₹${(qBase > 0 ? frm / qBase : 0.0).toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8.0),
                            child: Divider(color: Colors.white24, height: 1),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                '💰 Actual Total',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                '₹${act.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 30),
                  ],
                ),
              ),
              bottomNavigationBar: Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                color: Colors.white,
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () async {
                      if (q <= 0 || act <= 0) {
                        Get.snackbar(
                          'Error',
                          'Quantity aur actual price zaroori hai',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                        );
                        return;
                      }
                      if (belowMin) {
                        Get.snackbar(
                          'Galti ⚠️',
                          'Quantity ${minInEntryUnit.toStringAsFixed(2)} $entryUnit se kam nahi ho sakti — itna maal allocate/sale ho chuka hai.',
                          backgroundColor: Colors.red,
                          colorText: Colors.white,
                        );
                        return;
                      }
                      if (shortMsg != null) {
                        final bool ok = await confirmStockShortage(
                          context: dialogCtx,
                          lines: [shortMsg],
                        );
                        if (!ok) return;
                      }

                      final double cPB = qBase > 0 ? act / qBase : 0;
                      final double fPB = qBase > 0 ? frm / qBase : 0;

                      final String? sj = await CompanyStore.instance.getString(
                        'medicineStockList',
                      );
                      if (sj == null) return;
                      List<dynamic> all = json.decode(sj);
                      for (int i = 0; i < all.length; i++) {
                        if (all[i]['id']?.toString() == widget.medicineId) {
                          List<dynamic> hist = all[i]['purchaseHistory'] ?? [];
                          if (index >= 0 && index < hist.length) {
                            hist[index] = {
                              ...Map<String, dynamic>.from(hist[index]),
                              'qty': q,
                              'qtyInBaseUnit': qBase,
                              'actualPrice': act,
                              'farmerPrice': frm,
                              'perBaseActualCost': cPB,
                              'perBaseFarmerRate': fPB,
                              if (dateTouched)
                                'date': mergePickedDate(
                                  pickedDate,
                                  originalDate,
                                ).toIso8601String(),
                              'editedOn': DateTime.now().toIso8601String(),
                            };
                          }
                          all[i]['purchaseHistory'] = hist;
                          await _recalcAndSave(hist, all, i);
                          break;
                        }
                      }
                      ActivityLogger.log(
                        actionType: 'EDIT',
                        module: 'Medicine',
                        message:
                            '${widget.medicineName} purchase edit hua: ${q.toStringAsFixed(2)} $entryUnit @ ₹${act.toStringAsFixed(2)}'
                            '${dateTouched ? " (date: ${formatDMY(pickedDate)})" : ""}',
                      );
                      if (!dialogCtx.mounted) return;
                      Navigator.pop(dialogCtx, true);
                    },
                    child: const Text(
                      'Save Changes',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    qtyCtrl.dispose();
    aCtrl.dispose();
    fCtrl.dispose();
    if (saved != true) return;
    Get.snackbar(
      'Updated ✅',
      'Entry update ho gaya',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.teal.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: Text(
          '💊 ${widget.medicineName} — History',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 15,
          ),
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _history.isEmpty
          ? const Center(child: Text('Koi purchase history nahi.'))
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: _history.length,
              itemBuilder: (ctx, i) {
                final h = _history[i];
                final double qty = (h['qty'] as num?)?.toDouble() ?? 0;
                final String hUnit = h['unit']?.toString() ?? widget.unit;
                final double qb =
                    (h['qtyInBaseUnit'] as num?)?.toDouble() ?? qty;
                final double act = (h['actualPrice'] as num?)?.toDouble() ?? 0;
                final double frm = (h['farmerPrice'] as num?)?.toDouble() ?? 0;
                final double cPB =
                    (h['perBaseActualCost'] as num?)?.toDouble() ?? 0;
                final String date = formatHistoryDateTime(
                  h['date']?.toString(),
                );
                final String by = h['addedByName']?.toString() ?? '';
                final String byR = h['addedByRole']?.toString() ?? '';

                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.teal.shade100),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header: qty + price + Edit + Delete
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '${qty.toStringAsFixed(2)} $hUnit',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              color: Colors.teal.shade900,
                            ),
                          ),
                          Row(
                            children: [
                              Text(
                                '₹${act.toStringAsFixed(2)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                  color: Colors.teal.shade900,
                                ),
                              ),
                              const SizedBox(width: 8),
                              // Edit
                              PermissionGate(
                                moduleId: 'medicinePurchaseEntry',
                                action: 'edit',
                                child: InkWell(
                                  onTap: () => _editEntry(i),
                                  borderRadius: BorderRadius.circular(6),
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: BoxDecoration(
                                      color: Colors.blue.shade50,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: Colors.blue.shade200,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.edit_rounded,
                                      size: 14,
                                      color: Colors.blue.shade700,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              // Delete
                              PermissionGate(
                                moduleId: 'medicinePurchaseEntry',
                                action: 'delete',
                                child: InkWell(
                                  onTap: () => _deleteEntry(i),
                                  borderRadius: BorderRadius.circular(6),
                                  child: Container(
                                    padding: const EdgeInsets.all(5),
                                    decoration: BoxDecoration(
                                      color: Colors.red.shade50,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: Colors.red.shade200,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.delete_rounded,
                                      size: 14,
                                      color: Colors.red.shade700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      if (hUnit != widget.unit)
                        Text(
                          '(= ${qb.toStringAsFixed(3)} ${widget.unit})',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey.shade500,
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        'Actual: ₹${act.toStringAsFixed(2)}  •  Farmer: ₹${frm.toStringAsFixed(2)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.black54,
                        ),
                      ),
                      if (cPB > 0)
                        Text(
                          'Per unit cost: ₹${cPB.toStringAsFixed(2)} / ${widget.unit}',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.teal.shade700,
                          ),
                        ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          if (by.isNotEmpty)
                            Text(
                              '👤 ${byR.isNotEmpty ? "$byR: " : ""}$by',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.black45,
                              ),
                            ),
                          Text(
                            '🕒 $date',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black45,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 MEDICINE ALLOCATION DIALOG — Farmer ko medicine do
// ═══════════════════════════════════════════════════════════════════════════
Future<void> _showMedicineAllocationDialog(
  BuildContext context,
  Map<String, dynamic> med,
  String mId,
  String baseUnit,
) async {
  final double totalBaseQty = (med['totalBaseQty'] as num?)?.toDouble() ?? 0.0;
  final double weightedAvgCost =
      (med['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
  final double currentFarmerRate =
      (med['currentFarmerRate'] as num?)?.toDouble() ?? 0.0;

  // Already allocated
  final List<Map<String, dynamic>> allocs = List<Map<String, dynamic>>.from(
    (med['allocations'] as List<dynamic>?)?.map(
          (e) => Map<String, dynamic>.from(e as Map),
        ) ??
        [],
  );
  double allocatedBase = 0;
  for (final a in allocs) {
    allocatedBase +=
        (a['qtyInBaseUnit'] as num?)?.toDouble() ??
        (a['qty'] as num?)?.toDouble() ??
        0.0;
  }

  // Private sales bhi minus karo
  double soldBase = 0;
  final String? salesJson = await CompanyStore.instance.getString(
    'medicineSalesHistory',
  );
  if (salesJson != null) {
    try {
      final List<dynamic> rawSales = json.decode(salesJson);
      for (final sale in rawSales) {
        final List<dynamic> items = sale['items'] as List<dynamic>? ?? [];
        for (final item in items) {
          if (item['medicineId']?.toString() == mId) {
            soldBase +=
                (item['qtyInBaseUnit'] as num?)?.toDouble() ??
                (item['qty'] as num?)?.toDouble() ??
                0.0;
          }
        }
      }
    } catch (_) {}
  }

  double availBase = (totalBaseQty - allocatedBase - soldBase).clamp(
    0.0,
    double.infinity,
  );

  // Company farmers
  List<dynamic> rawFarmers = await CompanyStore.instance.getJsonList(
    'companyFarmers',
  );
  List<String> farmerOptions = rawFarmers.map((f) {
    String name = f['name']?.toString() ?? 'Unknown';
    String mobile = f['phone']?.toString() ?? 'No Mobile';
    String location = f['district']?.toString() ?? 'No Location';
    return "$name - $mobile - $location";
  }).toList();

  final farmerSearchCtrl = TextEditingController();
  String? selectedFarmer;
  bool dropdownVisible = false;
  String selectedUnit = baseUnit;
  final qtyCtrl = TextEditingController();
  final rateCtrl = TextEditingController(
    text: currentFarmerRate > 0 ? currentFarmerRate.toStringAsFixed(2) : '',
  );
  DateTime selectedAllocDate = DateTime.now(); // ✅ NEW

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => Dialog.fullscreen(
      child: StatefulBuilder(
        builder: (ctx2, setDlg) {
          final double qty = double.tryParse(qtyCtrl.text) ?? 0.0;
          final double qtyBase =
              convertToBase(qty, selectedUnit, baseUnit) ?? qty;
          final double saleRate = double.tryParse(rateCtrl.text) ?? 0.0;
          final bool isOver = qtyBase > availBase;
          final double availInSelected =
              convertFromBase(availBase, baseUnit, selectedUnit) ?? availBase;
          final double totalCost = qtyBase * weightedAvgCost;
          final double totalBill = qtyBase * saleRate;
          final double profit = totalBill - totalCost;
          final bool hasCalc = qty > 0 && saleRate > 0;

          return Scaffold(
            backgroundColor: const Color(0xFFF9FBF9),
            appBar: AppBar(
              backgroundColor: Colors.teal.shade700,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.pop(ctx),
              ),
              title: Text(
                '💊 ${med['name']} Allocate Karo',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ),
            body: Column(
              children: [
                // Top stock bar
                Container(
                  padding: const EdgeInsets.all(16),
                  color: Colors.teal.shade700,
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Bacha: ${availBase.toStringAsFixed(3)} $baseUnit',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                        ),
                      ),
                      if (weightedAvgCost > 0)
                        Text(
                          'Avg Cost: ₹${weightedAvgCost.toStringAsFixed(2)} / $baseUnit',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11,
                          ),
                        ),
                    ],
                  ),
                ),

                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ✅ NEW: Allocation Date — default aaj
                        buildDatePickerField(
                          context: ctx2,
                          selectedDate: selectedAllocDate,
                          label: 'Allocation Date',
                          onChanged: (d) => setDlg(() => selectedAllocDate = d),
                        ),
                        const SizedBox(height: 16),
                        // Farmer search
                        TextField(
                          controller: farmerSearchCtrl,
                          decoration: InputDecoration(
                            labelText: 'Apna Farmer Search Karein *',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: selectedFarmer != null
                                ? const Icon(
                                    Icons.check_circle_rounded,
                                    color: Colors.green,
                                  )
                                : null,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            helperText: selectedFarmer != null
                                ? '✅ $selectedFarmer'
                                : null,
                            helperMaxLines: 2,
                          ),
                          onChanged: (_) => setDlg(() {
                            dropdownVisible = true;
                            selectedFarmer = null;
                          }),
                        ),
                        if (dropdownVisible &&
                            farmerSearchCtrl.text.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Container(
                            constraints: const BoxConstraints(maxHeight: 150),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              border: Border.all(color: Colors.teal.shade200),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Builder(
                              builder: (cx) {
                                final q = farmerSearchCtrl.text.toLowerCase();
                                final filtered = farmerOptions
                                    .where((f) => f.toLowerCase().contains(q))
                                    .toList();
                                if (filtered.isEmpty) {
                                  return const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Text(
                                      'Koi farmer nahi mila',
                                      style: TextStyle(color: Colors.grey),
                                    ),
                                  );
                                }
                                return ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: filtered.length,
                                  itemBuilder: (cx2, fi) {
                                    return InkWell(
                                      onTap: () => setDlg(() {
                                        selectedFarmer = filtered[fi];
                                        farmerSearchCtrl.text = filtered[fi];
                                        dropdownVisible = false;
                                      }),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        child: Text(
                                          filtered[fi],
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),

                        // Unit select for allocation
                        const Text(
                          'Unit Chuno:',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: kMedicineUnits.map((u) {
                            final bool enabled = canConvert(u, baseUnit);
                            return ChoiceChip(
                              label: Text(u),
                              selected: selectedUnit == u,
                              onSelected: enabled
                                  ? (v) {
                                      if (v) {
                                        setDlg(() {
                                          selectedUnit = u;
                                          // Rate update — convert per base to per selected
                                          if (currentFarmerRate > 0) {
                                            final double perSelected =
                                                convertFromBase(
                                                  currentFarmerRate,
                                                  baseUnit,
                                                  u,
                                                ) ??
                                                currentFarmerRate;
                                            rateCtrl.text = perSelected
                                                .toStringAsFixed(2);
                                          }
                                        });
                                      }
                                    }
                                  : null,
                              selectedColor: Colors.teal.shade700,
                              labelStyle: TextStyle(
                                color: enabled
                                    ? (selectedUnit == u
                                          ? Colors.white
                                          : Colors.black87)
                                    : Colors.grey,
                              ),
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 16),

                        // Qty + Rate fields
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isOver ? Colors.red.shade50 : Colors.white,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isOver
                                  ? Colors.red.shade300
                                  : Colors.grey.shade300,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '💊 ${med['name']}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      color: Colors.teal.shade900,
                                    ),
                                  ),
                                  Text(
                                    'Max: ${availInSelected.toStringAsFixed(2)} $selectedUnit',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isOver
                                          ? Colors.red.shade700
                                          : Colors.green.shade700,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                              if (weightedAvgCost > 0)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: 3,
                                    bottom: 3,
                                  ),
                                  child: Text(
                                    'Auto Cost: ₹${weightedAvgCost.toStringAsFixed(2)} / $baseUnit',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: qtyCtrl,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      onChanged: (_) => setDlg(() {}),
                                      decoration: InputDecoration(
                                        labelText: 'Qty ($selectedUnit)',
                                        isDense: true,
                                        errorText: isOver
                                            ? 'Max ${availInSelected.toStringAsFixed(2)}'
                                            : null,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: TextField(
                                      controller: rateCtrl,
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                            decimal: true,
                                          ),
                                      onChanged: (_) => setDlg(() {}),
                                      decoration: InputDecoration(
                                        labelText: 'Rate (₹/$selectedUnit)',
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (selectedUnit != baseUnit && qty > 0)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    '= ${qtyBase.toStringAsFixed(3)} $baseUnit',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.teal.shade700,
                                    ),
                                  ),
                                ),
                              if (hasCalc) ...[
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: profit >= 0
                                        ? Colors.teal.shade50
                                        : Colors.orange.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: profit >= 0
                                          ? Colors.teal.shade200
                                          : Colors.orange.shade200,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'Cost: ₹${totalCost.toStringAsFixed(0)}',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Colors.black54,
                                        ),
                                      ),
                                      Text(
                                        'Bill: ₹${totalBill.toStringAsFixed(0)}',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Colors.black54,
                                        ),
                                      ),
                                      Text(
                                        profit >= 0
                                            ? '📈 +₹${profit.toStringAsFixed(0)}'
                                            : '📉 -₹${profit.abs().toStringAsFixed(0)}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.bold,
                                          color: profit >= 0
                                              ? Colors.teal.shade800
                                              : Colors.orange.shade800,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Save button
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                  color: Colors.white,
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () async {
                        final String farmerName =
                            (selectedFarmer ?? farmerSearchCtrl.text).trim();
                        final double qty2 =
                            double.tryParse(qtyCtrl.text) ?? 0.0;
                        final double qtyBase2 =
                            convertToBase(qty2, selectedUnit, baseUnit) ?? qty2;
                        final double rate =
                            double.tryParse(rateCtrl.text) ?? 0.0;

                        if (farmerName.isEmpty) {
                          Get.snackbar(
                            'Error',
                            'Farmer select karein.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (qty2 <= 0) {
                          Get.snackbar(
                            'Error',
                            'Quantity dalein.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }
                        if (qtyBase2 > availBase) {
                          Get.snackbar(
                            'Error',
                            'Sirf ${availInSelected.toStringAsFixed(2)} $selectedUnit available hai.',
                            backgroundColor: Colors.red,
                            colorText: Colors.white,
                          );
                          return;
                        }

                        // ✅ NEW: Date-wise stock kam ho to STRONG warning
                        {
                          final saleLines = await loadMedicineSaleLines(mId);
                          final msg = medicineShortageMessage(
                            med,
                            saleLines,
                            addAlloc: {
                              'qty': qty2,
                              'qtyInBaseUnit': qtyBase2,
                              'allocatedOn': selectedAllocDate
                                  .toIso8601String(),
                            },
                          );
                          if (msg != null) {
                            if (!ctx.mounted) return;
                            final bool goAhead = await confirmStockShortage(
                              context: ctx,
                              lines: [msg],
                            );
                            if (!goAhead) return;
                          }
                        }

                        final String allocByRole =
                            await SessionService.currentRole ?? '';
                        final String allocByName =
                            await SessionService.currentName ?? '';

                        // Stock update
                        final String? stockJson = await CompanyStore.instance
                            .getString('medicineStockList');
                        List<dynamic> all = [];
                        if (stockJson != null) {
                          try {
                            all = json.decode(stockJson);
                          } catch (_) {}
                        }
                        for (int i = 0; i < all.length; i++) {
                          if (all[i]['id']?.toString() == mId) {
                            List<dynamic> allocList =
                                all[i]['allocations'] ?? [];
                            allocList.add({
                              'id': DateTime.now().millisecondsSinceEpoch
                                  .toString(),
                              'farmerName': farmerName,
                              'qty': qty2,
                              'unit': selectedUnit,
                              'qtyInBaseUnit': qtyBase2,
                              'rate': rate,
                              // ✅ NEW: cost snapshot (historical, non-changing)
                              'costAtAllocation':
                                  (all[i]['weightedAvgCost'] as num?)
                                      ?.toDouble() ??
                                  0.0,
                              'allocatedOn': selectedAllocDate
                                  .toIso8601String(),
                              'allocatedByName': allocByName,
                              'allocatedByRole': allocByRole,
                            });
                            all[i]['allocations'] = allocList;
                            break;
                          }
                        }
                        await CompanyStore.instance.setString(
                          'medicineStockList',
                          json.encode(all),
                        );
                        // NAYA CODE: Activity Logger
                        ActivityLogger.log(
                          actionType: 'ALLOCATE',
                          module: 'Medicine',
                          message:
                              'Farmer "$farmerName" ko ${med['name']} allocate hua: $qty2 $selectedUnit @ ₹$rate',
                        );

                        Navigator.pop(ctx);
                        Get.snackbar(
                          'Saved ✅',
                          '${qty2.toStringAsFixed(2)} $selectedUnit allocate ho gaya!',
                          backgroundColor: Colors.green,
                          colorText: Colors.white,
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green.shade700,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const Text(
                        'Save Allocation',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 💊 MEDICINE ALLOCATION DETAIL SCREEN — View + Edit + Delete
// ═══════════════════════════════════════════════════════════════════════════
class MedicineAllocationDetailScreen extends StatefulWidget {
  final String medicineId;
  final int allocIndex;
  const MedicineAllocationDetailScreen({
    super.key,
    required this.medicineId,
    required this.allocIndex,
  });

  @override
  State<MedicineAllocationDetailScreen> createState() =>
      _MedicineAllocationDetailScreenState();
}

class _MedicineAllocationDetailScreenState
    extends State<MedicineAllocationDetailScreen> {
  bool _isEditMode = false;
  bool _isLoading = true;
  Map<String, dynamic>? _med;
  Map<String, dynamic>? _alloc;

  // ✅ NEW: allocation date edit
  DateTime _allocDate = DateTime.now();
  DateTime? _origAllocDate;
  bool _dateTouched = false;
  List<Map<String, dynamic>> _saleLines = [];

  final _nameCtrl = TextEditingController();
  final _qtyCtrl = TextEditingController();
  final _rateCtrl = TextEditingController();
  String _selectedUnit = 'ml';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final String? stockJson = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    Map<String, dynamic>? found;
    if (stockJson != null) {
      try {
        final List<dynamic> all = json.decode(stockJson);
        for (final m in all) {
          if (m['id']?.toString() == widget.medicineId) {
            found = Map<String, dynamic>.from(m);
            break;
          }
        }
      } catch (_) {}
    }
    if (found == null) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    final allocs = List<Map<String, dynamic>>.from(
      (found['allocations'] as List<dynamic>?)?.map(
            (e) => Map<String, dynamic>.from(e as Map),
          ) ??
          [],
    );
    final alloc = (widget.allocIndex >= 0 && widget.allocIndex < allocs.length)
        ? allocs[widget.allocIndex]
        : <String, dynamic>{};

    _nameCtrl.text = alloc['farmerName']?.toString() ?? '';
    final String unit =
        alloc['unit']?.toString() ?? found['unit']?.toString() ?? 'ml';
    _selectedUnit = unit;
    _qtyCtrl.text = ((alloc['qty'] as num?) ?? 0).toString();
    _rateCtrl.text = ((alloc['rate'] as num?) ?? 0).toString();
    _origAllocDate = parseFlexibleDate(
      (alloc['allocatedOn'] ?? alloc['date'])?.toString(),
    );
    _allocDate = _origAllocDate ?? DateTime.now();
    _dateTouched = false;
    _saleLines = await loadMedicineSaleLines(widget.medicineId);

    if (mounted) {
      setState(() {
        _med = found;
        _alloc = alloc;
        _isLoading = false;
      });
    }
  }

  double _availForEdit() {
    final String baseUnit = _med!['unit']?.toString() ?? 'ml';
    final double totalBase = (_med!['totalBaseQty'] as num?)?.toDouble() ?? 0.0;
    final allocs = List<Map<String, dynamic>>.from(
      (_med!['allocations'] as List<dynamic>?)?.map(
            (e) => Map<String, dynamic>.from(e as Map),
          ) ??
          [],
    );
    double allocElsewhere = 0;
    for (int i = 0; i < allocs.length; i++) {
      if (i == widget.allocIndex) continue;
      allocElsewhere +=
          (allocs[i]['qtyInBaseUnit'] as num?)?.toDouble() ??
          (allocs[i]['qty'] as num?)?.toDouble() ??
          0.0;
    }
    final double availBase = totalBase - allocElsewhere;
    return convertFromBase(availBase, baseUnit, _selectedUnit) ?? availBase;
  }

  Future<void> _save() async {
    final String baseUnit = _med!['unit']?.toString() ?? 'ml';
    final double qty = double.tryParse(_qtyCtrl.text) ?? 0.0;
    final double qtyBase = convertToBase(qty, _selectedUnit, baseUnit) ?? qty;
    final double avail = _availForEdit();

    if (qty > avail) {
      Get.snackbar(
        'Error',
        'Sirf ${avail.toStringAsFixed(2)} $baseUnit available hai.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    final String? stockJson = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    List<dynamic> all = [];
    if (stockJson != null) {
      try {
        all = json.decode(stockJson);
      } catch (_) {}
    }
    final int medIdx = all.indexWhere(
      (m) => m['id']?.toString() == widget.medicineId,
    );
    if (medIdx == -1) return;
    final Map medMap = all[medIdx] as Map;
    final List<dynamic> allocList = (medMap['allocations'] as List?) ?? [];
    if (widget.allocIndex < 0 || widget.allocIndex >= allocList.length) return;
    final Map<String, dynamic> oldAlloc = Map<String, dynamic>.from(
      allocList[widget.allocIndex] as Map,
    );
    final String oldAllocatedOn = oldAlloc['allocatedOn']?.toString() ?? '';
    final String newAllocatedOn = _dateTouched
        ? mergePickedDate(_allocDate, _origAllocDate).toIso8601String()
        : oldAllocatedOn;

    // Ek hi session (same groupId) mein allocate hui baaki medicines — date
    // badli to wo bhi saath badlengi (batch mein ek hi din ki entries hain).
    final String groupId = oldAlloc['groupId']?.toString() ?? '';
    final String farmerId = oldAlloc['farmerId']?.toString() ?? '';
    final List<List<int>> peers = []; // [medIdx, allocIdx]
    if (_dateTouched) {
      for (int mi = 0; mi < all.length; mi++) {
        final list = (all[mi]['allocations'] as List?) ?? [];
        for (int ai = 0; ai < list.length; ai++) {
          if (mi == medIdx && ai == widget.allocIndex) continue;
          final Map a = list[ai] as Map;
          final bool same = groupId.isNotEmpty
              ? a['groupId']?.toString() == groupId
              : (farmerId.isNotEmpty &&
                    oldAllocatedOn.isNotEmpty &&
                    a['farmerId']?.toString() == farmerId &&
                    (a['allocatedOn']?.toString() ?? '') == oldAllocatedOn);
          if (same) peers.add([mi, ai]);
        }
      }
    }

    // ✅ Date-wise stock check (is allocation + saath ke peers)
    final List<String> shortLines = [];
    {
      final Map<String, dynamic> selfNew = {
        ...oldAlloc,
        'qty': qty,
        'qtyInBaseUnit': qtyBase,
        'allocatedOn': newAllocatedOn,
      };
      final msg = medicineShortageMessage(
        Map<String, dynamic>.from(medMap),
        _saleLines,
        replaceAllocIndex: widget.allocIndex,
        newAlloc: selfNew,
      );
      if (msg != null) shortLines.add(msg);
      for (final pr in peers) {
        final Map pm = all[pr[0]] as Map;
        final Map<String, dynamic> peerNew = Map<String, dynamic>.from(
          (pm['allocations'] as List)[pr[1]] as Map,
        );
        peerNew['allocatedOn'] = newAllocatedOn;
        final peerSales = await loadMedicineSaleLines(
          pm['id']?.toString() ?? '',
        );
        final pmsg = medicineShortageMessage(
          Map<String, dynamic>.from(pm),
          peerSales,
          replaceAllocIndex: pr[1],
          newAlloc: peerNew,
        );
        if (pmsg != null) shortLines.add(pmsg);
      }
    }
    if (shortLines.isNotEmpty) {
      if (!mounted) return;
      final bool goAhead = await confirmStockShortage(
        context: context,
        lines: shortLines,
      );
      if (!goAhead) return;
    }

    allocList[widget.allocIndex] = {
      ...oldAlloc,
      'farmerName': _nameCtrl.text.trim(),
      'qty': qty,
      'unit': _selectedUnit,
      'qtyInBaseUnit': qtyBase,
      'rate': double.tryParse(_rateCtrl.text) ?? 0.0,
      if (_dateTouched) 'allocatedOn': newAllocatedOn,
      'editedOn': DateTime.now().toIso8601String(),
    };
    medMap['allocations'] = allocList;
    if (_dateTouched) {
      for (final pr in peers) {
        final Map a = (all[pr[0]]['allocations'] as List)[pr[1]] as Map;
        a['allocatedOn'] = newAllocatedOn;
      }
    }
    await CompanyStore.instance.setString(
      'medicineStockList',
      json.encode(all),
    );

    // ✅ Date badli aur farmer ke batch se linked hai → batch ki us din ki
    // medicine entries (source = medicineAllocation) ki date bhi sync karo.
    final String batchId = oldAlloc['batchId']?.toString() ?? '';
    if (_dateTouched && batchId.isNotEmpty && oldAllocatedOn.isNotEmpty) {
      try {
        final farmers = await CompanyStore.instance.getJsonList(
          'companyFarmers',
        );
        bool farmersChanged = false;
        for (final f in farmers) {
          final bl = f['batches'];
          if (bl is! List) continue;
          for (final b in bl) {
            if (b is! Map || b['batchId']?.toString() != batchId) continue;
            final de = b['dailyEntries'];
            if (de is! List) continue;
            for (final e in de) {
              if (e is Map &&
                  e['source'] == 'medicineAllocation' &&
                  e['timestamp']?.toString() == oldAllocatedOn) {
                e['date'] = formatDateForBatch(newAllocatedOn);
                e['timestamp'] = newAllocatedOn;
                farmersChanged = true;
              }
            }
          }
        }
        if (farmersChanged) {
          await CompanyStore.instance.saveJsonList('companyFarmers', farmers);
        }
      } catch (e) {
        debugPrint('Medicine batch entry date sync fail: $e');
      }
    }
    if (!mounted) return;
    Get.back(result: true);
    Get.snackbar(
      'Updated ✅',
      'Allocation update ho gaya',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
  }

  Future<void> _delete() async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Karein?'),
        content: const Text(
          'Kya aap is allocation ko delete karna chahte hain?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('No'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Yes, Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final String? stockJson = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    List<dynamic> all = [];
    if (stockJson != null) {
      try {
        all = json.decode(stockJson);
      } catch (_) {}
    }
    for (int i = 0; i < all.length; i++) {
      if (all[i]['id']?.toString() == widget.medicineId) {
        List<dynamic> allocList = all[i]['allocations'] ?? [];
        if (widget.allocIndex >= 0 && widget.allocIndex < allocList.length) {
          allocList.removeAt(widget.allocIndex);
        }
        all[i]['allocations'] = allocList;
        break;
      }
    }
    await CompanyStore.instance.setString(
      'medicineStockList',
      json.encode(all),
    );
    Get.back(result: true);
    Get.snackbar(
      'Deleted 🗑️',
      'Allocation delete ho gaya',
      backgroundColor: Colors.red,
      colorText: Colors.white,
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _qtyCtrl.dispose();
    _rateCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_med == null) {
      return Scaffold(
        appBar: AppBar(backgroundColor: Colors.teal.shade700),
        body: const Center(child: Text('Medicine nahi mila.')),
      );
    }

    final String name = _med!['name']?.toString() ?? '-';
    final String baseUnit = _med!['unit']?.toString() ?? 'ml';
    final double weightedAvgCost =
        (_med!['weightedAvgCost'] as num?)?.toDouble() ?? 0.0;
    final double qty = double.tryParse(_qtyCtrl.text) ?? 0.0;
    final double qtyBase = convertToBase(qty, _selectedUnit, baseUnit) ?? qty;
    final double rate = double.tryParse(_rateCtrl.text) ?? 0.0;
    final bool isOver = _isEditMode && qty > _availForEdit();
    final double totalCost = qtyBase * weightedAvgCost;
    final double totalBilling = qtyBase * rate;
    final double profit = totalBilling - totalCost;
    final bool hasCalc = qty > 0 && rate > 0;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.teal.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: Text(
          _isEditMode ? 'Edit Allocation' : 'Farmer Allocation',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 16,
          ),
        ),
        actions: [
          PermissionGate(
            moduleId: 'medicineAllocation2',
            action: 'edit',
            child: IconButton(
              icon: Icon(
                _isEditMode ? Icons.close_rounded : Icons.edit_rounded,
                color: Colors.white,
              ),
              onPressed: () => setState(() => _isEditMode = !_isEditMode),
            ),
          ),
          PermissionGate(
            moduleId: 'medicineAllocation2',
            action: 'delete',
            child: IconButton(
              icon: const Icon(Icons.delete_rounded, color: Colors.white),
              onPressed: _delete,
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.teal.shade100,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '💊 $name',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Colors.teal.shade900,
                ),
              ),
            ),
            // ✅ NEW: Batch ID badge — jis farmer-batch mein ye medicine gaya
            if (_alloc?['batchId']?.toString().isNotEmpty ?? false) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.purple.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.purple.shade200),
                ),
                child: Text(
                  '🏷️ Batch: ${_alloc!['batchId']}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.purple.shade800,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            // ✅ NEW: Allocation Date (edit mode mein badal sakte hain)
            buildDatePickerField(
              context: context,
              selectedDate: _allocDate,
              label: 'Allocation Date',
              enabled: _isEditMode,
              onChanged: (d) => setState(() {
                _allocDate = d;
                _dateTouched = true;
              }),
            ),
            if (_isEditMode && _dateTouched)
              Builder(
                builder: (_) {
                  final String? msg = medicineShortageMessage(
                    _med!,
                    _saleLines,
                    replaceAllocIndex: widget.allocIndex,
                    newAlloc: {
                      ...?_alloc,
                      'qty': qty,
                      'qtyInBaseUnit': qtyBase,
                      'allocatedOn': mergePickedDate(
                        _allocDate,
                        _origAllocDate,
                      ).toIso8601String(),
                    },
                  );
                  if (msg == null) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '⛔ $msg',
                      style: TextStyle(
                        color: Colors.red.shade800,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  );
                },
              ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameCtrl,
              enabled: _isEditMode,
              decoration: InputDecoration(
                labelText: 'Farmer Ka Naam',
                prefixIcon: const Icon(Icons.person_rounded),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 16),

            // Unit select (edit mode only)
            if (_isEditMode) ...[
              const Text(
                'Unit:',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: kMedicineUnits.map((u) {
                  final bool enabled = canConvert(u, baseUnit);
                  return ChoiceChip(
                    label: Text(u),
                    selected: _selectedUnit == u,
                    onSelected: enabled
                        ? (v) {
                            if (v) setState(() => _selectedUnit = u);
                          }
                        : null,
                    selectedColor: Colors.teal.shade700,
                    labelStyle: TextStyle(
                      color: enabled
                          ? (_selectedUnit == u ? Colors.white : Colors.black87)
                          : Colors.grey,
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
            ],

            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isOver ? Colors.red.shade50 : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isOver ? Colors.red.shade300 : Colors.grey.shade300,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '💊 $name',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: Colors.teal.shade900,
                        ),
                      ),
                      if (_isEditMode)
                        Text(
                          'Max: ${_availForEdit().toStringAsFixed(2)} $_selectedUnit',
                          style: TextStyle(
                            fontSize: 11,
                            color: isOver
                                ? Colors.red.shade700
                                : Colors.green.shade700,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                    ],
                  ),
                  if (weightedAvgCost > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 3, bottom: 3),
                      child: Text(
                        'Avg Cost: ₹${weightedAvgCost.toStringAsFixed(2)} / $baseUnit',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _qtyCtrl,
                          enabled: _isEditMode,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'Qty ($_selectedUnit)',
                            isDense: true,
                            errorText: isOver
                                ? 'Max ${_availForEdit().toStringAsFixed(2)}'
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _rateCtrl,
                          enabled: _isEditMode,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'Rate (₹/$_selectedUnit)',
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_selectedUnit != baseUnit && qty > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '= ${qtyBase.toStringAsFixed(3)} $baseUnit',
                        style: TextStyle(
                          fontSize: 11,
                          color: Colors.teal.shade700,
                        ),
                      ),
                    ),
                  if (hasCalc) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: profit >= 0
                            ? Colors.teal.shade50
                            : Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: profit >= 0
                              ? Colors.teal.shade200
                              : Colors.orange.shade200,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Cost: ₹${totalCost.toStringAsFixed(0)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black54,
                            ),
                          ),
                          Text(
                            'Bill: ₹${totalBilling.toStringAsFixed(0)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black54,
                            ),
                          ),
                          Text(
                            profit >= 0
                                ? '📈 +₹${profit.toStringAsFixed(0)}'
                                : '📉 -₹${profit.abs().toStringAsFixed(0)}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: profit >= 0
                                  ? Colors.teal.shade800
                                  : Colors.orange.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),

            if (_alloc?['allocatedByName'] != null &&
                (_alloc!['allocatedByName'] as String).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '👤 ${_alloc!['allocatedByRole'] ?? ''}: ${_alloc!['allocatedByName']}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ),
            if (_alloc?['allocatedOn'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '🕒 ${formatHistoryDateTime(_alloc!['allocatedOn']?.toString())}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                ),
              ),

            if (_isEditMode) ...[
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green.shade700,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text(
                    'Save Changes',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 👨‍🌾 CENTRAL ALLOCATE MEDICINE TO FARMER SCREEN
// Ek farmer ko ek baar mein multiple medicines allocate karo
// ═══════════════════════════════════════════════════════════════════════════
class AllocateMedicineToFarmerScreen extends StatefulWidget {
  final List<Map<String, dynamic>> medicines;
  final Map<String, double> availBaseQty; // mId → available base qty

  const AllocateMedicineToFarmerScreen({
    super.key,
    required this.medicines,
    required this.availBaseQty,
  });

  @override
  State<AllocateMedicineToFarmerScreen> createState() =>
      _AllocateMedicineToFarmerScreenState();
}

class _AllocateMedicineToFarmerScreenState
    extends State<AllocateMedicineToFarmerScreen> {
  // Farmer search
  final _farmerSearchCtrl = TextEditingController();
  String? _selectedFarmer;
  String? _selectedFarmerId; // ✅ NEW: batch link/create ke liye
  Map<String, String> _farmerDisplayToId = {}; // ✅ NEW
  bool _dropdownVisible = false;
  List<String> _farmerOptions = [];
  DateTime _selectedAllocDate = DateTime.now(); // ✅ NEW

  // Medicine search — poore lots ki list yahin available rehti hai,
  // lekin form sirf usi medicine ka dikhta hai jise search karke choose kiya ho
  // [{med, saleUnit, qtyCtrl}]
  List<Map<String, dynamic>> _medicineRows = [];
  final _medicineSearchCtrl = TextEditingController();
  bool _medicineDropdownVisible = false;
  // Indices (in _medicineRows) jo user ne search karke select kiye hain —
  // ek se zyada medicine bhi ek hi farmer ko diya ja sakta hai, isliye List hai
  List<int> _selectedIndices = [];

  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _init();
    // ✅ FIX: Pehle yahan _farmerSearchCtrl.addListener() tha jo controller
    // ki HAR .text change par fire hota tha — including jab dropdown se
    // farmer select karne par hum khud `_farmerSearchCtrl.text = option;`
    // set karte the! Isse listener turant _selectedFarmer/_selectedFarmerId
    // ko wapas null kar deta tha (race condition), aur Save button hamesha
    // "Farmer Select Karein" bolta rehta tha chahe farmer select kiya ho.
    // Ab TextField ke `onChanged` (neeche) mein hi reset hota hai — wo sirf
    // real typing par fire hota hai, programmatic assignment par nahi.
    _medicineSearchCtrl.addListener(
      () => setState(() {
        _medicineDropdownVisible = _medicineSearchCtrl.text.isNotEmpty;
      }),
    );
  }

  Future<void> _init() async {
    // Load farmers
    List<dynamic> rawFarmers = await CompanyStore.instance.getJsonList(
      'companyFarmers',
    );
    final farmers = rawFarmers.map((f) {
      return '${f['name'] ?? 'Unknown'} - ${f['phone'] ?? ''} - ${f['district'] ?? ''}';
    }).toList();
    // ✅ NEW: display-string → farmerId map
    final Map<String, String> displayToId = {};
    for (int fi = 0; fi < rawFarmers.length; fi++) {
      displayToId[farmers[fi]] = rawFarmers[fi]['id']?.toString() ?? '';
    }

    // Build medicine rows — only those with available qty > 0
    final rows = <Map<String, dynamic>>[];
    for (final med in widget.medicines) {
      final String mId = med['id']?.toString() ?? '';
      final double avail = widget.availBaseQty[mId] ?? 0.0;
      if (avail <= 0) continue;
      final String bu = med['unit']?.toString() ?? 'unit';
      rows.add({
        'med': med,
        'mId': mId,
        'saleUnit': bu, // default = base unit
        'qtyCtrl': TextEditingController(),
      });
    }

    if (mounted) {
      setState(() {
        _farmerOptions = farmers;
        _farmerDisplayToId = displayToId;
        _medicineRows = rows;
        _isLoading = false;
      });
    }
  }

  @override
  void dispose() {
    _farmerSearchCtrl.dispose();
    _medicineSearchCtrl.dispose();
    for (final row in _medicineRows) {
      (row['qtyCtrl'] as TextEditingController).dispose();
    }
    super.dispose();
  }

  // Total bill preview — sirf selected (search se chuni gayi) medicines ka
  double _totalBill() {
    double total = 0;
    for (final idx in _selectedIndices) {
      final row = _medicineRows[idx];
      final med = row['med'] as Map<String, dynamic>;
      final String bu = med['unit']?.toString() ?? '';
      final String su = row['saleUnit']?.toString() ?? bu;
      final double qty =
          double.tryParse((row['qtyCtrl'] as TextEditingController).text) ?? 0;
      final double qb = convertToBase(qty, su, bu) ?? qty;
      final double fRatePB =
          (med['currentFarmerRate'] as num?)?.toDouble() ?? 0;
      total += qb * fRatePB;
    }
    return total;
  }

  Future<void> _save() async {
    final String farmerName = (_selectedFarmer ?? _farmerSearchCtrl.text)
        .trim();
    if (farmerName.isEmpty) {
      Get.snackbar(
        'Error',
        'Farmer select karein',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    // Check at least one medicine search karke select ki gayi hai
    if (_selectedIndices.isEmpty) {
      Get.snackbar(
        'Error',
        'Kam se kam ek medicine search karke select karein',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    // Check at least one qty entered (selected medicines mein se)
    final hasAny = _selectedIndices.any((idx) {
      final row = _medicineRows[idx];
      final double qty =
          double.tryParse((row['qtyCtrl'] as TextEditingController).text) ?? 0;
      return qty > 0;
    });
    if (!hasAny) {
      Get.snackbar(
        'Error',
        'Kam se kam ek medicine ki qty dalein',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    // Validate each selected row
    for (final idx in _selectedIndices) {
      final row = _medicineRows[idx];
      final med = row['med'] as Map<String, dynamic>;
      final String mId = row['mId']?.toString() ?? '';
      final String bu = med['unit']?.toString() ?? '';
      final String su = row['saleUnit']?.toString() ?? bu;
      final double qty =
          double.tryParse((row['qtyCtrl'] as TextEditingController).text) ?? 0;
      if (qty <= 0) continue; // skip empty rows
      final double qb = convertToBase(qty, su, bu) ?? qty;
      final double avail = widget.availBaseQty[mId] ?? 0;
      if (qb > avail) {
        final double av = convertFromBase(avail, bu, su) ?? avail;
        Get.snackbar(
          'Error',
          '${med['name']}: sirf ${av.toStringAsFixed(2)} $su available hai',
          backgroundColor: Colors.red,
          colorText: Colors.white,
        );
        return;
      }
    }

    // ✅ NEW: farmerId zaroori hai batch link karne ke liye
    if (_selectedFarmerId == null || _selectedFarmerId!.isEmpty) {
      Get.snackbar(
        'Farmer Select Karein ⚠️',
        'Kripya dropdown list se hi farmer select karein.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    // ✅ NEW: Farmer ka batch dhoondo (running ya back/completed)
    List<Map<String, dynamic>> farmersForBatch = await CompanyStore.instance
        .getJsonList('companyFarmers');
    Map<String, dynamic>? farmerMap;
    int farmerIdxInList = -1;
    for (int fi = 0; fi < farmersForBatch.length; fi++) {
      if (farmersForBatch[fi]['id']?.toString() == _selectedFarmerId) {
        farmerMap = Map<String, dynamic>.from(farmersForBatch[fi]);
        farmerIdxInList = fi;
        break;
      }
    }
    if (farmerMap == null) {
      Get.snackbar(
        'Error',
        'Farmer record nahi mila.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    String? linkedBatchId;
    final runningBatch = findRunningBatch(farmerMap);
    if (runningBatch != null) {
      linkedBatchId = runningBatch['batchId']?.toString();
    } else {
      final completedBatches = findCompletedBatches(farmerMap);
      final String? choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          title: const Text('Batch Nahi Mila ⚠️'),
          content: Text(
            '$farmerName ka koi RUNNING batch nahi hai.\n\n'
            'Kya ye medicine kisi NAYE batch ke liye hai (jo abhi banega), '
            'ya kisi PURANE (completed) batch ke liye hai?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            if (completedBatches.isNotEmpty)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'old'),
                child: const Text('Purane Batch Ka'),
              ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, 'new'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
              ),
              child: const Text(
                'Naya Batch',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );

      if (choice == null || choice == 'cancel') return;

      if (choice == 'old') {
        final Map<String, dynamic>?
        picked = await showDialog<Map<String, dynamic>>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Batch Chuniye'),
            content: SizedBox(
              width: double.maxFinite,
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: completedBatches.length,
                itemBuilder: (c, bi) {
                  final b = completedBatches[bi];
                  return ListTile(
                    title: Text(b['batchId']?.toString() ?? '-'),
                    subtitle: Text(
                      '${b['chicksCount']} chicks | ${b['startDate'] ?? ''}',
                    ),
                    onTap: () => Navigator.pop(ctx, b),
                  );
                },
              ),
            ),
          ),
        );
        if (picked == null) return;
        linkedBatchId = picked['batchId']?.toString();
      }
      // choice == 'new' → linkedBatchId null hi rahega (purana behavior)
    }

    // ✅ NEW: Date-wise stock kam ho to STRONG warning
    {
      final List<String> shortLines = [];
      for (final idx in _selectedIndices) {
        final row = _medicineRows[idx];
        final med = row['med'] as Map<String, dynamic>;
        final String mId = row['mId']?.toString() ?? '';
        final String bu = med['unit']?.toString() ?? '';
        final String su = row['saleUnit']?.toString() ?? bu;
        final double qty =
            double.tryParse((row['qtyCtrl'] as TextEditingController).text) ??
            0;
        if (qty <= 0) continue;
        final double qb = convertToBase(qty, su, bu) ?? qty;
        final saleLines = await loadMedicineSaleLines(mId);
        final msg = medicineShortageMessage(
          med,
          saleLines,
          addAlloc: {
            'qty': qty,
            'qtyInBaseUnit': qb,
            'allocatedOn': _selectedAllocDate.toIso8601String(),
          },
        );
        if (msg != null) shortLines.add(msg);
      }
      if (shortLines.isNotEmpty) {
        if (!mounted) return;
        final bool goAhead = await confirmStockShortage(
          context: context,
          lines: shortLines,
        );
        if (!goAhead) return;
      }
    }

    final String byName = await SessionService.currentName ?? '';
    final String byRole = await SessionService.currentRole ?? '';
    final String allocId = DateTime.now().millisecondsSinceEpoch.toString();
    final String allocDate = _selectedAllocDate.toIso8601String();

    // Load stock
    final String? sj = await CompanyStore.instance.getString(
      'medicineStockList',
    );
    List<dynamic> all = sj != null ? json.decode(sj) : [];

    // Add allocation entry to each selected medicine that has qty > 0
    for (final idx in _selectedIndices) {
      final row = _medicineRows[idx];
      final med = row['med'] as Map<String, dynamic>;
      final String mId = row['mId']?.toString() ?? '';
      final String bu = med['unit']?.toString() ?? '';
      final String su = row['saleUnit']?.toString() ?? bu;
      final double qty =
          double.tryParse((row['qtyCtrl'] as TextEditingController).text) ?? 0;
      if (qty <= 0) continue;
      final double qb = convertToBase(qty, su, bu) ?? qty;
      final double fRatePB =
          (med['currentFarmerRate'] as num?)?.toDouble() ?? 0;
      final double fRateSu = pricePerUnit(fRatePB, bu, su) ?? fRatePB;

      for (int i = 0; i < all.length; i++) {
        if (all[i]['id']?.toString() == mId) {
          List<dynamic> allocs = all[i]['allocations'] ?? [];
          allocs.add({
            'id': '$allocId-$mId',
            'groupId': allocId, // same group = same allocation session
            'farmerName': farmerName,
            'farmerId': _selectedFarmerId, // ✅ NEW
            'batchId': linkedBatchId, // ✅ NEW: is batch ko gaya
            'qty': qty,
            'unit': su,
            'qtyInBaseUnit': qb,
            'rate': fRateSu,
            'ratePerBase': fRatePB,
            // ✅ NEW: Is waqt ka actual purchase avg cost (per base unit)
            // snapshot karke save karo — taaki baad mein naye medicine
            // purchase se is batch ka calculated income retroactively na
            // badle (report screen isi field ko cost basis maanega).
            'costAtAllocation':
                (all[i]['weightedAvgCost'] as num?)?.toDouble() ?? 0.0,
            'allocatedOn': allocDate,
            'allocatedByName': byName,
            'allocatedByRole': byRole,
          });
          all[i]['allocations'] = allocs;
          break;
        }
      }

      // ✅ NEW: Agar batch mila (running ya back), to us batch ki
      // dailyEntries mein seedha medicine-entry add karo — taaki
      // Batch Tracking Details/Data Sheet mein wahi se dikhe.
      if (linkedBatchId != null && farmerIdxInList >= 0) {
        final target = farmersForBatch[farmerIdxInList];
        for (var b in (target['batches'] ?? [])) {
          if (b['batchId']?.toString() == linkedBatchId) {
            final DateTime now = _selectedAllocDate; // ✅ NEW
            final dateStr =
                '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
            b['dailyEntries'] ??= [];
            b['dailyEntries'].add({
              'type': 'medicine',
              'date': dateStr,
              'medicineName': med['name'] ?? '',
              'quantity': qty,
              'unit': su,
              'price': qb * fRatePB,
              'stockLinked': true,
              'enteredBy': byRole,
              'timestamp': now.toIso8601String(),
              'source': 'medicineAllocation',
            });
            break;
          }
        }
      }
    }

    if (linkedBatchId != null) {
      await CompanyStore.instance.saveJsonList(
        'companyFarmers',
        farmersForBatch,
      );
    }

    await CompanyStore.instance.setString(
      'medicineStockList',
      json.encode(all),
    );
    // Multiple medicine allocation save ke baad
    ActivityLogger.log(
      actionType: 'ALLOCATE',
      module: 'Medicine',
      message: 'Farmer "$farmerName" ko multiple medicines allocate ki gayin.',
    );
    Get.back(result: true);
    Get.snackbar(
      'Allocated ✅',
      '$farmerName ko medicines allocate ho gayi',
      backgroundColor: Colors.green,
      colorText: Colors.white,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final double bill = _totalBill();
    final bool hasAvail = _medicineRows.isNotEmpty;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.orange.shade700,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new_rounded,
            color: Colors.white,
          ),
          onPressed: () => Get.back(),
        ),
        title: const Row(
          children: [
            Text('👨‍🌾', style: TextStyle(fontSize: 18)),
            SizedBox(width: 8),
            Text(
              'Allocate to Farmer',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ✅ NEW: Allocation Date — default aaj
                  buildDatePickerField(
                    context: context,
                    selectedDate: _selectedAllocDate,
                    label: 'Allocation Date',
                    onChanged: (d) => setState(() => _selectedAllocDate = d),
                  ),
                  const SizedBox(height: 20),

                  // ── Farmer search ──
                  const Text(
                    '👨‍🌾 Farmer Select Karein',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _farmerSearchCtrl,
                    decoration: InputDecoration(
                      hintText: 'Naam, Mobile ya Jagah se search karein...',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _selectedFarmer != null
                          ? const Icon(
                              Icons.check_circle_rounded,
                              color: Colors.green,
                            )
                          : null,
                      filled: true,
                      fillColor: Colors.white,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: Colors.orange.shade200),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: Colors.orange.shade600,
                          width: 2,
                        ),
                      ),
                      helperText: _selectedFarmer != null
                          ? '✅ $_selectedFarmer'
                          : null,
                      helperMaxLines: 2,
                    ),
                    onChanged: (_) => setState(() {
                      _dropdownVisible = _farmerSearchCtrl.text.isNotEmpty;
                      _selectedFarmer = null;
                      _selectedFarmerId = null;
                    }),
                  ),

                  // Dropdown
                  if (_dropdownVisible &&
                      _farmerSearchCtrl.text.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 160),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.orange.shade200),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.07),
                            blurRadius: 6,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Builder(
                        builder: (cx) {
                          final q = _farmerSearchCtrl.text.toLowerCase();
                          final filtered = _farmerOptions
                              .where((f) => f.toLowerCase().contains(q))
                              .toList();
                          if (filtered.isEmpty) {
                            return const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text(
                                'Koi farmer nahi mila',
                                style: TextStyle(color: Colors.grey),
                              ),
                            );
                          }
                          return ListView.builder(
                            shrinkWrap: true,
                            itemCount: filtered.length,
                            itemBuilder: (cx2, fi) => InkWell(
                              onTap: () => setState(() {
                                _selectedFarmer = filtered[fi];
                                _selectedFarmerId =
                                    _farmerDisplayToId[filtered[fi]];
                                _farmerSearchCtrl.text = filtered[fi];
                                _dropdownVisible = false;
                              }),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Text(
                                  filtered[fi],
                                  style: const TextStyle(fontSize: 13),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],

                  const SizedBox(height: 24),

                  // ── Medicine search + selected rows ──
                  if (!hasAvail)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Center(
                        child: Text(
                          '⚠️ Koi medicine available nahi hai.\nPehle purchase karein.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.orange.shade800,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    )
                  else ...[
                    const Text(
                      '💊 Medicine Select Karein',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _medicineSearchCtrl,
                      decoration: InputDecoration(
                        hintText: 'Naam ya nickname se search karein...',
                        prefixIcon: const Icon(Icons.search_rounded),
                        filled: true,
                        fillColor: Colors.white,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: Colors.orange.shade200),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: Colors.orange.shade600,
                            width: 2,
                          ),
                        ),
                      ),
                    ),

                    // Search dropdown — sirf abhi tak select na ki gayi medicines
                    if (_medicineDropdownVisible &&
                        _medicineSearchCtrl.text.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 200),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.orange.shade200),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.07),
                              blurRadius: 6,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Builder(
                          builder: (cx) {
                            final q = _medicineSearchCtrl.text.toLowerCase();
                            final List<int> filtered = [];
                            for (int i = 0; i < _medicineRows.length; i++) {
                              if (_selectedIndices.contains(i)) continue;
                              final med =
                                  _medicineRows[i]['med']
                                      as Map<String, dynamic>;
                              final String name =
                                  (med['name']?.toString() ?? '').toLowerCase();
                              final String nick =
                                  (med['nickName']?.toString() ?? '')
                                      .toLowerCase();
                              if (name.contains(q) || nick.contains(q)) {
                                filtered.add(i);
                              }
                            }
                            if (filtered.isEmpty) {
                              return const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text(
                                  'Koi medicine nahi mili',
                                  style: TextStyle(color: Colors.grey),
                                ),
                              );
                            }
                            return ListView.builder(
                              shrinkWrap: true,
                              itemCount: filtered.length,
                              itemBuilder: (cx2, fi) {
                                final idx = filtered[fi];
                                final med =
                                    _medicineRows[idx]['med']
                                        as Map<String, dynamic>;
                                final String name =
                                    med['name']?.toString() ?? '-';
                                final String nick =
                                    med['nickName']?.toString() ?? '';
                                return InkWell(
                                  onTap: () => setState(() {
                                    _selectedIndices.add(idx);
                                    _medicineSearchCtrl.clear();
                                    _medicineDropdownVisible = false;
                                  }),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    child: Row(
                                      children: [
                                        const Text(
                                          '💊',
                                          style: TextStyle(fontSize: 14),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                name,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              if (nick.isNotEmpty)
                                                Text(
                                                  '"$nick"',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: Colors.grey.shade600,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],

                    const SizedBox(height: 16),

                    // ── Selected medicines ke fill-forms ──
                    if (_selectedIndices.isEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          'Upar search karke medicine choose karein — usi ka fill karne ka form yahan aayega.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 12,
                          ),
                        ),
                      )
                    else
                      ..._selectedIndices
                          .map((idx) => _medicineRow(idx))
                          .toList(),
                  ],

                  const SizedBox(height: 16),

                  // ── Bill preview ──
                  if (bill > 0)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.orange.shade200),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Total Farmer Bill:',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          Text(
                            '₹${bill.toStringAsFixed(2)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: Colors.black87,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),

          // ── Save button ──
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            color: Colors.white,
            child: SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: hasAvail ? _save : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange.shade700,
                  disabledBackgroundColor: Colors.grey.shade300,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text(
                  'Save Allocation',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _medicineRow(int index) {
    final row = _medicineRows[index];
    final med = row['med'] as Map<String, dynamic>;
    final String mId = row['mId']?.toString() ?? '';
    final String bu = med['unit']?.toString() ?? 'unit';
    final String su = row['saleUnit']?.toString() ?? bu;
    final String name = med['name']?.toString() ?? '-';
    final String nick = med['nickName']?.toString() ?? '';
    final double fRatePB = (med['currentFarmerRate'] as num?)?.toDouble() ?? 0;
    final double avgCostPB = (med['weightedAvgCost'] as num?)?.toDouble() ?? 0;
    final double availBase = widget.availBaseQty[mId] ?? 0;
    final double availSu = convertFromBase(availBase, bu, su) ?? availBase;

    final qCtrl = row['qtyCtrl'] as TextEditingController;
    final double qty = double.tryParse(qCtrl.text) ?? 0;
    final double qb = convertToBase(qty, su, bu) ?? qty;
    final bool isOver = qb > availBase && availBase >= 0;

    // Rate in sale unit (CORRECT price conversion)
    final double fRateSu = pricePerUnit(fRatePB, bu, su) ?? fRatePB;
    final double costSu = pricePerUnit(avgCostPB, bu, su) ?? avgCostPB;
    final double itemBill = qb * fRatePB;
    final double itemCost = qb * avgCostPB;
    final double itemProf = itemBill - itemCost;
    final bool hasCalc = qty > 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: qty > 0 ? Colors.white : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isOver
              ? Colors.red.shade300
              : qty > 0
              ? Colors.orange.shade300
              : Colors.grey.shade300,
          width: qty > 0 ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: qty > 0 ? Colors.orange.shade50 : Colors.grey.shade100,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(12),
                topRight: Radius.circular(12),
              ),
            ),
            child: Row(
              children: [
                const Text('💊', style: TextStyle(fontSize: 16)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: qty > 0
                              ? Colors.orange.shade900
                              : Colors.grey.shade600,
                        ),
                      ),
                      if (nick.isNotEmpty)
                        Text(
                          '"$nick"',
                          style: TextStyle(
                            fontSize: 11,
                            color: qty > 0
                                ? Colors.orange.shade700
                                : Colors.grey.shade500,
                          ),
                        ),
                    ],
                  ),
                ),
                // Available badge
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.green.shade200),
                  ),
                  child: Text(
                    '${availSu.toStringAsFixed(2)} $su left',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Colors.green.shade700,
                    ),
                  ),
                ),
                // Remove — galti se select ho gayi ho to hata sakein
                IconButton(
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: Colors.grey.shade500,
                  ),
                  tooltip: 'Hatayein',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    qCtrl.clear();
                    _selectedIndices.remove(index);
                  }),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Unit chips
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: kMedicineUnits.map((u) {
                    final bool enabled = canConvert(u, bu);
                    return ChoiceChip(
                      label: Text(u, style: const TextStyle(fontSize: 11)),
                      selected: su == u,
                      onSelected: enabled
                          ? (v) {
                              if (!v) return;
                              setState(() {
                                _medicineRows[index]['saleUnit'] = u;
                                // Reset qty on unit change to avoid confusion
                                qCtrl.clear();
                              });
                            }
                          : null,
                      selectedColor: Colors.orange.shade700,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 0,
                      ),
                      labelStyle: TextStyle(
                        color: !enabled
                            ? Colors.grey.shade400
                            : su == u
                            ? Colors.white
                            : Colors.black87,
                      ),
                    );
                  }).toList(),
                ),

                const SizedBox(height: 10),

                // Qty + farmer rate info
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: qCtrl,
                        onChanged: (_) => setState(() {}),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Qty ($su)',
                          isDense: true,
                          errorText: isOver
                              ? 'Max ${availSu.toStringAsFixed(2)}'
                              : null,
                          helperText: fRateSu > 0
                              ? 'Rate: ₹${fRateSu.toStringAsFixed(2)} / $su'
                              : null,
                          helperStyle: const TextStyle(
                            fontSize: 10,
                            color: Colors.black45,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                    // Cost per unit info
                    if (costSu > 0) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Cost / $su',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                              Text(
                                '₹${costSu.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),

                // Conversion display
                if (su != bu && qty > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '= ${qb.toStringAsFixed(3)} $bu',
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.orange.shade700,
                      ),
                    ),
                  ),

                // Mini P&L
                if (hasCalc) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: itemProf >= 0
                          ? Colors.teal.shade50
                          : Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: itemProf >= 0
                            ? Colors.teal.shade200
                            : Colors.orange.shade200,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Cost: ₹${itemCost.toStringAsFixed(0)}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black54,
                          ),
                        ),
                        Text(
                          'Bill: ₹${itemBill.toStringAsFixed(0)}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.black54,
                          ),
                        ),
                        Text(
                          itemProf >= 0
                              ? '📈 +₹${itemProf.toStringAsFixed(0)}'
                              : '📉 -₹${itemProf.abs().toStringAsFixed(0)}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: itemProf >= 0
                                ? Colors.teal.shade800
                                : Colors.orange.shade800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 🐣 FARMER PROFILE → "NAYA BATCH SHURU KARO" → CHICKS PURCHASE SE ALLOCATE
//
// Ab farmer ke profile se batch seedha nahi banta. Pehle Chicks Purchase ke
// lots dikhte hain (jinme chicks bache hain), lot chunne par sirf qty / rate /
// date ka chhota form aata hai, aur save par:
//   1. us lot me Company allocation record banta hai (batchId, farmerId ke saath)
//   2. farmer ka naya batch banta hai (chicksSource: 'company')
// Isse reports me chicks ka company cost hamesha sahi aata hai.
// ═══════════════════════════════════════════════════════════════════════════

/// HomeScreen apna "Naya Chicks Purchase" form yahan register karta hai, taaki
/// farmer profile se bhi wahi same form khul sake.
Future<void> Function()? chicksPurchaseFormLauncher;

class ChicksLotPickerScreen extends StatefulWidget {
  final Map<String, dynamic> farmer;

  /// true ho to lot chunne par allocate form nahi khulta — chuna hua
  /// ChicksPurchase wapas return hota hai (batch edit me "dusre lot se lo" ke liye)
  final bool selectOnly;

  /// selectOnly mode me: itne chicks se kam bacha ho to lot disable dikhega
  final double minRemaining;

  const ChicksLotPickerScreen({
    super.key,
    required this.farmer,
    this.selectOnly = false,
    this.minRemaining = 0,
  });

  @override
  State<ChicksLotPickerScreen> createState() => _ChicksLotPickerScreenState();
}

class _ChicksLotPickerScreenState extends State<ChicksLotPickerScreen>
    with CloudSyncMixin {
  List<ChicksPurchase> _lots = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
    startCloudSync();
  }

  @override
  void onCloudDataChanged() {
    _load();
  }

  @override
  void dispose() {
    stopCloudSync();
    super.dispose();
  }

  Future<void> _load() async {
    final String? jsonStr = await CompanyStore.instance.getString(
      'chicksPurchaseHistory',
    );
    final List<ChicksPurchase> loaded = [];
    if (jsonStr != null) {
      try {
        for (final e in (json.decode(jsonStr) as List)) {
          if (e is Map) {
            try {
              loaded.add(ChicksPurchase.fromMap(Map<String, dynamic>.from(e)));
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    // Jin lots me chicks bache hain wo upar
    final withStock = loaded.where((l) => l.remainingQty > 0).toList();
    final noStock = loaded.where((l) => l.remainingQty <= 0).toList();
    if (!mounted) return;
    setState(() {
      _lots = [...withStock, ...noStock];
      _isLoading = false;
    });
  }

  Future<void> _addPurchase() async {
    final launcher = chicksPurchaseFormLauncher;
    if (launcher == null) {
      Get.snackbar(
        'Error ⚠️',
        'Purchase form abhi nahi khul sakta. Home screen se Purchase Expense → Chicks me add karo.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    await launcher();
    _load();
  }

  Future<void> _pick(ChicksPurchase lot) async {
    if (widget.selectOnly) {
      Navigator.of(context).pop(lot);
      return;
    }
    final bool? saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            FarmerChicksAllocateScreen(farmer: widget.farmer, lot: lot),
      ),
    );
    // ✅ Get.back() nahi — snackbar khula ho to Get.back() route ki jagah
    // snackbar band kar deta hai aur batch screen nahi khulti thi.
    if (saved == true && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final String name = widget.farmer['name']?.toString() ?? '';
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      appBar: AppBar(
        backgroundColor: Colors.orange.shade800,
        foregroundColor: Colors.white,
        title: Text(
          widget.selectOnly
              ? '🐣 Dusra Purchase Chuno'
              : '🐣 Chicks Chuno — $name',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.green.shade200),
            ),
            child: Text(
              widget.selectOnly
                  ? 'Jis purchase se ${widget.minRemaining.toStringAsFixed(0)} chicks aur lene hain, uspar tap karo.'
                  : 'Jis purchase se chicks dene hain, uspar tap karo.',
              style: TextStyle(fontSize: 12, color: Colors.green.shade800),
            ),
          ),
          PermissionGate(
            moduleId: 'chicksPurchaseEntry',
            action: 'add',
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: ElevatedButton.icon(
                  onPressed: _addPurchase,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange.shade800,
                  ),
                  icon: const Icon(Icons.add, color: Colors.white),
                  label: const Text(
                    'Naya Chicks Purchase Add Karo',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : !_lots.any((l) => l.remainingQty > 0)
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Koi purchase nahi hai jisme chicks bache hon.\nPehle "Naya Chicks Purchase Add Karo" dabao.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.black54),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _lots.length,
                    itemBuilder: (context, i) => _lotCard(_lots[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _lotCard(ChicksPurchase lot) {
    final double remaining = lot.remainingQty;
    final bool empty = remaining <= 0;
    final bool tooLow =
        widget.selectOnly && !empty && remaining < widget.minRemaining;
    return Opacity(
      opacity: (empty || tooLow) ? 0.5 : 1,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.orange.shade200, width: 1.2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(14),
                  topRight: Radius.circular(14),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lot.company,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: Colors.orange.shade900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Breed: ${lot.breed} | Total: ${lot.totalQty.toStringAsFixed(0)} Chicks',
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                  Text(
                    '🕒 ${formatHistoryDateTime(lot.date)}',
                    style: const TextStyle(fontSize: 11, color: Colors.black45),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text.rich(
                    TextSpan(
                      text: 'Bacha: ',
                      style: const TextStyle(fontSize: 12.5),
                      children: [
                        TextSpan(
                          text: '${remaining.toStringAsFixed(0)} chicks',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: empty
                                ? Colors.red.shade700
                                : Colors.green.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (tooLow)
                    Text(
                      'Itne chicks nahi hain',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.red.shade700,
                      ),
                    )
                  else if (empty)
                    Text(
                      'Poora allocate ho gaya',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.red.shade700,
                      ),
                    )
                  else
                    ElevatedButton(
                      onPressed: () => _pick(lot),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: PurchaseExpenseScreen.primaryGreen,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: Text(
                        widget.selectOnly
                            ? 'Is Purchase Se Lo'
                            : 'Is Purchase Se Do',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class FarmerChicksAllocateScreen extends StatefulWidget {
  final Map<String, dynamic> farmer;
  final ChicksPurchase lot;
  const FarmerChicksAllocateScreen({
    super.key,
    required this.farmer,
    required this.lot,
  });

  @override
  State<FarmerChicksAllocateScreen> createState() =>
      _FarmerChicksAllocateScreenState();
}

class _FarmerChicksAllocateScreenState
    extends State<FarmerChicksAllocateScreen> {
  final TextEditingController _qtyCtrl = TextEditingController();
  final TextEditingController _rateCtrl = TextEditingController(text: '40.00');
  bool _rateEdited = false;
  late DateTime _date;
  late final DateTime? _lotDate;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _lotDate = parseFlexibleDate(widget.lot.date);
    _date = DateTime.now();
    if (_lotDate != null && isBeforePurchaseDate(_date, _lotDate!)) {
      _date = _lotDate!;
    }
    _loadSettlementRate();
  }

  @override
  void dispose() {
    _qtyCtrl.dispose();
    _rateCtrl.dispose();
    super.dispose();
  }

  // Settlement me save kiya hua chicks rate (Rule-1) — default yahi dikhega
  Future<void> _loadSettlementRate() async {
    try {
      final String? r1Json = await CompanyStore.instance.getString(
        'rule1SettlementConfig',
      );
      if (r1Json != null && r1Json.isNotEmpty) {
        final Map<String, dynamic> r1 = json.decode(r1Json);
        final double r = (r1['bigChicksRate'] ?? 40.0).toDouble();
        if (!_rateEdited && mounted) {
          setState(() => _rateCtrl.text = r.toStringAsFixed(2));
        }
      }
    } catch (_) {}
  }

  double get _qty => double.tryParse(_qtyCtrl.text.trim()) ?? 0.0;
  double get _rate => double.tryParse(_rateCtrl.text.trim()) ?? 0.0;

  String? get _qtyError {
    if (_qtyCtrl.text.trim().isEmpty) return null;
    if (_qty <= 0 || _qty != _qty.roundToDouble()) {
      return 'Chicks poori sankhya me daalo.';
    }
    if (_qty > widget.lot.remainingQty) {
      return 'Purchase me sirf ${widget.lot.remainingQty.toStringAsFixed(0)} chicks bache hain.';
    }
    return null;
  }

  String? get _dateError {
    if (_lotDate != null && isBeforePurchaseDate(_date, _lotDate!)) {
      return 'Date purchase ki date (${_fmtDate(_lotDate!)}) se pehle nahi ho sakti.';
    }
    return null;
  }

  String _fmtDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  Future<void> _pickDate() async {
    final DateTime first = _lotDate != null
        ? dateOnly(_lotDate!)
        : DateTime(2020, 1, 1);
    final DateTime last = DateTime.now();
    DateTime initial = _date;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last.isBefore(first) ? first : last,
    );
    if (picked != null) setState(() => _date = picked);
  }

  void _err(String msg) {
    Get.snackbar(
      'Error ⚠️',
      msg,
      backgroundColor: Colors.red,
      colorText: Colors.white,
      duration: const Duration(seconds: 4),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_qty <= 0 || _qtyError != null) {
      _err(_qtyError ?? 'Kitne chicks dene hain wo daalo.');
      return;
    }
    if (_rate <= 0) {
      _err('Farmer rate daalo.');
      return;
    }
    if (_dateError != null) {
      _err(_dateError!);
      return;
    }

    setState(() => _saving = true);
    try {
      // 1. Farmer — fresh load
      final List<Map<String, dynamic>> farmers = await CompanyStore.instance
          .getJsonList('companyFarmers');
      final String farmerId = widget.farmer['id']?.toString() ?? '';
      final int fIdx = farmers.indexWhere(
        (f) => f['id']?.toString() == farmerId,
      );
      if (fIdx == -1) {
        _err('Farmer record nahi mila.');
        return;
      }
      final Map<String, dynamic> f = farmers[fIdx];
      final running = findRunningBatch(Map<String, dynamic>.from(f));
      if (running != null) {
        _err(
          'Is farmer ka batch (${running['batchId']}) abhi chal raha hai. Pehle use end karo.',
        );
        return;
      }

      // 2. Purchase lot — fresh load, stock dobara check
      final String? jsonStr = await CompanyStore.instance.getString(
        'chicksPurchaseHistory',
      );
      List<dynamic> all = [];
      if (jsonStr != null) {
        try {
          all = json.decode(jsonStr);
        } catch (_) {}
      }
      final int idx = all.indexWhere(
        (e) => e is Map && e['date']?.toString() == widget.lot.date,
      );
      if (idx == -1) {
        _err(
          'Ye purchase ab list me nahi mila. Screen refresh karke dobara try karo.',
        );
        return;
      }
      final Map<String, dynamic> lotMap = Map<String, dynamic>.from(
        all[idx] as Map,
      );
      final List<Map<String, dynamic>> allocs = [
        for (final a in ((lotMap['allocations'] as List?) ?? []))
          if (a is Map) Map<String, dynamic>.from(a),
      ];
      final double totalQty =
          (lotMap['quantity'] as num?)?.toDouble() ??
          double.tryParse(lotMap['quantity']?.toString() ?? '') ??
          0.0;
      final double already = allocs.fold(
        0.0,
        (s, a) => s + ((a['qty'] as num?)?.toDouble() ?? 0.0),
      );
      final double remaining = totalQty - already;
      if (_qty > remaining) {
        _err(
          'Purchase me ab sirf ${remaining.toStringAsFixed(0)} chicks bache hain.',
        );
        return;
      }

      // 3. Batch + allocation
      final String allocatedByRole =
          await SessionService.currentRole ?? 'Owner';
      final String allocatedByName = await SessionService.currentName ?? '';

      if (f['batches'] == null) f['batches'] = [];
      final List<dynamic> batches = f['batches'] as List<dynamic>;
      final String newBatchId = generateBatchId(Map<String, dynamic>.from(f));
      batches.add({
        'id': newBatchId,
        'batchId': newBatchId,
        'lotNumber': batches.length + 1,
        'chicksCount': _qty.toInt(),
        'chicksRate': _rate,
        'totalChicksCost': (_qty * _rate).toStringAsFixed(2),
        'supplier': widget.lot.company,
        'startDate': formatDateForBatch(_date.toIso8601String()),
        'status': 'ACTIVE',
        'chicksSource': 'company',
        'purchaseKey': widget.lot.date,
        'createdOn': DateTime.now().toIso8601String(),
        'dailyEntries': [],
      });

      final String farmerName = f['name']?.toString() ?? 'Unknown';
      final String mobile = f['phone']?.toString() ?? 'No Mobile';
      final String location = f['district']?.toString() ?? 'No Location';
      allocs.add({
        'name': '$farmerName - $mobile - $location',
        'mobile': '',
        'qty': _qty,
        'rate': _rate,
        'paid': 0.0,
        'type': 'Company',
        'allocatedOn': _date.toIso8601String(),
        'allocatedByName': allocatedByName,
        'allocatedByRole': allocatedByRole,
        'farmerId': farmerId,
        'batchId': newBatchId,
      });
      all[idx]['allocations'] = allocs;

      await CompanyStore.instance.setString(
        'chicksPurchaseHistory',
        json.encode(all),
      );
      await CompanyStore.instance.saveJsonList('companyFarmers', farmers);

      ActivityLogger.log(
        actionType: 'ALLOCATE',
        module: 'Batch',
        message:
            'Chicks lot "${widget.lot.company}" me se ${_qty.toStringAsFixed(0)} chicks $farmerName ko allocate hue (batch $newBatchId)',
      );

      if (!mounted) return;
      Navigator.of(context).pop(true);
      Get.snackbar(
        'Success ✅',
        'Batch $newBatchId shuru ho gaya!',
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );
    } catch (e) {
      _err('Save nahi hua: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String name = widget.farmer['name']?.toString() ?? '';
    final double qty = _qty;
    final double rate = _rate;
    final bool valid = qty > 0 && rate > 0 && _qtyError == null;
    final double companyCost = widget.lot.effectiveRate;
    final double margin = valid ? qty * (rate - companyCost) : 0;

    return Scaffold(
      backgroundColor: Colors.grey.shade50,
      appBar: AppBar(
        backgroundColor: PurchaseExpenseScreen.primaryGreen,
        foregroundColor: Colors.white,
        title: Text(
          '🐣 $name ko Chicks Do',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.orange.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.lot.company,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.orange.shade900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Purchase: ${formatHistoryDateTime(widget.lot.date)}\nBacha: ${widget.lot.remainingQty.toStringAsFixed(0)} chicks',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _label('Kitne Chicks Dene Hain *'),
              TextField(
                controller: _qtyCtrl,
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() {}),
                decoration: _dec('e.g. 1000', _qtyError),
              ),
              const SizedBox(height: 14),
              _label('Farmer Rate (₹ per chick) *'),
              TextField(
                controller: _rateCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) {
                  _rateEdited = true;
                  setState(() {});
                },
                decoration: _dec('e.g. 40', null),
              ),
              const SizedBox(height: 14),
              _label('Date *'),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _pickDate,
                child: InputDecorator(
                  decoration: _dec(null, _dateError).copyWith(
                    prefixIcon: const Icon(
                      Icons.calendar_today_rounded,
                      size: 18,
                    ),
                  ),
                  child: Text(
                    _fmtDate(_date),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (valid) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.green.shade200),
                  ),
                  child: Text(
                    'Batch ka Chicks Cost: ₹${(qty * rate).toStringAsFixed(2)}\n'
                    'Company cost ₹${companyCost.toStringAsFixed(2)}/chick → '
                    'margin ₹${(rate - companyCost).toStringAsFixed(2)}/chick = '
                    '₹${margin.toStringAsFixed(0)}',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: Colors.green.shade800,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: PurchaseExpenseScreen.primaryGreen,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2.5,
                          ),
                        )
                      : const Text(
                          '✔ Allocate Karke Batch Shuru Karo',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 30),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      t,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Colors.black54,
      ),
    ),
  );

  InputDecoration _dec(String? hint, String? error) => InputDecoration(
    hintText: hint,
    errorText: error,
    errorMaxLines: 3,
    filled: true,
    fillColor: Colors.white,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: Colors.grey.shade300),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: Colors.grey.shade300),
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// 🔄 BATCH EDIT → CHICKS PURCHASE LOT SYNC
//
// Batch ka chicks count / start date edit hone par us batch ki Company
// allocation(s) (chicksPurchaseHistory me, batchId se link) bhi badalti hain:
//   • chicks kam  → allocation ghatti hai, lot me chicks wapas jud jaate hain
//   • chicks zyada → pehle usi lot se; wahan kam pade to needsOtherLot=true
//                    aata hai, aur extraLot dene par baaki chicks us lot se
//   • start date  → allocation ki date bhi badalti hai (lot date se pehle nahi)
// needsOtherLot / error par KUCH bhi write nahi hota.
// ═══════════════════════════════════════════════════════════════════════════
class ChicksAllocSyncResult {
  final String? error;
  final bool needsOtherLot;
  final double shortfall;
  final double primaryAvail;
  final String primaryCompany;
  final bool noAllocations;
  const ChicksAllocSyncResult({
    this.error,
    this.needsOtherLot = false,
    this.shortfall = 0,
    this.primaryAvail = 0,
    this.primaryCompany = '',
    this.noAllocations = false,
  });
}

Future<ChicksAllocSyncResult> syncBatchChicksAllocation({
  required String batchId,
  required int newCount,
  required DateTime newDate,
  ChicksPurchase? extraLot,
}) async {
  if (batchId.isEmpty) {
    return const ChicksAllocSyncResult(noAllocations: true);
  }
  final String? jsonStr = await CompanyStore.instance.getString(
    'chicksPurchaseHistory',
  );
  List<dynamic> all = [];
  if (jsonStr != null) {
    try {
      all = json.decode(jsonStr);
    } catch (_) {}
  }

  double numOf(dynamic v) =>
      v is num ? v.toDouble() : (double.tryParse(v?.toString() ?? '') ?? 0.0);

  // Har purchase ki allocations ko Map list me normalize karo
  final Map<int, List<Map<String, dynamic>>> allocsOf = {};
  for (int i = 0; i < all.length; i++) {
    if (all[i] is! Map) continue;
    final Map<String, dynamic> e = Map<String, dynamic>.from(all[i] as Map);
    final List<Map<String, dynamic>> al = [
      for (final a in ((e['allocations'] as List?) ?? []))
        if (a is Map) Map<String, dynamic>.from(a),
    ];
    e['allocations'] = al;
    all[i] = e;
    allocsOf[i] = al;
  }

  double remainingOf(int pi) =>
      numOf(all[pi]['quantity']) -
      allocsOf[pi]!.fold(0.0, (s, a) => s + numOf(a['qty']));

  // Is batch ki Company allocations — (purchaseIdx, alloc map)
  final List<MapEntry<int, Map<String, dynamic>>> mine = [];
  for (int i = 0; i < all.length; i++) {
    for (final a in (allocsOf[i] ?? <Map<String, dynamic>>[])) {
      if ((a['type']?.toString() ?? '').toLowerCase() == 'company' &&
          a['batchId']?.toString() == batchId) {
        mine.add(MapEntry(i, a));
      }
    }
  }
  if (mine.isEmpty) return const ChicksAllocSyncResult(noAllocations: true);

  // Date check — kisi bhi lot ki date se pehle nahi
  for (final m in mine) {
    final DateTime? lotDate = parseFlexibleDate(all[m.key]['date']?.toString());
    if (lotDate != null && isBeforePurchaseDate(newDate, lotDate)) {
      return ChicksAllocSyncResult(
        error:
            'Start Date chicks purchase ki date (${lotDate.day.toString().padLeft(2, '0')}/${lotDate.month.toString().padLeft(2, '0')}/${lotDate.year}) se pehle nahi ho sakti.',
      );
    }
  }

  final double allocTotal = mine.fold(0.0, (s, m) => s + numOf(m.value['qty']));
  final double delta = newCount - allocTotal;
  final String newDateIso = newDate.toIso8601String();

  if (delta < 0) {
    // Kam karo — sabse naye allocation se pehle
    double need = -delta;
    for (final m in mine.reversed) {
      if (need <= 0) break;
      final double q = numOf(m.value['qty']);
      final double take = q < need ? q : need;
      m.value['qty'] = q - take;
      need -= take;
    }
    for (final m in mine) {
      if (numOf(m.value['qty']) <= 0) {
        allocsOf[m.key]!.removeWhere((a) => identical(a, m.value));
      }
    }
  } else if (delta > 0) {
    final MapEntry<int, Map<String, dynamic>> primary = mine.last;
    final double primRem = remainingOf(primary.key);
    if (primRem >= delta) {
      primary.value['qty'] = numOf(primary.value['qty']) + delta;
    } else {
      final double shortfall = delta - primRem;
      if (extraLot == null) {
        return ChicksAllocSyncResult(
          needsOtherLot: true,
          shortfall: shortfall,
          primaryAvail: primRem < 0 ? 0 : primRem,
          primaryCompany: all[primary.key]['company']?.toString() ?? '',
        );
      }
      final int xi = all.indexWhere(
        (e) => e is Map && e['date']?.toString() == extraLot.date,
      );
      if (xi == -1) {
        return const ChicksAllocSyncResult(
          error: 'Dusra purchase list me nahi mila. Dobara try karo.',
        );
      }
      if (xi == primary.key) {
        return const ChicksAllocSyncResult(
          error: 'Is purchase me chicks nahi hain. Koi dusra purchase chuno.',
        );
      }
      if (remainingOf(xi) < shortfall) {
        return ChicksAllocSyncResult(
          error:
              'Dusre purchase me sirf ${remainingOf(xi).toStringAsFixed(0)} chicks bache hain, ${shortfall.toStringAsFixed(0)} chahiye.',
        );
      }
      final DateTime? xDate = parseFlexibleDate(all[xi]['date']?.toString());
      if (xDate != null && isBeforePurchaseDate(newDate, xDate)) {
        return const ChicksAllocSyncResult(
          error:
              'Dusre purchase ki date batch ki Start Date se baad ki hai. Koi purana purchase chuno.',
        );
      }
      if (primRem > 0) {
        primary.value['qty'] = numOf(primary.value['qty']) + primRem;
      }
      final Map<String, dynamic> extra = Map<String, dynamic>.from(
        primary.value,
      );
      extra.remove('id');
      extra.remove('allocationId');
      extra['qty'] = shortfall;
      extra['allocatedOn'] = newDateIso;
      allocsOf[xi]!.add(extra);
    }
  }

  // Date badli ho to saari allocations ki allocatedOn bhi badlo
  for (final m in mine) {
    final DateTime? cur = parseFlexibleDate(m.value['allocatedOn']?.toString());
    if (cur == null || dateOnly(cur) != dateOnly(newDate)) {
      m.value['allocatedOn'] = newDateIso;
    }
  }

  await CompanyStore.instance.setString(
    'chicksPurchaseHistory',
    json.encode(all),
  );
  return const ChicksAllocSyncResult();
}
