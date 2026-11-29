import 'dart:math' as math;

import '../models/place_plan.dart';

List<String> findConflictingPlanIds(Iterable<PlacePlan> plans) {
  final ordered = plans.toList();
  final ids = <String>{};
  for (var i = 0; i < ordered.length; i++) {
    for (var j = i + 1; j < ordered.length; j++) {
      final a = ordered[i];
      final b = ordered[j];
      if (a.startTime.isBefore(b.endTime) && b.startTime.isBefore(a.endTime)) {
        ids
          ..add(a.id)
          ..add(b.id);
      }
    }
  }
  return ids.toList();
}

double totalTicketCost(Iterable<PlacePlan> plans) =>
    plans.fold(0, (sum, p) => sum + p.ticketCost);
double totalFoodCost(Iterable<PlacePlan> plans) =>
    plans.fold(0, (sum, p) => sum + p.foodCost);
double totalCost(Iterable<PlacePlan> plans) =>
    plans.fold(0, (sum, p) => sum + p.totalEstimatedCost);

/// Pure-Dart Haversine distance in kilometers between two coordinates.
double haversineDistanceKm(
  double lat1,
  double lon1,
  double lat2,
  double lon2,
) {
  const earthRadiusKm = 6371.0;
  final dLat = _degToRad(lat2 - lat1);
  final dLon = _degToRad(lon2 - lon1);
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(_degToRad(lat1)) *
          math.cos(_degToRad(lat2)) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  return earthRadiusKm * c;
}

double _degToRad(double deg) => deg * (math.pi / 180.0);

/// Total straight-line route distance across consecutive ordered [plans] in km.
double totalRouteDistanceKm(List<PlacePlan> plans) {
  var total = 0.0;
  for (var i = 1; i < plans.length; i++) {
    total += haversineDistanceKm(
      plans[i - 1].latitude,
      plans[i - 1].longitude,
      plans[i].latitude,
      plans[i].longitude,
    );
  }
  return total;
}

/// Estimates total travel duration (minutes) across [plans] using each leg's [TransportMode].
int estimateTravelMinutes(List<PlacePlan> plans) {
  var totalMinutes = 0.0;
  for (var i = 1; i < plans.length; i++) {
    final km = haversineDistanceKm(
      plans[i - 1].latitude,
      plans[i - 1].longitude,
      plans[i].latitude,
      plans[i].longitude,
    );
    totalMinutes += km * plans[i].transportMode.minutesPerKm;
  }
  return totalMinutes.ceil();
}

String formatTime(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String formatVnd(num amount) {
  final text = amount.round().toString();
  final grouped = text.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => '.',
  );
  return '$grouped đ';
}
