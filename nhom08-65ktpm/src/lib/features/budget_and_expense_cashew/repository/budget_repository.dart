import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/budget_envelope.dart';
import '../models/trip_expense.dart';
import '../utils/debt_simplifier.dart';

abstract interface class BudgetRepository {
  Stream<List<BudgetEnvelope>> watchEnvelopes(
    String tripId, {
    required int targetBudget,
    required bool initializeDefaults,
  });

  Stream<List<TripExpense>> watchExpenses(
    String tripId, {
    required int targetBudget,
  });

  Stream<Map<String, bool>> watchSettlements(String tripId);

  Future<void> initializeEnvelopes({
    required String tripId,
    required int targetBudget,
    Map<String, int> plannedByEnvelope = const {},
  });

  Future<void> syncPlannedFromItinerary({
    required String tripId,
    required int targetBudget,
    required Map<String, int> plannedByEnvelope,
    bool applySuggestedAllocations = true,
  });

  Future<void> updateEnvelopeBudget({
    required String tripId,
    required String envelopeId,
    required int allocatedAmount,
  });

  Future<TripExpense> addExpense({
    required String tripId,
    required TripExpense expense,
  });

  Future<TripExpense> updateExpense({
    required String tripId,
    required TripExpense previous,
    required TripExpense updated,
  });

  Future<void> deleteExpense({
    required String tripId,
    required TripExpense expense,
  });

  Future<void> settleDebt({
    required String tripId,
    required SimplifiedSettlement settlement,
  });
}

Map<String, int> _computeSuggestedAllocations({
  required int targetBudget,
  Map<String, int> plannedByEnvelope = const {},
}) {
  final hasPlanned = plannedByEnvelope.values.any((v) => v > 0);
  if (!hasPlanned) {
    final result = <String, int>{};
    var allocated = 0;
    for (final item in BudgetEnvelope.defaults) {
      final amount = item == BudgetEnvelope.defaults.last
          ? targetBudget - allocated
          : targetBudget * item.weight ~/ 100;
      allocated += amount;
      result[item.id] = amount;
    }
    return result;
  }

  final result = <String, int>{};
  var plannedTotal = 0;
  final unpinned = <({String id, int weight})>[];
  var unpinnedWeight = 0;
  for (final item in BudgetEnvelope.defaults) {
    final planned = plannedByEnvelope[item.id] ?? 0;
    if (planned > 0) {
      result[item.id] = planned;
      plannedTotal += planned;
    } else {
      unpinned.add((id: item.id, weight: item.weight));
      unpinnedWeight += item.weight;
    }
  }

  final remainingBudget = math.max(0, targetBudget - plannedTotal);
  var distributed = 0;
  for (var i = 0; i < unpinned.length; i++) {
    final item = unpinned[i];
    final amount = unpinnedWeight <= 0
        ? 0
        : (i == unpinned.length - 1
              ? remainingBudget - distributed
              : remainingBudget * item.weight ~/ unpinnedWeight);
    distributed += amount;
    result[item.id] = amount;
  }
  return result;
}

BudgetEnvelope _copyEnvelope(
  BudgetEnvelope envelope, {
  int? allocatedAmount,
  int? plannedFromItinerary,
  int? spentAmount,
}) {
  return BudgetEnvelope(
    id: envelope.id,
    category: envelope.category,
    name: envelope.name,
    iconCode: envelope.iconCode,
    colorHex: envelope.colorHex,
    allocatedAmount: allocatedAmount ?? envelope.allocatedAmount,
    plannedFromItinerary: plannedFromItinerary ?? envelope.plannedFromItinerary,
    spentAmount: spentAmount ?? envelope.spentAmount,
  );
}

void _validateExpense(TripExpense expense) {
  if (expense.amount <= 0) {
    throw ArgumentError.value(expense.amount, 'amount');
  }
  if (expense.splitDetails.values.fold<int>(0, (a, b) => a + b) !=
      expense.amount) {
    throw ArgumentError('Expense split must equal its amount.');
  }
}

final budgetRepositoryProvider = Provider<BudgetRepository>((ref) {
  if (Firebase.apps.isEmpty) {
    final repository = InMemoryBudgetRepository();
    ref.onDispose(repository.dispose);
    return repository;
  }
  return FirestoreBudgetRepository();
});

