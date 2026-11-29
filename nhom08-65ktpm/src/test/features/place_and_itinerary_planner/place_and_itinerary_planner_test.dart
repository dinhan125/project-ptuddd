import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/models/place_plan.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/presentation/add_activity_screen.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/presentation/route_map_screen.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/providers/itinerary_providers.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/repository/itinerary_repository.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/repository/place_discovery_repository.dart';
import 'package:travel_buddy/features/place_and_itinerary_planner/utils/schedule_conflict_helper.dart';

PlacePlan makePlan({
  required String id,
  required int startHour,
  String tripId = 'trip-test',
  int startMinute = 0,
  int durationMinutes = 60,
  int sortOrder = 0,
  PlaceCategory category = PlaceCategory.attraction,
  double ticketCost = 0,
  double foodCost = 0,
}) {
  return PlacePlan(
    id: id,
    tripId: tripId,
    dayNumber: 1,
    sortOrder: sortOrder,
    placeName: 'Địa điểm $id',
    category: category,
    latitude: 10.7769,
    longitude: 106.7009,
    startTime: DateTime(2025, 1, 1, startHour, startMinute),
    durationMinutes: durationMinutes,
    ticketCost: ticketCost,
    foodCost: foodCost,
  );
}

void main() {
  group('PlacePlan and schedule helpers', () {
    test('calculates end time and estimated cost', () {
      final plan = makePlan(
        id: 'museum',
        startHour: 9,
        startMinute: 15,
        durationMinutes: 90,
        ticketCost: 80000,
        foodCost: 120000,
      );

      expect(plan.endTime, DateTime(2025, 1, 1, 10, 45));
      expect(plan.totalEstimatedCost, 200000);
      expect(formatTime(plan.startTime), '09:15');
      expect(formatVnd(plan.totalEstimatedCost), '200.000 đ');
    });

    test('detects overlapping intervals in both plans', () {
      final first = makePlan(id: 'first', startHour: 9, durationMinutes: 120);
      final second = makePlan(id: 'second', startHour: 10, durationMinutes: 60);

      expect(
        findConflictingPlanIds([first, second]),
        containsAll(['first', 'second']),
      );
    });

    test('does not flag plans that touch at the boundary', () {
      final first = makePlan(id: 'first', startHour: 9, durationMinutes: 60);
      final second = makePlan(id: 'second', startHour: 10, durationMinutes: 60);

      expect(findConflictingPlanIds([first, second]), isEmpty);
    });

    test('sums ticket, food and total costs', () {
      final plans = [
        makePlan(id: 'one', startHour: 8, ticketCost: 50000, foodCost: 30000),
        makePlan(id: 'two', startHour: 11, ticketCost: 100000, foodCost: 70000),
      ];

      expect(totalTicketCost(plans), 150000);
      expect(totalFoodCost(plans), 100000);
      expect(totalCost(plans), 250000);
    });

    test('round-trips a plan through Firestore-compatible map data', () {
      final original = makePlan(
        id: 'round-trip',
        startHour: 14,
        durationMinutes: 45,
        category: PlaceCategory.food,
        ticketCost: 10000,
        foodCost: 90000,
      );

      final restored = PlacePlan.fromMap(original.toMap(), id: original.id);

      expect(restored.id, original.id);
      expect(restored.category, PlaceCategory.food);
      expect(restored.startTime, original.startTime);
      expect(restored.durationMinutes, 45);
      expect(restored.totalEstimatedCost, 100000);
    });
  });

  group('InMemoryItineraryRepository', () {
    late InMemoryItineraryRepository repository;

    setUp(() => repository = InMemoryItineraryRepository());

    test('adds and updates a plan without Firebase', () async {
      final original = makePlan(id: 'plan-1', startHour: 9);
      await repository.savePlan(original);
      await repository.savePlan(original.copyWith(placeName: 'Tên mới'));

      final plans = await repository.watchPlans('trip-test').first;

      expect(plans, hasLength(1));
      expect(plans.single.placeName, 'Tên mới');
    });

    test('deletes a plan', () async {
      final plan = makePlan(id: 'delete-me', startHour: 9);
      await repository.savePlan(plan);
      await repository.deletePlan(plan.tripId, plan.id);

      expect(await repository.watchPlans(plan.tripId).first, isEmpty);
    });

    test('reorders plans and updates sortOrder', () async {
      final first = makePlan(id: 'first', startHour: 9, sortOrder: 0);
      final second = makePlan(id: 'second', startHour: 11, sortOrder: 1);
      await repository.savePlan(first);
      await repository.savePlan(second);

      await repository.reorderPlans('trip-test', 1, [second, first]);
      final plans = await repository.watchPlans('trip-test').first;

      expect(plans.firstWhere((plan) => plan.id == 'second').sortOrder, 0);
      expect(plans.firstWhere((plan) => plan.id == 'first').sortOrder, 1);
    });

    test('marks a plan as checked in without Firebase or Storage', () async {
      final plan = makePlan(id: 'check-in', startHour: 9);
      final image = XFile.fromData(
        Uint8List.fromList([1, 2, 3]),
        name: 'test.jpg',
      );

      final checkedIn = await repository.checkIn(plan, image);

      expect(checkedIn.isCheckedIn, isTrue);
      expect(checkedIn.checkedInAt, isNotNull);
      expect(checkedIn.checkInPhotoUrl, isNull);
    });
  });

  group('PlaceDiscoveryRepository fallback', () {
    final repository = PlaceDiscoveryRepository();

    test('returns all three fallback categories', () {
      final suggestions = repository.fallback(null, '');

      expect(
        suggestions.map((item) => item.category),
        containsAll(<PlaceCategory>[
          PlaceCategory.attraction,
          PlaceCategory.food,
          PlaceCategory.hotel,
        ]),
      );
    });

    test('filters fallback suggestions by category', () {
      final suggestions = repository.fallback(PlaceCategory.food, '');

      expect(suggestions, hasLength(1));
      expect(suggestions.single.category, PlaceCategory.food);
    });

    test('filters dynamic fallback suggestions by query and destination', () {
      final suggestions = repository.fallback(
        null,
        'đặc sản',
        destinationName: 'Đà Lạt',
      );

      expect(suggestions, hasLength(1));
      expect(suggestions.single.category, PlaceCategory.food);
      expect(suggestions.single.name, contains('Đà Lạt'));
    });

    test('resolves known Vietnam destination coordinates offline', () async {
      final dalat = await repository.resolveDestinationCoordinates('Đà Lạt, Lâm Đồng');
      expect(dalat, isNotNull);
      expect(dalat!.lat, closeTo(11.9404, 0.01));
      expect(dalat.lon, closeTo(108.4583, 0.01));
    });
  });

  group('ItineraryNotifier realtime stream', () {
    test('updates state automatically on repository save and delete', () async {
      final repo = InMemoryItineraryRepository();
      final container = ProviderContainer(
        overrides: [itineraryRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);

      const tripId = 'trip-stream';
      final sub = container.listen(itineraryProvider(tripId), (_, _) {});
      addTearDown(sub.close);

      await Future<void>.delayed(Duration.zero);
      expect(container.read(itineraryProvider(tripId)).plans, isEmpty);

      final plan = makePlan(
        id: 'rt-1',
        tripId: tripId,
        startHour: 9,
        ticketCost: 50000,
      );
      await repo.savePlan(plan);
      await Future<void>.delayed(Duration.zero);

      expect(container.read(itineraryProvider(tripId)).plans, hasLength(1));
      expect(container.read(itineraryProvider(tripId)).tripCost, 50000);

      await repo.deletePlan(tripId, 'rt-1');
      await Future<void>.delayed(Duration.zero);

      expect(container.read(itineraryProvider(tripId)).plans, isEmpty);
    });
  });

  group('Transport mode, approval status, and Map UX', () {
    test('round-trips transportMode, approvalStatus, and createdBy', () {
      final original = makePlan(id: 'tr-1', startHour: 10).copyWith(
        transportMode: TransportMode.walking,
        approvalStatus: PlaceApprovalStatus.pending,
        createdBy: 'member-1',
      );

      final restored = PlacePlan.fromMap(original.toMap(), id: original.id);
      expect(restored.transportMode, TransportMode.walking);
      expect(restored.approvalStatus, PlaceApprovalStatus.pending);
      expect(restored.isApproved, isFalse);
      expect(restored.createdBy, 'member-1');
    });

    test('estimates travel minutes using segment transport mode', () {
      final p1 = makePlan(id: 'p1', startHour: 8).copyWith(
        latitude: 11.9404,
        longitude: 108.4583,
      );
      final p2Walk = makePlan(id: 'p2', startHour: 10).copyWith(
        latitude: 11.9504,
        longitude: 108.4583,
        transportMode: TransportMode.walking,
      );
      final p2Car = p2Walk.copyWith(transportMode: TransportMode.car);

      final km = totalRouteDistanceKm([p1, p2Walk]);
      expect(km, closeTo(1.11, 0.1));
      expect(
        estimateTravelMinutes([p1, p2Walk]),
        greaterThan(estimateTravelMinutes([p1, p2Car])),
      );
    });

    testWidgets(
      'AddActivityScreen resolves coordinates from name and saves VndTextField costs',
      (tester) async {
        final repo = InMemoryItineraryRepository();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [itineraryRepositoryProvider.overrideWithValue(repo)],
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const AddActivityScreen(
                            tripId: 'trip-add-ux',
                            destinationName: 'Đà Lạt',
                          ),
                        ),
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.enterText(
          find.byKey(const Key('activity_name_field')),
          'Quảng trường Lâm Viên, Đà Lạt',
        );
        await tester.tap(
          find.byKey(const Key('activity_lookup_coords_button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        ScaffoldMessenger.of(
          tester.element(find.byKey(const Key('activity_name_field'))),
        ).clearSnackBars();
        await tester.pump(const Duration(milliseconds: 100));

        final ticketField = find.descendant(
          of: find.byKey(const Key('activity_ticket_field')),
          matching: find.byType(TextField),
        );
        await tester.scrollUntilVisible(
          ticketField,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(ticketField, '120000');
        await tester.pump();

        final saveButton = find.byKey(const Key('activity_save_button'));
        await tester.scrollUntilVisible(
          saveButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(saveButton);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        final container = ProviderScope.containerOf(
          tester.element(find.text('Open')),
        );
        final plans = container.read(itineraryProvider('trip-add-ux')).plans;
        expect(plans, hasLength(1));
        expect(plans.single.latitude, closeTo(11.9404, 0.05));
        expect(plans.single.ticketCost, 120000);
        expect(plans.single.transportMode, TransportMode.motorbike);
      },
    );

    testWidgets(
      'RouteMapScreen renders map fallback cleanly and displays transport mode',
      (tester) async {
        final repo = InMemoryItineraryRepository();
        await repo.savePlan(
          makePlan(id: 'm1', tripId: 'trip-map-ux', startHour: 9).copyWith(
            placeName: 'Hồ Xuân Hương',
            latitude: 11.9410,
            longitude: 108.4420,
            transportMode: TransportMode.walking,
            approvalStatus: PlaceApprovalStatus.pending,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [itineraryRepositoryProvider.overrideWithValue(repo)],
            child: const MaterialApp(
              home: RouteMapScreen(
                tripId: 'trip-map-ux',
                destinationName: 'Đà Lạt',
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('Hồ Xuân Hương'), findsOneWidget);
        expect(find.text('Chờ duyệt'), findsOneWidget);
        expect(find.textContaining('Đi bộ'), findsOneWidget);
      },
    );
  });
}
