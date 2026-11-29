import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_buddy/core/theme/app_theme.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/models/trip_expense.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/presentation/budget_screen.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/presentation/expense_detail_screen.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/presentation/widgets/cashew_amount_keypad.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/repository/budget_repository.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/utils/cashew_calculator.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/utils/debt_simplifier.dart';
import 'package:travel_buddy/features/budget_and_expense_cashew/utils/receipt_amount_parser.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/models/place_plan.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/repository/itinerary_repository.dart';

void main() {
  testWidgets('budget screen shows six envelopes and comparison chart', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const BudgetScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('HŨ NGÂN SÁCH'), findsOneWidget);
    expect(find.byType(BarChart), findsOneWidget);
  });

  testWidgets('Cashew keypad exposes arithmetic and clear controls', (
    tester,
  ) async {
    String? pressedKey;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CashewAmountKeypad(onKeyPressed: (value) => pressedKey = value),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('cashew_key_000')));
    expect(pressedKey, '000');
    expect(find.byKey(const Key('cashew_key_⌫')), findsOneWidget);
    expect(find.byKey(const Key('cashew_key_C')), findsOneWidget);
    expect(find.byKey(const Key('cashew_key_+')), findsOneWidget);
    expect(find.byKey(const Key('cashew_key_−')), findsOneWidget);
    expect(find.byKey(const Key('cashew_key_×')), findsOneWidget);
    expect(find.byKey(const Key('cashew_key_÷')), findsOneWidget);
  });

  group('InMemoryBudgetRepository', () {
    test('seeds six envelopes and updates spent amount atomically', () async {
      final repository = InMemoryBudgetRepository();
      addTearDown(repository.dispose);
      const tripId = 'budget-test-trip';
      final initial = await repository
          .watchEnvelopes(
            tripId,
            targetBudget: 100000,
            initializeDefaults: true,
          )
          .first;
      expect(initial, hasLength(6));
      expect(
        initial.fold<int>(0, (sum, envelope) => sum + envelope.allocatedAmount),
        100000,
      );

      await repository.addExpense(
        tripId: tripId,
        expense: TripExpense(
          id: '',
          title: 'Coffee',
          amount: 1500,
          envelopeId: 'food',
          category: 'food',
          paymentSource: 'personal_advance',
          paidBy: 'member-a',
          paidByName: 'An',
          splitType: 'equal',
          splitBetween: const ['member-a'],
          splitDetails: const {'member-a': 1500},
          isOcrScanned: false,
          spentAt: DateTime(2026),
          createdBy: 'member-a',
          createdAt: DateTime(2026),
        ),
      );

      final updated = await repository
          .watchEnvelopes(
            tripId,
            targetBudget: 100000,
            initializeDefaults: true,
          )
          .first;
      expect(
        updated.singleWhere((envelope) => envelope.id == 'food').spentAmount,
        1500,
      );

      await repository.settleDebt(
        tripId: tripId,
        settlement: const SimplifiedSettlement(
          fromId: 'member-b',
          fromName: 'Bình',
          toId: 'member-a',
          toName: 'An',
          amount: 750,
        ),
      );
      final settled = await repository.watchSettlements(tripId).first;
      expect(settled['member-b_member-a'], isTrue);
    });
  });

  group('CashewCalculator keypad', () {
    test('evaluates positive, negative, multiply, divide and thousand dots', () {
      expect(CashewCalculator.evaluate('120000 + 30000 − 5000'), 145000);
      expect(CashewCalculator.evaluate('1.080.000 ÷ 2 × 3'), 1620000);
    });

    test('appends digits and thousand shortcut then deletes safely', () {
      final expression = CashewCalculator.appendDigits(
        CashewCalculator.appendDigits('12', '000'),
        '500',
      );
      expect(expression, '12000500');
      expect(CashewCalculator.backspace('12000500'), '1200050');
      expect(CashewCalculator.backspace('120 + '), '120');
    });

    test('returns null for incomplete or invalid calculations', () {
      expect(CashewCalculator.evaluate('100 +'), isNull);
      expect(CashewCalculator.evaluate('100 / 0'), isNull);
    });
  });

  group('DebtSimplifier', () {
    test('settles equal-split expenses with minimum transfers', () {
      final settlements = DebtSimplifier.simplifyEqualSplit([
        const MemberExpenseContribution(
          memberId: 'a',
          memberName: 'An',
          paidAmount: 100,
        ),
        const MemberExpenseContribution(
          memberId: 'b',
          memberName: 'Bình',
          paidAmount: 200,
        ),
        const MemberExpenseContribution(
          memberId: 'c',
          memberName: 'Chi',
          paidAmount: 0,
        ),
      ]);

      expect(settlements, hasLength(1));
      expect(settlements.single.fromId, 'c');
      expect(settlements.single.toId, 'b');
      expect(settlements.single.amount, 100);
    });

    test('balances multiple creditors and debtors without losing money', () {
      final settlements = DebtSimplifier.simplifyNetBalances(
        balances: {'a': 100, 'b': 50, 'c': -90, 'd': -60},
        names: const {'a': 'An', 'b': 'Bình', 'c': 'Chi', 'd': 'Dung'},
      );

      expect(settlements.length, lessThanOrEqualTo(3));
      expect(
        settlements.fold<int>(0, (sum, settlement) => sum + settlement.amount),
        150,
      );
      expect(settlements.every((settlement) => settlement.amount > 0), isTrue);
    });

    test('returns no transactions for a balanced group', () {
      expect(
        DebtSimplifier.simplifyNetBalances(
          balances: const {'a': 0, 'b': 0},
          names: const {'a': 'An', 'b': 'Bình'},
        ),
        isEmpty,
      );
    });

    test('searches for a lower transfer count than the greedy pairing', () {
      final settlements = DebtSimplifier.simplifyNetBalances(
        balances: const {'a': 6, 'b': 4, 'c': 4, 'd': 2, 'e': -8, 'f': -8},
        names: const {},
      );

      expect(settlements, hasLength(4));
      expect(
        settlements.fold<int>(0, (sum, settlement) => sum + settlement.amount),
        16,
      );
    });
  });

  group('ReceiptAmountParser', () {
    test('prefers the labeled total over larger line item amounts', () {
      expect(
        ReceiptAmountParser.extractAmount(
          'Sản phẩm 1.500.000\nTổng cộng 850.000\nThanh toán 850.000',
        ),
        850000,
      );
    });

    test('falls back to the largest amount when total label is missing', () {
      expect(
        ReceiptAmountParser.extractAmount('Món ăn 45.000\nTiền mặt 200.000'),
        200000,
      );
    });
  });

  group('Itinerary sync and expense update/delete', () {
    test('syncPlannedFromItinerary updates envelopes and update/delete adjust spent', () async {
      final repo = InMemoryBudgetRepository();
      addTearDown(repo.dispose);
      const tripId = 'budget-sync-trip';

      await repo.syncPlannedFromItinerary(
        tripId: tripId,
        targetBudget: 2000000,
        plannedByEnvelope: const {'tickets': 300000, 'food': 700000},
      );

      var envelopes = await repo
          .watchEnvelopes(
            tripId,
            targetBudget: 2000000,
            initializeDefaults: true,
          )
          .first;
      final ticketsEnv = envelopes.singleWhere((e) => e.id == 'tickets');
      final foodEnv = envelopes.singleWhere((e) => e.id == 'food');
      expect(ticketsEnv.plannedFromItinerary, 300000);
      expect(ticketsEnv.allocatedAmount, 300000);
      expect(foodEnv.plannedFromItinerary, 700000);
      expect(foodEnv.allocatedAmount, 700000);

      final added = await repo.addExpense(
        tripId: tripId,
        expense: TripExpense(
          id: '',
          title: 'Bữa trưa',
          amount: 200000,
          envelopeId: 'food',
          category: 'food',
          paymentSource: 'personal_advance',
          paidBy: 'm1',
          paidByName: 'An',
          splitType: 'equal',
          splitBetween: const ['m1'],
          splitDetails: const {'m1': 200000},
          isOcrScanned: false,
          spentAt: DateTime(2026),
          createdBy: 'm1',
          createdAt: DateTime(2026),
        ),
      );

      await repo.updateExpense(
        tripId: tripId,
        previous: added,
        updated: TripExpense(
          id: added.id,
          title: 'Vé tham quan',
          amount: 150000,
          envelopeId: 'tickets',
          category: 'tickets',
          paymentSource: 'personal_advance',
          paidBy: 'm1',
          paidByName: 'An',
          splitType: 'equal',
          splitBetween: const ['m1'],
          splitDetails: const {'m1': 150000},
          isOcrScanned: false,
          spentAt: added.spentAt,
          createdBy: 'm1',
          createdAt: added.createdAt,
        ),
      );

      envelopes = await repo
          .watchEnvelopes(tripId, targetBudget: 2000000, initializeDefaults: true)
          .first;
      expect(envelopes.singleWhere((e) => e.id == 'food').spentAmount, 0);
      expect(envelopes.singleWhere((e) => e.id == 'tickets').spentAmount, 150000);

      final currentList = await repo
          .watchExpenses(tripId, targetBudget: 2000000)
          .first;
      expect(currentList.single.title, 'Vé tham quan');

      await repo.deleteExpense(tripId: tripId, expense: currentList.single);
      envelopes = await repo
          .watchEnvelopes(tripId, targetBudget: 2000000, initializeDefaults: true)
          .first;
      expect(envelopes.singleWhere((e) => e.id == 'tickets').spentAmount, 0);
      expect(await repo.watchExpenses(tripId, targetBudget: 2000000).first, isEmpty);
    });

    testWidgets('BudgetScreen syncs itinerary costs and ExpenseDetailScreen deletes expense', (
      tester,
    ) async {
      final itineraryRepo = InMemoryItineraryRepository();
      await itineraryRepo.savePlan(
        PlacePlan(
          id: 'plan-sync-1',
          tripId: 'demo-trip',
          dayNumber: 1,
          sortOrder: 0,
          placeName: 'Thác Datanla',
          category: PlaceCategory.attraction,
          latitude: 11.9,
          longitude: 108.4,
          startTime: DateTime(2026, 1, 1, 9),
          durationMinutes: 90,
          ticketCost: 250000,
          foodCost: 150000,
        ),
      );
      final budgetRepo = InMemoryBudgetRepository();
      addTearDown(budgetRepo.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            itineraryRepositoryProvider.overrideWithValue(itineraryRepo),
            budgetRepositoryProvider.overrideWithValue(budgetRepo),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const BudgetScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final syncButton = find.byKey(const Key('budget_sync_itinerary_button'));
      await tester.scrollUntilVisible(
        syncButton,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(syncButton);
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Từ lịch trình').first,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Từ lịch trình'), findsWidgets);
    });

    testWidgets('ExpenseDetailScreen deletes expense cleanly', (tester) async {
      final budgetRepo = InMemoryBudgetRepository();
      addTearDown(budgetRepo.dispose);

      final added = await budgetRepo.addExpense(
        tripId: 'demo-trip',
        expense: TripExpense(
          id: '',
          title: 'Cà phê tối',
          amount: 100000,
          envelopeId: 'food',
          category: 'food',
          paymentSource: 'personal_advance',
          paidBy: 'demo-host-an',
          paidByName: 'An',
          splitType: 'equal',
          splitBetween: const ['demo-host-an'],
          splitDetails: const {'demo-host-an': 100000},
          isOcrScanned: false,
          spentAt: DateTime(2026),
          createdBy: 'demo-host-an',
          createdAt: DateTime(2026),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [budgetRepositoryProvider.overrideWithValue(budgetRepo)],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ExpenseDetailScreen(expense: added),
                    ),
                  ),
                  child: const Text('Detail'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Detail'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('expense_edit_button')), findsOneWidget);
      expect(find.byKey(const Key('expense_delete_button')), findsOneWidget);
      expect(find.text('Ăn uống'), findsOneWidget);
      expect(find.text('food'), findsNothing);

      await tester.tap(find.byKey(const Key('expense_delete_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('hoàn lại vào hũ Ăn uống'), findsOneWidget);
      await tester.tap(find.byKey(const Key('expense_confirm_delete_button')));
      await tester.pumpAndSettle();

      expect(await budgetRepo.watchExpenses('demo-trip', targetBudget: 0).first, isEmpty);
    });
  });
}