class FirestoreBudgetRepository implements BudgetRepository {
  FirestoreBudgetRepository({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> _envelopes(String tripId) =>
      _firestore.collection('trips').doc(tripId).collection('budget_envelopes');

  CollectionReference<Map<String, dynamic>> _expenses(String tripId) =>
      _firestore.collection('trips').doc(tripId).collection('expenses');

  CollectionReference<Map<String, dynamic>> _settlements(String tripId) =>
      _firestore.collection('trips').doc(tripId).collection('settlements');

  @override
  Stream<List<BudgetEnvelope>> watchEnvelopes(
    String tripId, {
    required int targetBudget,
    required bool initializeDefaults,
  }) async* {
    if (initializeDefaults) {
      await _ensureDefaultEnvelopes(tripId, targetBudget);
    }
    yield* _envelopes(tripId).snapshots().map((snapshot) {
      final result = snapshot.docs
          .map((doc) => BudgetEnvelope.fromFirestore(doc.id, doc.data()))
          .toList();
      result.sort(
        (a, b) => _categoryIndex(a.id).compareTo(_categoryIndex(b.id)),
      );
      return result;
    });
  }

  @override
  Stream<List<TripExpense>> watchExpenses(
    String tripId, {
    required int targetBudget,
  }) {
    return _expenses(tripId)
        .orderBy('spentAt', descending: true)
        .snapshots()
        .map(
          (snapshot) => snapshot.docs
              .map((doc) => TripExpense.fromFirestore(doc.id, doc.data()))
              .toList(),
        );
  }

  @override
  Stream<Map<String, bool>> watchSettlements(String tripId) {
    return _settlements(tripId).snapshots().map((snapshot) {
      final result = <String, bool>{};
      for (final doc in snapshot.docs) {
        final data = doc.data();
        final settled = data['settled'] as bool? ?? false;
        final fromId = data['fromUserId'] as String?;
        final toId = data['toUserId'] as String?;
        if (fromId != null && toId != null) {
          result['${fromId}_$toId'] = settled;
        } else {
          result[doc.id] = settled;
        }
      }
      return result;
    });
  }

  @override
  Future<void> initializeEnvelopes({
    required String tripId,
    required int targetBudget,
    Map<String, int> plannedByEnvelope = const {},
  }) => _ensureDefaultEnvelopes(
    tripId,
    targetBudget,
    plannedByEnvelope: plannedByEnvelope,
  );

  Future<void> _ensureDefaultEnvelopes(
    String tripId,
    int targetBudget, {
    Map<String, int> plannedByEnvelope = const {},
  }) async {
    final collection = _envelopes(tripId);
    final references = BudgetEnvelope.defaults
        .map((item) => collection.doc(item.id))
        .toList();
    final allocations = _computeSuggestedAllocations(
      targetBudget: targetBudget,
      plannedByEnvelope: plannedByEnvelope,
    );
    await _firestore.runTransaction((transaction) async {
      final snapshots = <DocumentSnapshot<Map<String, dynamic>>>[];
      for (final reference in references) {
        snapshots.add(await transaction.get(reference));
      }
      final existingIds = {
        for (var index = 0; index < snapshots.length; index++)
          if (snapshots[index].exists) references[index].id,
      };

      for (final item in BudgetEnvelope.defaults) {
        if (existingIds.contains(item.id)) continue;
        transaction.set(collection.doc(item.id), {
          'id': item.id,
          'category': item.id,
          'name': item.name,
          'iconCode': item.iconCode,
          'colorHex': item.colorHex,
          'allocatedAmount': allocations[item.id] ?? 0,
          'plannedFromItinerary': plannedByEnvelope[item.id] ?? 0,
          'spentAmount': 0,
          'updatedAt': Timestamp.now(),
        });
      }
    });
  }

  @override
  Future<void> syncPlannedFromItinerary({
    required String tripId,
    required int targetBudget,
    required Map<String, int> plannedByEnvelope,
    bool applySuggestedAllocations = true,
  }) async {
    await _ensureDefaultEnvelopes(
      tripId,
      targetBudget,
      plannedByEnvelope: plannedByEnvelope,
    );
    final batch = _firestore.batch();
    final existing = await _envelopes(tripId).get();
    for (final doc in existing.docs) {
      final planned = plannedByEnvelope[doc.id] ?? 0;
      final updates = <String, dynamic>{
        'plannedFromItinerary': planned,
        'updatedAt': Timestamp.now(),
      };
      if (applySuggestedAllocations && planned > 0) {
        updates['allocatedAmount'] = planned;
      }
      batch.update(doc.reference, updates);
    }
    await batch.commit();
  }

  @override
  Future<void> updateEnvelopeBudget({
    required String tripId,
    required String envelopeId,
    required int allocatedAmount,
  }) async {
    if (allocatedAmount < 0) {
      throw ArgumentError.value(allocatedAmount, 'allocatedAmount');
    }
    await _envelopes(tripId).doc(envelopeId).update({
      'allocatedAmount': allocatedAmount,
      'updatedAt': Timestamp.now(),
    });
  }

  @override
  Future<TripExpense> addExpense({
    required String tripId,
    required TripExpense expense,
  }) async {
    _validateExpense(expense);

    final expenseRef = _expenses(tripId).doc();
    final envelopeRef = _envelopes(tripId).doc(expense.envelopeId);
    final tripRef = _firestore.collection('trips').doc(tripId);
    final saved = TripExpense(
      id: expenseRef.id,
      title: expense.title,
      amount: expense.amount,
      envelopeId: expense.envelopeId,
      category: expense.category,
      paymentSource: expense.paymentSource,
      paidBy: expense.paidBy,
      paidByName: expense.paidByName,
      splitType: expense.splitType,
      splitBetween: expense.splitBetween,
      splitDetails: expense.splitDetails,
      isOcrScanned: expense.isOcrScanned,
      ocrDetectedAmount: expense.ocrDetectedAmount,
      ocrRawText: expense.ocrRawText,
      receiptImageUrl: expense.receiptImageUrl,
      receiptStoragePath: expense.receiptStoragePath,
      spentAt: expense.spentAt,
      note: expense.note,
      createdBy: expense.createdBy,
      createdAt: DateTime.now(),
    );

    await _firestore.runTransaction((transaction) async {
      final envelope = await transaction.get(envelopeRef);
      if (!envelope.exists) {
        throw StateError('Không tìm thấy hũ ngân sách đã chọn.');
      }
      transaction.set(expenseRef, saved.toFirestore());
      transaction.update(envelopeRef, {
        'spentAmount': FieldValue.increment(saved.amount),
        'updatedAt': Timestamp.now(),
      });
      transaction.update(tripRef, {
        'totalSpentAmount': FieldValue.increment(saved.amount),
        'updatedAt': Timestamp.now(),
      });
    });
    return saved;
  }

  @override
  Future<TripExpense> updateExpense({
    required String tripId,
    required TripExpense previous,
    required TripExpense updated,
  }) async {
    _validateExpense(updated);
    final saved = TripExpense(
      id: previous.id,
      title: updated.title,
      amount: updated.amount,
      envelopeId: updated.envelopeId,
      category: updated.category,
      paymentSource: updated.paymentSource,
      paidBy: updated.paidBy,
      paidByName: updated.paidByName,
      splitType: updated.splitType,
      splitBetween: updated.splitBetween,
      splitDetails: updated.splitDetails,
      isOcrScanned: updated.isOcrScanned,
      ocrDetectedAmount: updated.ocrDetectedAmount,
      ocrRawText: updated.ocrRawText,
      receiptImageUrl: updated.receiptImageUrl,
      receiptStoragePath: updated.receiptStoragePath,
      spentAt: updated.spentAt,
      note: updated.note,
      createdBy: previous.createdBy,
      createdAt: previous.createdAt,
    );

    final expenseRef = _expenses(tripId).doc(previous.id);
    final prevEnvelopeRef = _envelopes(tripId).doc(previous.envelopeId);
    final nextEnvelopeRef = _envelopes(tripId).doc(saved.envelopeId);
    final tripRef = _firestore.collection('trips').doc(tripId);
    final amountDelta = saved.amount - previous.amount;

    await _firestore.runTransaction((transaction) async {
      final prevEnvelopeSnap = await transaction.get(prevEnvelopeRef);
      final nextEnvelopeSnap = previous.envelopeId == saved.envelopeId
          ? prevEnvelopeSnap
          : await transaction.get(nextEnvelopeRef);
      if (!nextEnvelopeSnap.exists) {
        throw StateError('Không tìm thấy hũ ngân sách đã chọn.');
      }
      final tripSnap = await transaction.get(tripRef);

      transaction.set(expenseRef, saved.toFirestore(), SetOptions(merge: true));
      if (previous.envelopeId == saved.envelopeId) {
        final prevSpent =
            (prevEnvelopeSnap.data()?['spentAmount'] as num?)?.round() ?? 0;
        transaction.update(prevEnvelopeRef, {
          'spentAmount': math.max(0, prevSpent + amountDelta),
          'updatedAt': Timestamp.now(),
        });
      } else {
        if (prevEnvelopeSnap.exists) {
          final prevSpent =
              (prevEnvelopeSnap.data()?['spentAmount'] as num?)?.round() ?? 0;
          transaction.update(prevEnvelopeRef, {
            'spentAmount': math.max(0, prevSpent - previous.amount),
            'updatedAt': Timestamp.now(),
          });
        }
        final nextSpent =
            (nextEnvelopeSnap.data()?['spentAmount'] as num?)?.round() ?? 0;
        transaction.update(nextEnvelopeRef, {
          'spentAmount': nextSpent + saved.amount,
          'updatedAt': Timestamp.now(),
        });
      }
      if (tripSnap.exists) {
        final oldTotal =
            (tripSnap.data()?['totalSpentAmount'] as num?)?.round() ?? 0;
        transaction.update(tripRef, {
          'totalSpentAmount': math.max(0, oldTotal + amountDelta),
          'updatedAt': Timestamp.now(),
        });
      }
    });
    return saved;
  }

  @override
  Future<void> deleteExpense({
    required String tripId,
    required TripExpense expense,
  }) async {
    final expenseRef = _expenses(tripId).doc(expense.id);
    final envelopeRef = _envelopes(tripId).doc(expense.envelopeId);
    final tripRef = _firestore.collection('trips').doc(tripId);

    await _firestore.runTransaction((transaction) async {
      final envelopeSnap = await transaction.get(envelopeRef);
      final tripSnap = await transaction.get(tripRef);
      transaction.delete(expenseRef);
      if (envelopeSnap.exists) {
        final prevSpent =
            (envelopeSnap.data()?['spentAmount'] as num?)?.round() ?? 0;
        transaction.update(envelopeRef, {
          'spentAmount': math.max(0, prevSpent - expense.amount),
          'updatedAt': Timestamp.now(),
        });
      }
      if (tripSnap.exists) {
        final oldTotal =
            (tripSnap.data()?['totalSpentAmount'] as num?)?.round() ?? 0;
        transaction.update(tripRef, {
          'totalSpentAmount': math.max(0, oldTotal - expense.amount),
          'updatedAt': Timestamp.now(),
        });
      }
    });
  }

  @override
  Future<void> settleDebt({
    required String tripId,
    required SimplifiedSettlement settlement,
  }) async {
    final docId = '${settlement.fromId}_${settlement.toId}';
    await _settlements(tripId).doc(docId).set({
      'fromUserId': settlement.fromId,
      'fromName': settlement.fromName,
      'toUserId': settlement.toId,
      'toName': settlement.toName,
      'amount': settlement.amount,
      'settled': true,
      'settledAt': Timestamp.now(),
    }, SetOptions(merge: true));
  }

  int _categoryIndex(String id) {
    final index = BudgetEnvelope.defaults.indexWhere((item) => item.id == id);
    return index == -1 ? BudgetEnvelope.defaults.length : index;
  }
}

class InMemoryBudgetRepository implements BudgetRepository {
  final Map<String, List<BudgetEnvelope>> _envelopesByTrip = {};
  final Map<String, List<TripExpense>> _expensesByTrip = {};
  final Map<String, Map<String, bool>> _settlementsByTrip = {};
  final StreamController<String> _changes =
      StreamController<String>.broadcast();
  var _nextExpenseId = 0;

  @override
  Stream<List<BudgetEnvelope>> watchEnvelopes(
    String tripId, {
    required int targetBudget,
    required bool initializeDefaults,
  }) async* {
    if (initializeDefaults || tripId == 'demo-trip') {
      _seedIfNeeded(tripId, targetBudget);
    }
    yield List.unmodifiable(_envelopesByTrip[tripId] ?? const []);
    await for (final changedTripId in _changes.stream) {
      if (changedTripId == tripId) {
        yield List.unmodifiable(_envelopesByTrip[tripId] ?? const []);
      }
    }
  }

  @override
  Stream<List<TripExpense>> watchExpenses(
    String tripId, {
    required int targetBudget,
  }) async* {
    yield List.unmodifiable(_expensesByTrip[tripId] ?? const []);
    await for (final changedTripId in _changes.stream) {
      if (changedTripId == tripId) {
        yield List.unmodifiable(_expensesByTrip[tripId] ?? const []);
      }
    }
  }

  @override
  Stream<Map<String, bool>> watchSettlements(String tripId) async* {
    yield Map.unmodifiable(_settlementsByTrip[tripId] ?? const {});
    await for (final changedTripId in _changes.stream) {
      if (changedTripId == tripId) {
        yield Map.unmodifiable(_settlementsByTrip[tripId] ?? const {});
      }
    }
  }

  @override
  Future<void> initializeEnvelopes({
    required String tripId,
    required int targetBudget,
    Map<String, int> plannedByEnvelope = const {},
  }) async {
    _seedIfNeeded(
      tripId,
      targetBudget,
      plannedByEnvelope: plannedByEnvelope,
    );
    _changes.add(tripId);
  }

  @override
  Future<void> syncPlannedFromItinerary({
    required String tripId,
    required int targetBudget,
    required Map<String, int> plannedByEnvelope,
    bool applySuggestedAllocations = true,
  }) async {
    _seedIfNeeded(
      tripId,
      targetBudget,
      plannedByEnvelope: plannedByEnvelope,
    );
    final envelopes = _envelopesByTrip[tripId]!;
    for (var i = 0; i < envelopes.length; i++) {
      final env = envelopes[i];
      final planned = plannedByEnvelope[env.id] ?? 0;
      envelopes[i] = _copyEnvelope(
        env,
        plannedFromItinerary: planned,
        allocatedAmount:
            applySuggestedAllocations && planned > 0 ? planned : null,
      );
    }
    _changes.add(tripId);
  }

  void _seedIfNeeded(
    String tripId,
    int targetBudget, {
    Map<String, int> plannedByEnvelope = const {},
  }) {
    if (_envelopesByTrip.containsKey(tripId)) return;
    _envelopesByTrip[tripId] = _defaultEnvelopes(
      targetBudget,
      plannedByEnvelope: plannedByEnvelope,
    );
    _expensesByTrip.putIfAbsent(tripId, () => []);
  }

  List<BudgetEnvelope> _defaultEnvelopes(
    int targetBudget, {
    Map<String, int> plannedByEnvelope = const {},
  }) {
    final allocations = _computeSuggestedAllocations(
      targetBudget: targetBudget,
      plannedByEnvelope: plannedByEnvelope,
    );
    return BudgetEnvelope.defaults.map((item) {
      return BudgetEnvelope(
        id: item.id,
        category: item.id,
        name: item.name,
        iconCode: item.iconCode,
        colorHex: item.colorHex,
        allocatedAmount: allocations[item.id] ?? 0,
        plannedFromItinerary: plannedByEnvelope[item.id] ?? 0,
        spentAmount: 0,
      );
    }).toList();
  }

  @override
  Future<void> updateEnvelopeBudget({
    required String tripId,
    required String envelopeId,
    required int allocatedAmount,
  }) async {
    if (allocatedAmount < 0) {
      throw ArgumentError.value(allocatedAmount, 'allocatedAmount');
    }
    _seedIfNeeded(tripId, 0);
    final envelopes = _envelopesByTrip[tripId]!;
    final index = envelopes.indexWhere((item) => item.id == envelopeId);
    if (index == -1) throw StateError('Không tìm thấy hũ ngân sách.');
    envelopes[index] = _copyEnvelope(
      envelopes[index],
      allocatedAmount: allocatedAmount,
    );
    _changes.add(tripId);
  }

  @override
  Future<TripExpense> addExpense({
    required String tripId,
    required TripExpense expense,
  }) async {
    _validateExpense(expense);
    _seedIfNeeded(tripId, 0);
    final envelopes = _envelopesByTrip[tripId]!;
    final index = envelopes.indexWhere((item) => item.id == expense.envelopeId);
    if (index == -1) throw StateError('Không tìm thấy hũ ngân sách.');
    final old = envelopes[index];
    envelopes[index] = _copyEnvelope(
      old,
      spentAmount: old.spentAmount + expense.amount,
    );
    final saved = TripExpense(
      id: 'expense-${DateTime.now().microsecondsSinceEpoch}-${_nextExpenseId++}',
      title: expense.title,
      amount: expense.amount,
      envelopeId: expense.envelopeId,
      category: expense.category,
      paymentSource: expense.paymentSource,
      paidBy: expense.paidBy,
      paidByName: expense.paidByName,
      splitType: expense.splitType,
      splitBetween: expense.splitBetween,
      splitDetails: expense.splitDetails,
      isOcrScanned: expense.isOcrScanned,
      ocrDetectedAmount: expense.ocrDetectedAmount,
      ocrRawText: expense.ocrRawText,
      receiptImageUrl: expense.receiptImageUrl,
      receiptStoragePath: expense.receiptStoragePath,
      spentAt: expense.spentAt,
      note: expense.note,
      createdBy: expense.createdBy,
      createdAt: DateTime.now(),
    );
    _expensesByTrip.putIfAbsent(tripId, () => []).insert(0, saved);
    _changes.add(tripId);
    return saved;
  }

  @override
  Future<TripExpense> updateExpense({
    required String tripId,
    required TripExpense previous,
    required TripExpense updated,
  }) async {
    _validateExpense(updated);
    _seedIfNeeded(tripId, 0);
    final envelopes = _envelopesByTrip[tripId]!;
    final nextEnvIndex = envelopes.indexWhere(
      (item) => item.id == updated.envelopeId,
    );
    if (nextEnvIndex == -1) throw StateError('Không tìm thấy hũ ngân sách.');

    if (previous.envelopeId == updated.envelopeId) {
      final oldEnv = envelopes[nextEnvIndex];
      envelopes[nextEnvIndex] = _copyEnvelope(
        oldEnv,
        spentAmount: math.max(
          0,
          oldEnv.spentAmount + (updated.amount - previous.amount),
        ),
      );
    } else {
      final prevEnvIndex = envelopes.indexWhere(
        (item) => item.id == previous.envelopeId,
      );
      if (prevEnvIndex != -1) {
        final prevEnv = envelopes[prevEnvIndex];
        envelopes[prevEnvIndex] = _copyEnvelope(
          prevEnv,
          spentAmount: math.max(0, prevEnv.spentAmount - previous.amount),
        );
      }
      final nextEnv = envelopes[nextEnvIndex];
      envelopes[nextEnvIndex] = _copyEnvelope(
        nextEnv,
        spentAmount: nextEnv.spentAmount + updated.amount,
      );
    }

    final saved = TripExpense(
      id: previous.id,
      title: updated.title,
      amount: updated.amount,
      envelopeId: updated.envelopeId,
      category: updated.category,
      paymentSource: updated.paymentSource,
      paidBy: updated.paidBy,
      paidByName: updated.paidByName,
      splitType: updated.splitType,
      splitBetween: updated.splitBetween,
      splitDetails: updated.splitDetails,
      isOcrScanned: updated.isOcrScanned,
      ocrDetectedAmount: updated.ocrDetectedAmount,
      ocrRawText: updated.ocrRawText,
      receiptImageUrl: updated.receiptImageUrl,
      receiptStoragePath: updated.receiptStoragePath,
      spentAt: updated.spentAt,
      note: updated.note,
      createdBy: previous.createdBy,
      createdAt: previous.createdAt,
    );
    final list = _expensesByTrip.putIfAbsent(tripId, () => []);
    final expIndex = list.indexWhere((item) => item.id == previous.id);
    if (expIndex >= 0) {
      list[expIndex] = saved;
    } else {
      list.insert(0, saved);
    }
    _changes.add(tripId);
    return saved;
  }

  @override
  Future<void> deleteExpense({
    required String tripId,
    required TripExpense expense,
  }) async {
    final list = _expensesByTrip[tripId];
    list?.removeWhere((item) => item.id == expense.id);
    final envelopes = _envelopesByTrip[tripId];
    if (envelopes != null) {
      final envIndex = envelopes.indexWhere(
        (item) => item.id == expense.envelopeId,
      );
      if (envIndex != -1) {
        final env = envelopes[envIndex];
        envelopes[envIndex] = _copyEnvelope(
          env,
          spentAmount: math.max(0, env.spentAmount - expense.amount),
        );
      }
    }
    _changes.add(tripId);
  }

  @override
  Future<void> settleDebt({
    required String tripId,
    required SimplifiedSettlement settlement,
  }) async {
    final map = _settlementsByTrip.putIfAbsent(tripId, () => {});
    map['${settlement.fromId}_${settlement.toId}'] = true;
    _changes.add(tripId);
  }

  void dispose() => _changes.close();
}
